import SwiftUI

/// 얼굴을 고르는 자리(`FacePicks`)에서 얼굴이 나온 사진 전체를 크게 본다. 옆으로 넘겨 다음 얼굴을 보고, 그 자리에서 고르거나 뺀다.
/// 흐린 얼굴은 작은 칸으로는 누군지 가릴 수 없어 원본을 받는다. 원본은 이 화면에서 보이는 사진 한 장만 받고,
/// 오기 전에는 목록 칸이 쓰던 작은 사진을 먼저 보인다. 키우는 손가락은 사진 화면과 같다(`PhotoZoom`).
///
/// 얼굴 위치(`FaceBox`)는 편집 전 원본의 것이라 편집을 입히지 않고 그린다(`ThumbnailView`의 얼굴 칸과 같다).
/// 고르기와 빼기는 늘 보이는 얼굴의 id로 한다. 보는 중에 추천이 바뀌어 그 얼굴이 빠지면 같은 자리의 다음 얼굴로 옮긴다.
struct FaceViewer: View {
    /// 고르는 자리의 얼굴 전부. 바뀌면 바뀐 목록이 온다.
    let members: [UnknownFace.Member]
    @Binding var picked: Set<Face.ID>
    let repository: any PhotoRepository
    /// 원본을 받을 사진 정보. 모르면 저장소에 묻는다.
    let photo: (Photo.ID) -> Photo?
    /// 무엇을 고르는지(`FacePicks.purpose`). 고르기 버튼의 이름이다.
    let purpose: String

