import AVFoundation
import SwiftUI

/// 동영상 하나를 편집한 모습으로 재생한다. 편집 화면은 받은 원본 파일을 틀고 필름 줄의 작은 그림도 만들고,
/// 사진 화면은 조각으로 받는 원본(`StreamedVideo`)을 줄인 길이만 튼다(`PhotoVideos`).
/// 원본 파일은 읽기만 한다. 돌리기, 반전, 자르기는 재생과 작은 그림에 같은 `videoComposition`으로 입힌다(docs/PHOTO_EDIT.md 2절).
@MainActor @Observable
final class VideoEditPlayer {
    let player = AVPlayer()
    let asset: AVURLAsset
    /// 파일의 실제 길이. 서버의 `duration_ms`와 조금 다를 수 있다(`VideoTrim`).
    let fileMs: Int
    /// 방향을 적용한 화면 크기. 사진의 `width`, `height`와 같은 공간이다.
    let orientedSize: CGSize
    private(set) var isPlaying = false
    /// 재생을 눌렀지만 받은 것이 모자라 기다리는 중이다.
    private(set) var isWaiting = false
    /// 첫 화면을 그릴 수 있다. 그 전에는 썸네일을 그대로 둔다.
    private(set) var isReady = false
    /// 파일을 읽거나 틀지 못했다. 다시 하려면 재생기를 새로 만든다.
    private(set) var hasFailed = false
    /// 지금 보이는 순간. 재생하는 동안과 손잡이를 끄는 동안 바뀐다.
    private(set) var currentMs = 0
    /// 필름 줄의 작은 그림. 편집이 바뀌면 다시 만든다.
    private(set) var frames: [CGImage] = []
    /// 그린 편집(돌리기, 반전, 자르기). 같으면 다시 만들지 않는다.
    private var geometry: PhotoEdit?
    private var composition: AVVideoComposition?
    /// 끝까지 재생할 곳.
    private var endMs = 0
    private var timeObserver: Any?
    private var endObserver: (any NSObjectProtocol)?
    private var failObserver: (any NSObjectProtocol)?
    private var statusObservation: NSKeyValueObservation?
    private var waitingObservation: NSKeyValueObservation?
    /// 끄는 동안 찾기가 겹치면 마지막 것만 남겨 뒤따라 찾는다. 매번 새로 찾으면 앞 찾기가 취소돼 화면이 멈춰 보인다.
    private var seeking = false
    private var pendingMs: Int?

