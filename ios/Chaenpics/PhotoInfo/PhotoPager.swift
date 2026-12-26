import SwiftUI

/// 좌우로 넘기는 큰 사진. 한 장이 화면 폭을 채운다.
struct PhotoPager: View {
    let photoIds: [Photo.ID]
    @Binding var photoId: Photo.ID
    let thumbnails: LargeThumbnails
    let liveVideos: LiveVideos
    /// 크게 키웠을 때 받는 원본 그림.
    let original: ZoomedOriginal
    /// 0이면 사진 전체를 보여주고, 1이면 자리를 가득 채우고 넘치는 부분을 자른다. 그 사이는 크기를 이어서 바꾼다.
    let fill: CGFloat
    let photo: (Photo.ID) -> Photo?
    /// 장의 묶음에서 휴지통 밖에 있는 사진. RAW가 있으면 칸처럼 RAW 표시를 단다.
    var bundle: (Photo.ID) -> [Photo] = { _ in [] }
    /// 사진을 눌렀을 때 할 일. nil이면 아무것도 하지 않는다.
    var tap: Tap?
    /// 장이 넘어가는 동안 true다. 그동안 `photoId`는 아직 앞 장이다.
    var isTurning: Binding<Bool>?
    /// 위아래로 끄는 손가락. 라이브 포토를 길게 누르는 중에는 시작하지 않는다.
    var verticalDrag: (changed: (CGFloat) -> Void, ended: (CGFloat) -> Void) = (changed: { _ in }, ended: { _ in })

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 보이는 장의 확대. 옆 장은 늘 원래 크기다.
    @State private var zoom = PhotoZoom()
    /// 벌리기나 끌기를 시작한 때의 확대와 두 손가락 가운데.
    @State private var gestureStart: (zoom: PhotoZoom, anchor: CGPoint)?

    /// 손가락으로 한 번 누를 때와 VoiceOver로 두 번 탭할 때. VoiceOver에서는 위로 쓸기를 할 수 없어 누르기로 정보를 열고 닫는다.
    struct Tap {
        /// nil이면 손가락으로 눌러도 아무 일이 없다.
        var touch: (() -> Void)?
        let voiceOver: () -> Void
        let hint: String
    }

    var body: some View {
        Pager(
            ids: photoIds, selection: $photoId,
            verticalDrag: .init(
                canBegin: { !liveVideos.ignoresTap(on: photoId) }, changed: verticalDrag.changed, ended: verticalDrag.ended
            ),
            isTurning: isTurning,
            zoom: zoomGestures
        ) { id in
            page(id)
                // 옆 장은 화면 밖에 있다. VoiceOver에서는 아래의 조절 동작으로 넘긴다.
                .accessibilityHidden(id != photoId)
        }
        .onAppear { thumbnails.show(photoId, in: photoIds) }
        .onChange(of: photoId) {
            thumbnails.show(photoId, in: photoIds)
            liveVideos.release()
            // 다른 사진은 원래 크기에서 시작한다.
            gestureStart = nil
            zoom = PhotoZoom()
            original.release()
        }
        // 정보를 열면 사진이 작아지는 자리로 가니 확대를 푼다.
        .onChange(of: fill > 0) { _, isLifted in
            guard isLifted else { return }
            // 끌던 손가락이 남아 있으면 다음 움직임이 시작 때의 배율로 되돌려, 정보가 열린 채 다시 커진다.
            gestureStart = nil
            if zoom != PhotoZoom() { animate { zoom = PhotoZoom() } }
        }
        .onDisappear {
            thumbnails.releaseAll()
            liveVideos.release()
            original.release()
        }
    }

    // MARK: 확대