    @State private var faceId: Face.ID
    @State private var isTurning = false
    @State private var tracking = ZoomTracking()
    /// 보이는 얼굴과 앞뒤 얼굴의 작은 사진. 수백 장을 넘겨도 쌓이지 않게 멀어진 것은 놓는다.
    @State private var thumbnails: [Photo.ID: Loadable<UIImage>] = [:]
    @State private var original: ZoomedOriginal
    /// 원본을 받으려 한 사진. 동영상이면 원본을 받지 않는다.
    @State private var originalTarget: Photo?
    /// 사진 정보를 찾지 못해 원본을 받지 못한 사진.
    @State private var missingPhotoId: Photo.ID?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        members: [UnknownFace.Member], start: Face.ID, picked: Binding<Set<Face.ID>>, repository: any PhotoRepository,
        photo: @escaping (Photo.ID) -> Photo?, purpose: String
    ) {
        self.members = members
        _picked = picked
        self.repository = repository
        self.photo = photo
        self.purpose = purpose
        _faceId = State(initialValue: start)
        _original = State(initialValue: ZoomedOriginal(repository: repository, appliesEdit: false))
    }

    private var index: Int? { members.firstIndex { $0.id == faceId } }
    private var member: UnknownFace.Member? { index.map { members[$0] } }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Pager(ids: members.map(\.id), selection: $faceId, isTurning: $isTurning, zoom: zoomGestures) { id in
                page(id)
                    // 옆 장은 화면 밖에 있다. VoiceOver에서는 조절 동작으로 넘긴다.
                    .accessibilityHidden(id != faceId)
            }
            .clipped()
            pickBar
        }
        .background(Theme.Colors.paper)
        .accessibilityAction(.escape) { dismiss() }
        .onAppear { showNearby() }
        .onChange(of: faceId) {
            tracking.reset()
            showNearby()
        }
        .onChange(of: members.map(\.id)) { old, new in follow(from: old, to: new) }
        // 장이 멈춘 뒤에 그 사진의 원본만 받는다. 넘기는 동안 지나간 사진은 받지 않는다.
        .task(id: OriginalRead(photoId: member?.photoId, isTurning: isTurning)) { await loadOriginal() }
        .onDisappear {
            original.release()
            thumbnails = [:]
        }
    }

    // MARK: 막대

    private var topBar: some View {
        HStack(spacing: 8) {
            CloseButton()
            Spacer(minLength: 0)
            if let index {
                Text("\((index + 1).countText) / \(members.count.countText)")
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityLabel("얼굴 \(members.count.countText)개 중 \((index + 1).countText)번째")
            }
            Spacer(minLength: 0)
            // 닫기 버튼과 같은 폭을 비워 둬 몇 번째인지가 가운데에 온다.
            Color.clear.frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
        }
        .padding(.horizontal, Theme.Spacing.screenMargin - 8)
        .padding(.vertical, 4)
    }

    private var pickBar: some View {
        let isPicked = picked.contains(faceId)
        return Button(action: toggle) {
            HStack(spacing: 8) {
                CheckBox(isOn: isPicked)
                Text(purpose)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
            }
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // 넘어가는 동안은 어느 얼굴을 고르는지 애매해 받지 않는다. 그동안 `faceId`는 아직 앞 얼굴이다.
        .disabled(isTurning || member == nil)
        .accessibilityLabel(purpose)
        .accessibilityValue(isPicked ? "고름" : "뺌")
        .accessibilityHint(isPicked ? "\(purpose)에서 빼요" : "\(purpose)로 골라요")
        .sheetBarStyle()
    }

    /// 보이는 얼굴만 고르거나 뺀다. 목록에서 빠진 얼굴은 건드리지 않는다.
    private func toggle() {
        guard !isTurning, member != nil else { return }
        if picked.contains(faceId) { picked.remove(faceId) } else { picked.insert(faceId) }
    }

    /// 추천이 바뀌어 보던 얼굴이 빠지면 같은 자리의 얼굴로 옮긴다. 다 빠지면 닫는다.
    private func follow(from old: [Face.ID], to new: [Face.ID]) {
        guard let next = Self.face(following: faceId, from: old, to: new) else { return dismiss() }
        faceId = next
    }

    /// 목록이 `old`에서 `new`로 바뀐 뒤 볼 얼굴. 보던 얼굴이 남았으면 그대로, 빠졌으면 같은 자리(맨 뒤였으면 새 맨 뒤)의 얼굴이다.
    /// 다 빠지면 nil이다.
    static func face(following shown: Face.ID, from old: [Face.ID], to new: [Face.ID]) -> Face.ID? {
        if new.contains(shown) { return shown }
        guard !new.isEmpty else { return nil }
        return new[min(old.firstIndex(of: shown) ?? 0, new.count - 1)]
    }

    // MARK: 장

    @ViewBuilder
    private func page(_ id: Face.ID) -> some View {
        if let member = members.first(where: { $0.id == id }) {
            GeometryReader { proxy in
                let bounds = proxy.size
                switch image(of: member.photoId) {
                case .loaded(let image):
                    let zoom = id == faceId ? tracking.zoom : PhotoZoom()
                    let fitted = PhotoZoom.fitted(image.size, in: bounds)
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)
                        .scaleEffect(zoom.scale)
                        .offset(zoom.offset)
                        .frame(width: bounds.width, height: bounds.height)
                    if let box = member.box {
                        FaceMark(frame: Self.markFrame(of: box, fitted: fitted, bounds: bounds, zoom: zoom))
                    }
                case .failed:
                    Text("사진을 불러오지 못했어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(width: bounds.width, height: bounds.height)
                case .loading:
                    ProgressView().frame(width: bounds.width, height: bounds.height)
                }
            }
            .overlay(alignment: .bottomTrailing) { originalState(of: member.photoId, on: id) }
            .contentShape(.rect)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("얼굴 \(((members.firstIndex { $0.id == id } ?? 0) + 1).countText)")
            .accessibilityValue(picked.contains(id) ? "고름" : "뺌")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(by: 1)
                case .decrement: move(by: -1)
                @unknown default: break
                }
            }
        } else {
            Color.clear
        }
    }

    /// 원본을 받는 중이면 작은 진행 표시, 받지 못했으면 짧게 알린다. 보이는 얼굴의 장에만 둔다.
    @ViewBuilder
    private func originalState(of photoId: Photo.ID, on id: Face.ID) -> some View {
        if id == faceId {
            if missingPhotoId == photoId || (original.photoId == photoId && original.failed) {
                MetaBadge(text: "원본을 불러오지 못했어요").padding(12)
            } else if originalTarget?.id == photoId, originalTarget?.isVideoFile == false, original.image(of: photoId) == nil {
                ProgressView()
                    .controlSize(.small)
                    .padding(12)
                    .accessibilityLabel("원본 받는 중")
            }
        }
    }

    /// 원본을 받았으면 원본, 아니면 작은 사진. 둘은 가로세로 비율이 같아 바꿔 그려도 얼굴 자리가 그대로다.
    private func image(of photoId: Photo.ID) -> Loadable<UIImage> {
        if let image = original.image(of: photoId) { return .loaded(image) }
        return thumbnails[photoId] ?? .loading
    }

    private func loadedImage(of photoId: Photo.ID) -> UIImage? {
        guard case .loaded(let image) = image(of: photoId) else { return nil }
        return image
    }

    private func move(by offset: Int) {
        guard let index, members.indices.contains(index + offset) else { return }
        faceId = members[index + offset].id
    }

    /// 얼굴 둘레의 표시가 놓일 자리. 확대를 따라 움직이고, 얼굴을 가리지 않게 얼굴 상자 바깥에 둔다.
    static func markFrame(of box: FaceBox, fitted: CGSize, bounds: CGSize, zoom: PhotoZoom) -> CGRect {
        // 얼굴 가운데가 사진 가운데에서 떨어진 거리(맞춘 크기 기준).
        let dx = (box.x + box.width / 2 - 0.5) * fitted.width
        let dy = (box.y + box.height / 2 - 0.5) * fitted.height
        let width = box.width * fitted.width * zoom.scale
        let height = box.height * fitted.height * zoom.scale
        let midX = bounds.width / 2 + dx * zoom.scale + zoom.offset.width
        let midY = bounds.height / 2 + dy * zoom.scale + zoom.offset.height
        let gap = FaceMark.gap + Theme.Shape.faceOutline
        return CGRect(x: midX - width / 2 - gap, y: midY - height / 2 - gap, width: width + gap * 2, height: height + gap * 2)
    }

    // MARK: 받기

    /// 보이는 얼굴과 앞뒤 얼굴의 작은 사진을 읽고, 그 밖의 것은 놓는다. 목록 칸이 이미 받아 둔 크기라 바로 온다.
    private func showNearby() {
        guard let index else { return }
        let nearby = Set([index - 1, index, index + 1].filter(members.indices.contains).map { members[$0].photoId })
        for id in Set(thumbnails.keys).subtracting(nearby) { thumbnails[id] = nil }
        for id in nearby where thumbnails[id] == nil {
            thumbnails[id] = .loading
            Task {
                let image = try? await repository.editedThumbnail(for: id, editJson: nil, size: .small)
                // 그사이 멀어져 놓은 사진은 다시 넣지 않는다.
                guard case .loading = thumbnails[id] else { return }
                thumbnails[id] = image.map { .loaded($0) } ?? .failed
            }
        }
    }

    private func loadOriginal() async {
        guard !isTurning, let photoId = member?.photoId else { return }
        var found = photo(photoId)
        if found == nil { found = try? await repository.photo(id: photoId) }
        guard !Task.isCancelled else { return }
        guard let found else {
            missingPhotoId = photoId
            return
        }
        missingPhotoId = nil
        originalTarget = found
        original.load(found)
    }

    private struct OriginalRead: Equatable {
        let photoId: Photo.ID?
        let isTurning: Bool
    }

    // MARK: 확대

    private var zoomGestures: PagerZoom {
        let image = member.flatMap { loadedImage(of: $0.photoId) }
        let canZoom = PhotoZoom.canZoom(infoProgress: 0, isTurning: isTurning, isLoaded: image != nil)
        return .init(
            canBegin: canZoom,
            isZoomed: tracking.zoom.isZoomed,
            pinch: { ratio, location, bounds, phase in
                guard let image else { return }
                settle(tracking.pinch(
                    ratio: ratio, at: centered(location, in: bounds), phase: phase, canZoom: canZoom,
                    content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                ))
            },
            pan: { translation, bounds, velocity in
                guard let image else { return }
                settle(tracking.pan(
                    by: translation, velocity: velocity, canZoom: canZoom,
                    content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                ))
            },
            doubleTap: { location, bounds in
                guard let image, canZoom else { return }
                settle(tracking.doubleTap(
                    at: centered(location, in: bounds), content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                ))
            }
        )
    }

    private func settle(_ step: ZoomTracking.Step) {
        guard let settled = step.settled else { return }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)) { tracking.settle(to: settled) }
    }

    private func centered(_ location: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2)
    }
}

/// 크게 본 사진에서 고르는 얼굴의 둘레. 목록 칸의 민트 테두리와 같고, 얼굴을 가리지 않게 상자 바깥에 조금 띄운다.
private struct FaceMark: View {
    let frame: CGRect

    /// 얼굴 상자와 선 사이의 틈(pt).
    static let gap: CGFloat = 3

    var body: some View {
        Rectangle()
            .strokeBorder(Theme.Colors.accent, lineWidth: Theme.Shape.faceOutline)
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private extension ZoomedOriginal {
    /// 편집을 입히지 않고 받은 원본이라 편집과 상관없이 사진만 맞으면 쓴다.
    func image(of photoId: Photo.ID) -> UIImage? { self.photoId == photoId ? image : nil }
}