    convenience init(url: URL) async throws {
        try await self.init(asset: AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
    }

    init(asset: AVURLAsset) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let (duration, (natural, preferred)) = try await (asset.load(.duration), track.load(.naturalSize, .preferredTransform))
        let turned = CGRect(origin: .zero, size: natural).applying(preferred).size
        self.asset = asset
        fileMs = VideoTrim.milliseconds(duration)
        orientedSize = CGSize(width: abs(turned.width).rounded(), height: abs(turned.height).rounded())
        endMs = fileMs
        player.actionAtItemEnd = .pause
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.currentMs = min(VideoTrim.milliseconds(time), self.endMs)
            }
        }
        waitingObservation = player.observe(\.timeControlStatus) { [weak self] player, _ in
            let waiting = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in self?.isWaiting = waiting }
        }
    }

    /// 화면을 닫을 때 부른다. 재생을 멈추고 지켜보던 것을 놓는다.
    func stop() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        for observer in [endObserver, failObserver].compactMap(\.self) { NotificationCenter.default.removeObserver(observer) }
        timeObserver = nil
        endObserver = nil
        failObserver = nil
        statusObservation = nil
        waitingObservation = nil
        isPlaying = false
        isWaiting = false
        player.replaceCurrentItem(with: nil)
    }

    /// 편집의 돌리기, 반전, 자르기를 재생에 입힌다. 길이와 색은 보지 않는다. 바뀐 것이 없으면 아무것도 하지 않는다.
    /// 만들지 못하면 편집 전 화면을 보이지 않고 던진다. 필름 줄이 없는 사진 화면은 `makesFrames`를 끈다.
    func show(_ edit: PhotoEdit, makesFrames: Bool = true) async throws {
        let geometry = Self.geometry(of: edit)
        guard geometry != self.geometry else { return }
        self.geometry = geometry
        let composition = geometry.changesGeometry ? try await geometry.videoComposition(for: asset) : nil
        // 기다리는 동안 다른 편집이 들어왔으면 그쪽이 그린다.
        guard geometry == self.geometry else { return }
        self.composition = composition
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = composition
        item.forwardPlaybackEndTime = CMTime(value: CMTimeValue(endMs), timescale: 1_000)
        pause()
        player.replaceCurrentItem(with: item)
        watch(item)
        seek(to: currentMs)
        if makesFrames { await makeFrames() }
    }

    /// 끝까지 갔는지, 틀지 못했는지, 첫 화면을 그릴 수 있는지 본다.
    private func watch(_ item: AVPlayerItem) {
        for observer in [endObserver, failObserver].compactMap(\.self) { NotificationCenter.default.removeObserver(observer) }
        isReady = false
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.isPlaying = false }
        }
        // 받다가 끊기면 재생 중에도 실패로 끝난다.
        failObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.fail() } }
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                switch status {
                case .readyToPlay: self.isReady = true
                case .failed: self.fail()
                default: break
                }
            }
        }
    }

    private func fail() {
        hasFailed = true
        pause()
    }

    /// 재생하지 않고 그 순간의 화면을 보인다. 손잡이를 끄는 동안 부른다.
    func seek(to ms: Int) {
        pause()
        currentMs = min(max(0, ms), fileMs)
        guard !seeking else {
            pendingMs = currentMs
            return
        }
        seeking = true
        player.seek(to: CMTime(value: CMTimeValue(currentMs), timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.seeking = false
                if let next = self.pendingMs {
                    self.pendingMs = nil
                    self.seek(to: next)
                }
            }
        }
    }

    /// 고른 범위만 재생한다. 범위 밖이거나 끝에 있으면 앞 손잡이부터 다시 튼다.
    func play(_ range: VideoTrim) { play(from: range.startMs, to: range.endMs) }

    /// `startMs`부터 `endMs`까지만 재생한다. 지금 자리가 범위 밖이거나 끝이면 `startMs`부터 다시 튼다.
    func play(from startMs: Int, to endMs: Int) {
        self.endMs = endMs
        player.currentItem?.forwardPlaybackEndTime = CMTime(value: CMTimeValue(endMs), timescale: 1_000)
        let from = currentMs < startMs || currentMs >= endMs - 50 ? startMs : currentMs
        currentMs = from
        isPlaying = true
        player.seek(to: CMTime(value: CMTimeValue(from), timescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero) {
            [weak self] finished in
            Task { @MainActor in
                guard let self, finished, self.isPlaying else { return }
                self.player.play()
            }
        }
    }

    func pause() {
        isPlaying = false
        player.pause()
    }

    /// 재생과 필름 줄에 입히는 편집. 길이와 색은 빼서, 길이만 바꿔서는 다시 만들지 않는다.
    nonisolated static func geometry(of edit: PhotoEdit) -> PhotoEdit {
        var geometry = edit
        geometry.trim = nil
        geometry.color = [:]
        geometry.angle = 0
        return geometry
    }

    /// 필름 줄에 고르게 놓을 작은 그림 수.
    nonisolated static let frameCount = 10

    private func makeFrames() async {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.videoComposition = composition
        generator.maximumSize = CGSize(width: 160, height: 160)
        // 필름 줄은 고르게 보이기만 하면 되어, 가까운 키 프레임을 써 빨리 만든다.
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
        let times = (0..<Self.frameCount).map { index in
            CMTime(value: CMTimeValue(Double(fileMs) * (Double(index) + 0.5) / Double(Self.frameCount)), timescale: 1_000)
        }
        let made = geometry
        var images: [CGImage] = []
        for await result in generator.images(for: times) {
            if let image = try? result.image { images.append(image) }
        }
        guard made == geometry else { return }
        frames = images
    }
}

/// 동영상 화면. 컨트롤 없이 그림만 보인다. 편집 화면은 검은 바탕에, 사진 화면은 썸네일 위에 투명한 바탕으로 둔다.
struct VideoEditView: UIViewRepresentable {
    let player: AVPlayer
    var background: UIColor = .black

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        view.backgroundColor = background
        view.accessibilityIgnoresInvertColors = true
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        if view.playerLayer.player !== player { view.playerLayer.player = player }
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        // swiftlint:disable:next force_cast
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
