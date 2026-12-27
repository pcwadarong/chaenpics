import SwiftUI
import VisionKit

/// 좌우로 넘기는 큰 사진. 한 장이 화면 폭을 채운다.
struct PhotoPager: View {
    let photoIds: [Photo.ID]
    @Binding var photoId: Photo.ID
    let thumbnails: LargeThumbnails
    let liveVideos: LiveVideos
    /// 동영상 장에서 재생을 누르면 트는 원본.
    let videos: PhotoVideos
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
    /// 위아래로 끄는 손가락. nil이면 받지 않아 바깥 스크롤이 받는다. 라이브 포토를 길게 누르는 중에는 시작하지 않는다.
    var verticalDrag: (changed: (CGFloat) -> Void, ended: (CGFloat) -> Void)?
    /// 사진만 보이고 원래 크기일 때 아래로 끌거나 오므려 화면을 닫을 수 있는지(iOS의 확대 전환으로 들어왔을 때).
    var canDismiss = false
    /// 휴지통으로 보내 사라지는 중인 장. 가운데로 줄며 흐려진다. 움직임 줄이기를 켰으면 줄지 않고 흐려지기만 한다.
    var vanishing: Photo.ID?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 보이는 장의 확대와 하던 손가락 동작. 옆 장은 늘 원래 크기다.
    @State private var tracking = ZoomTracking()
    /// 보이는 장의 글자. 장이 멈춘 뒤 그 한 장만 읽는다.
    @State private var liveText = LiveTextReader<ImageAnalysis>.device()