    private var zoomGestures: PagerZoom {
        let image = loadedImage(photoId)
        return .init(
            canBegin: PhotoZoom.canZoom(infoProgress: fill, isTurning: isTurning?.wrappedValue ?? false, isLoaded: image != nil),
            isZoomed: zoom.isZoomed,
            pinch: { ratio, location, bounds, ended in
                guard let image else { return }
                let content = PhotoZoom.fitted(image.size, in: bounds)
                let point = centered(location, in: bounds)
                let start = gestureStart ?? (zoom, point)
                gestureStart = start
                zoom = PhotoZoom.pinched(from: start.zoom, ratio: ratio, anchor: start.anchor, to: point, content: content, container: bounds)
                guard ended else { return }
                gestureStart = nil
                settle(zoom.settled(content: content, container: bounds), image: image, container: bounds)
            },
            pan: { translation, bounds, velocity in
                guard let image else { return }
                let content = PhotoZoom.fitted(image.size, in: bounds)
                let start = gestureStart ?? (zoom, .zero)
                gestureStart = start
                zoom = PhotoZoom.panned(from: start.zoom, by: translation, content: content, container: bounds)
                guard let velocity else { return }
                gestureStart = nil
                settle(zoom.settled(content: content, container: bounds, velocity: velocity), image: image, container: bounds)
            },
            doubleTap: { location, bounds in
                guard let image else { return }
                let content = PhotoZoom.fitted(image.size, in: bounds)
                settle(zoom.doubleTapped(at: centered(location, in: bounds), content: content, container: bounds), image: image, container: bounds)
            }
        )
    }

    private func loadedImage(_ id: Photo.ID) -> UIImage? {
        guard case .loaded(let image) = thumbnails.images[id] else { return nil }
        return image
    }

    private func centered(_ location: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2)
    }

    /// 손을 뗀 자리로 옮기고, 썸네일로는 흐릴 만큼 커졌으면 원본을 받는다.
    private func settle(_ settled: PhotoZoom, image: UIImage, container: CGSize) {
        animate { zoom = settled }
        guard settled.isZoomed else { return original.retryAfterFailure() }
        guard let photo = photo(photoId), original.image(of: photoId) == nil else { return }
        let fitted = PhotoZoom.fitted(image.size, in: container)
        let originalEdge = CGFloat(min(max(photo.width, photo.height), ZoomedOriginal.maxEdge))
        let needsSharper = PhotoZoom.needsSharper(
            scale: settled.scale, fittedEdge: max(fitted.width, fitted.height), displayScale: displayScale,
            imageEdge: max(image.size.width, image.size.height) * image.scale, originalEdge: originalEdge
        )
        if needsSharper { original.load(photo) }
    }

    private func animate(_ change: () -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)) { change() }
    }

    @ViewBuilder
    private func page(_ id: Photo.ID) -> some View {
        switch thumbnails.images[id] {
        case .loading, nil:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.Colors.line)
                .accessibilityElement()
                .accessibilityLabel("\(spokenLabel(of: id)), 불러오는 중")
                .modifier(pageTurning(id))
        case .failed:
            VStack(spacing: 8) {
                Text("사진을 불러오지 못했어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .modifier(pageTurning(id))
                Button("사진 다시 불러오기") { thumbnails.retry(id) }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, 12)
            .background(Theme.Colors.line)
        case .loaded(let image):
            Button {
                // 길게 눌러 재생한 손을 떼도 버튼이 눌린다. 그 누름은 정보를 닫지 않는다.
                if !liveVideos.ignoresTap(on: id) { tap?.touch?() }
            } label: {
                let pageZoom = id == photoId ? zoom : PhotoZoom()
                Color.clear
                    .overlay {
                        // 원본은 썸네일과 가로세로 비율이 같아 바꿔 그려도 자리가 그대로다.
                        FittedImage(image: original.image(of: id) ?? image, fill: fill)
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        if liveVideos.isPlaying(id), case .loaded(let url) = liveVideos.video {
                            LiveVideoPlayer(url: url, fills: fill >= 0.5) { liveVideos.finished(id) }
                        }
                    }
                    .scaleEffect(pageZoom.scale)
                    .offset(pageZoom.offset)
                    .clipped()
                    .overlay(alignment: .bottomTrailing) {
                        if let text = badgeText(of: id) {
                            MetaBadge(text: text)
                                .padding(12)
                        }
                    }
                    .contentShape(.rect)
            }
            .modifier(LivePhotoHold(photo: photo(id), videos: liveVideos))
            .accessibilityLabel(spokenLabel(of: id))
            // 화면 테스트가 확대했는지 본다. VoiceOver는 읽지 않는다.
            .accessibilityIdentifier(id == photoId && zoom.isZoomed ? "확대한 사진" : "사진")
            .accessibilityHint(tap?.hint ?? "")
            .accessibilityAction { tap?.voiceOver() }
            .modifier(pageTurning(id))
        }
    }

    /// 동영상은 길이, 라이브 포토는 LIVE. 영상을 받지 못했으면 그렇게 알리고, 다시 누르면 또 받는다.
    private func badgeText(of id: Photo.ID) -> String? {
        guard let photo = photo(id) else { return nil }
        if photo.hasLiveVideo && liveVideos.failed(id) { return "영상을 불러오지 못했어요" }
        let hasRaw = photo.isRaw || bundle(id).contains(where: \.isRaw)
        let parts = [photo.badgeText, hasRaw ? "RAW" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func pageTurning(_ id: Photo.ID) -> PageTurning {
        PageTurning(position: spokenPosition(of: id)) { move(by: $0) }
    }

    private func spokenLabel(of id: Photo.ID) -> String {
        guard let photo = photo(id) else { return "사진" }
        let bundleText = bundle(id).count > 1 ? ["RAW와 JPEG"] : photo.isRaw ? ["RAW"] : []
        return (bundleText + [photo.spokenSummary] + (photo.duration.map { [$0.spokenText] } ?? [])).joined(separator: ", ")
    }

    private func spokenPosition(of id: Photo.ID) -> String {
        guard let index = photoIds.firstIndex(of: id) else { return "" }
        return "\(photoIds.count.photoCountText) 중 \((index + 1).countText)번째"
    }

    private func move(by offset: Int) {
        guard let index = photoIds.firstIndex(of: photoId), photoIds.indices.contains(index + offset) else { return }
        photoId = photoIds[index + offset]
    }
}

/// 사진을 자리에 맞춘다. `fill`이 0이면 전체가 보이고 1이면 자리를 채운다. 그 사이는 배율을 이어서 바꿔,
/// 정보를 끌어 올리는 동안 사진이 한 번에 튀지 않고 손가락을 따라 커지고 잘린다.
private struct FittedImage: View {
    let image: UIImage
    let fill: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.size
            let size = image.size
            if size.width > 0, size.height > 0 {
                let fit = min(frame.width / size.width, frame.height / size.height)
                let cover = max(frame.width / size.width, frame.height / size.height)
                let scale = fit + (cover - fit) * min(max(fill, 0), 1)
                Image(uiImage: image)
                    .resizable()
                    .frame(width: size.width * scale, height: size.height * scale)
                    .position(x: frame.width / 2, y: frame.height / 2)
            }
        }
    }
}

/// 라이브 포토를 길게 누르는 동안 짧은 영상을 재생한다. 짧게 누르면 원래대로 사진을 누른 것이다.
/// 따로 제스처를 붙이지 않고 버튼이 눌린 상태를 본다. 제스처를 더하면 좌우로 넘길 때 버튼이 취소되지 않고 눌린다.
private struct LivePhotoHold: ViewModifier {
    let photo: Photo?
    let videos: LiveVideos

    func body(content: Content) -> some View {
        if let photo, photo.hasLiveVideo {
            content
                .buttonStyle(LivePhotoPress(photo: photo, videos: videos))
                .accessibilityAction(named: "라이브 포토 재생") { videos.playOnce(photo) }
        } else {
            content.buttonStyle(.plain)
        }
    }
}

/// 누른 채 `holdDelay`가 지나면 재생을 시작하고, 손을 떼거나 넘기느라 취소되면 멈춘다.
/// 재생하는 동안 사진이 흐려지지 않게 눌린 모양은 바꾸지 않는다.
private struct LivePhotoPress: ButtonStyle {
    let photo: Photo
    let videos: LiveVideos

    static let holdDelay = Duration.milliseconds(300)

    func makeBody(configuration: Configuration) -> some View {
        Pressed(label: configuration.label, isPressed: configuration.isPressed, photo: photo, videos: videos)
    }

    private struct Pressed<Label: View>: View {
        let label: Label
        let isPressed: Bool
        let photo: Photo
        let videos: LiveVideos

        @State private var isHolding = false

        var body: some View {
            label.task(id: isPressed) {
                if isPressed {
                    // 손을 떼면 이 일이 취소되어 재생하지 않는다.
                    try? await Task.sleep(for: LivePhotoPress.holdDelay)
                    guard !Task.isCancelled else { return }
                    isHolding = true
                    videos.hold(photo, true)
                } else if isHolding {
                    isHolding = false
                    videos.hold(photo, false)
                }
            }
        }
    }
}

/// 큰 사진을 읽는 중이거나 읽지 못한 장에서도 VoiceOver로 넘길 수 있게 한다.
private struct PageTurning: ViewModifier {
    let position: String
    let move: (Int) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityValue(position)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: move(1)
                case .decrement: move(-1)
                @unknown default: break
                }
            }
    }
}