    private var zoom: PhotoZoom { tracking.zoom }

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
            verticalDrag: verticalDrag.map { drag in
                .init(canBegin: { !liveVideos.ignoresTap(on: photoId) && !videos.isScrubbing }, changed: drag.changed, ended: drag.ended)
            },
            isTurning: isTurning,
            zoom: zoomGestures,
            // 진행 막대를 끄는 동안은 장이 넘어가거나 정보가 올라오지 않는다.
            holdsPage: videos.isScrubbing,
            slidesInAfterRemoval: !reduceMotion
        ) { id in
            page(id)
                .modifier(Vanishing(isVanishing: vanishing == id, reduceMotion: reduceMotion))
                // 옆 장은 화면 밖에 있다. VoiceOver에서는 아래의 조절 동작으로 넘긴다.
                .accessibilityHidden(id != photoId)
        }
        .onAppear { thumbnails.show(photoId, in: photoIds, edit: editJson(of:)) }
        // 넘기거나 그림이 바뀌면 앞의 읽기는 취소된다.
        .task(id: liveTextKey) { await liveText.read(liveTextKey, image: shownImage(photoId)) }
        // 사진 정보를 늦게 읽었거나 편집이 바뀌면 편집한 그림으로 다시 읽는다. 넘기는 동안 보이는 옆 장도 같다.
        .onChange(of: nearbyEdits) { thumbnails.show(photoId, in: photoIds, edit: editJson(of:)) }
        .onChange(of: photoId) {
            thumbnails.show(photoId, in: photoIds, edit: editJson(of:))
            liveVideos.release()
            // 앞 장의 영상과 소리가 남지 않게 놓는다.
            videos.release()
            // 다른 사진은 원래 크기에서 시작한다.
            tracking.reset()
            original.release()
        }
        // 정보를 열면 사진이 작아지는 자리로 가니 확대를 푼다.
        .onChange(of: fill > 0) { _, isLifted in
            // 벌리거나 끌던 손가락은 Pager가 취소하고, 그 사이에 온 움직임은 `tracking`이 무시한다.
            if isLifted, tracking != ZoomTracking() { animate { tracking.reset() } }
            // 정보를 올리면 영상을 멈추고 놓는다.
            if isLifted { videos.release() }
        }
        // 옆으로 넘기기 시작하면 바로 멈춘다. 장이 다 넘어가면 놓는다.
        .onChange(of: isTurning?.wrappedValue ?? false) { _, turning in if turning { videos.pause() } }
        .onDisappear {
            thumbnails.releaseAll()
            liveVideos.release()
            videos.release()
            original.release()
        }
    }

    // MARK: 확대

    private var zoomGestures: PagerZoom {
        let image = loadedImage(photoId)
        let canZoom = PhotoZoom.canZoom(infoProgress: fill, isTurning: isTurning?.wrappedValue ?? false, isLoaded: image != nil)
        return .init(
            canBegin: canZoom,
            isZoomed: zoom.isZoomed,
            canDismiss: canDismiss,
            infoProgress: fill,
            pinch: { ratio, location, bounds, phase in
                guard let image else { return }
                let step = tracking.pinch(
                    ratio: ratio, at: centered(location, in: bounds), phase: phase, canZoom: canZoom,
                    content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image: image, container: bounds)
            },
            pan: { translation, bounds, velocity in
                guard let image else { return }
                let step = tracking.pan(
                    by: translation, velocity: velocity, canZoom: canZoom, content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image: image, container: bounds)
            },
            doubleTap: { location, bounds in
                guard let image, canZoom else { return }
                let step = tracking.doubleTap(
                    at: centered(location, in: bounds), content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image: image, container: bounds)
            }
        )
    }

    private func editJson(of id: Photo.ID) -> String? { photo(id)?.editJson }

    /// 보이는 장과 앞뒤 장의 편집. `LargeThumbnails`가 들고 있는 장과 같다.
    private var nearbyEdits: [String?] {
        guard let index = photoIds.firstIndex(of: photoId) else { return [] }
        return [index, index + 1, index - 1].filter(photoIds.indices.contains).map { editJson(of: photoIds[$0]) }
    }

    /// 화면에 그리는 그림. 편집을 입혔고, 키워서 원본을 받았으면 원본이다.
    private func shownImage(_ id: Photo.ID) -> UIImage? {
        loadedImage(id).map { original.image(of: id, editJson: editJson(of: id)) ?? $0 }
    }

    private var liveTextKey: LiveTextReader<ImageAnalysis>.Key? {
        LiveTextReader<ImageAnalysis>.key(
            photo: photo(photoId), image: shownImage(photoId), isTurning: isTurning?.wrappedValue ?? false,
            isSupported: LiveTextReader<ImageAnalysis>.isSupported
        )
    }

    private func loadedImage(_ id: Photo.ID) -> UIImage? {
        guard case .loaded(let image) = thumbnails.images[id] else { return nil }
        return image
    }

    private func centered(_ location: CGPoint, in bounds: CGSize) -> CGPoint {
        CGPoint(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2)
    }

    /// 새로 키우기 시작했으면 원본 실패를 잊고, 손을 뗐으면 그 자리로 옮긴 뒤 썸네일로는 흐릴 만큼 커졌을 때 원본을 받는다.
    private func apply(_ step: ZoomTracking.Step, image: UIImage, container: CGSize) {
        if step.beginsZoom { original.beginZoom() }
        guard let settled = step.settled else { return }
        animate { tracking.settle(to: settled) }
        guard settled.isZoomed else { return }
        guard let photo = photo(photoId), original.image(of: photoId, editJson: photo.editJson) == nil else { return }
        let fitted = PhotoZoom.fitted(image.size, in: container)
        let originalEdge = CGFloat(ZoomedOriginal.shownEdge(of: photo))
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
                // 트는 동영상을 누르면 사진 앱처럼 컨트롤을 숨기거나 보인다. 정보가 열려 있으면 그대로 정보를 닫는다.
                if fill == 0, let photo = photo(id), videos.isActive(photo) { return videos.toggleControls() }
                // 길게 눌러 재생한 손을 떼도 버튼이 눌린다. 그 누름은 정보를 닫지 않는다.
                if !liveVideos.ignoresTap(on: id) { tap?.touch?() }
            } label: {
                let pageZoom = id == photoId ? zoom : PhotoZoom()
                Color.clear
                    .overlay {
                        // 원본은 썸네일과 가로세로 비율이 같아 바꿔 그려도 자리가 그대로다.
                        FittedImage(image: shownImage(id) ?? image, fill: fill)
                            .allowsHitTesting(false)
                    }
                    .overlay {
                        // 첫 화면을 그릴 수 있을 때까지는 썸네일이 보인다. 편집을 입힌 화면이라 썸네일과 비율이 같다.
                        if let photo = photo(id), videos.isActive(photo), let player = videos.player, player.isReady {
                            VideoEditView(player: player.player, background: .clear)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay {
                        if liveVideos.isPlaying(id), case .loaded(let url) = liveVideos.video {
                            LiveVideoPlayer(url: url, editJson: editJson(of: id), fills: fill >= 0.5) { liveVideos.finished(id) }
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
            .overlay {
                // 사진만 볼 때만 둔다. 옆 장에도 재생 버튼이 보여 넘기는 동안 사진 앱처럼 보인다.
                if fill == 0, let photo = photo(id), photo.isVideoFile {
                    VideoControls(photo: photo, videos: videos)
                }
            }
            .overlay {
                if id == photoId, let analysis = liveText.analysis(for: liveTextKey), let shown = shownImage(id) {
                    LiveTextOverlay(
                        analysis: analysis, imageSize: shown.size, fill: fill, zoom: zoom,
                        isActive: fill == 0 && !liveVideos.isPlaying(id), hasBadge: badgeText(of: id) != nil
                    )
                }
            }
        }
    }

    /// 동영상은 길이, 라이브 포토는 LIVE. 영상을 받지 못했으면 그렇게 알리고, 다시 누르면 또 받는다.
    private func badgeText(of id: Photo.ID) -> String? {
        guard let photo = photo(id) else { return nil }
        // 트는 동안은 아래 막대가 길이를 보인다.
        if videos.isActive(photo) { return nil }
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
        return (bundleText + [photo.spokenSummary] + (photo.shownDuration.map { [$0.spokenText] } ?? [])).joined(separator: ", ")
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

/// 휴지통으로 보낸 장이 가운데로 줄며 흐려진다. 장은 따로 그려지는 화면(`Pager.PageController`)이라
/// 바깥의 `withAnimation`이 닿지 않아, 값이 바뀔 때 여기서 움직인다.
private struct Vanishing: ViewModifier {
    let isVanishing: Bool
    let reduceMotion: Bool

    /// 사라지는 데 걸리는 시간. 화면은 이만큼 기다린 뒤 다음 장으로 넘긴다.
    static let duration: TimeInterval = 0.22
    static let reducedDuration: TimeInterval = 0.15

    func body(content: Content) -> some View {
        content
            .scaleEffect(isVanishing && !reduceMotion ? 0.6 : 1)
            .opacity(isVanishing ? 0 : 1)
            .animation(
                isVanishing ? .easeIn(duration: reduceMotion ? Self.reducedDuration : Self.duration) : nil,
                value: isVanishing
            )
    }
}

extension PhotoPager {
    /// 사라지는 움직임이 끝나는 데 걸리는 시간.
    static func vanishDuration(reduceMotion: Bool) -> TimeInterval {
        reduceMotion ? Vanishing.reducedDuration : Vanishing.duration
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
