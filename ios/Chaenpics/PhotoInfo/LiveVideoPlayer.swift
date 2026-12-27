import AVFoundation
import SwiftUI

/// 라이브 포토의 짧은 영상을 사진 자리에 한 번 재생한다. 컨트롤은 없다.
/// 편집한 사진이면 영상에도 같은 돌리기와 자르기를 입혀 재생한다(docs/PHOTO_EDIT.md 2절 "라이브 포토 재생").
struct LiveVideoPlayer: UIViewRepresentable {
    let url: URL
    /// 사진의 `editJson`. 편집을 입히는 `videoComposition`을 만드는 동안과 만들지 못했을 때는 편집 전 영상을 틀지 않고 사진을 그대로 둔다.
    let editJson: String?
    /// 사진처럼 자리를 채우고 넘치는 부분을 자를지. 아니면 영상 전체를 보여 준다.
    let fills: Bool
    let finished: () -> Void

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isUserInteractionEnabled = false
        let player = AVPlayer()
        view.playerLayer.player = player
        context.coordinator.start(player, url: url, editJson: editJson)
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        context.coordinator.finished = finished
        // 재생하는 동안 편집이 바뀌면 옛 편집의 영상을 이어 틀지 않고 사진으로 돌아간다.
        // 화면을 그리는 중에 상태를 바꾸지 않게 다음 차례에 알린다.
        if context.coordinator.editJson != editJson {
            context.coordinator.stop()
            view.playerLayer.player?.replaceCurrentItem(with: nil)
            Task { @MainActor [coordinator = context.coordinator] in coordinator.end() }
        }
    }

    static func dismantleUIView(_ view: PlayerView, coordinator: Coordinator) {
        coordinator.stop()
        view.playerLayer.player?.pause()
        view.playerLayer.player = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(finished: finished) }

    @MainActor
    final class Coordinator {
        var finished: () -> Void
        private(set) var editJson: String?
        private var observer: (any NSObjectProtocol)?
        private var preparing: Task<Void, Never>?
        private var hasEnded = false

        init(finished: @escaping () -> Void) {
            self.finished = finished
        }

        /// 편집이 없거나 앱이 모르는 편집이면(사진도 원본으로 보인다) 영상을 그대로 바로 튼다.
        func start(_ player: AVPlayer, url: URL, editJson: String?) {
            self.editJson = editJson
            guard case .edited(let edit) = PhotoEdit.read(editJson), edit.changesGeometry else {
                play(AVPlayerItem(url: url), on: player)
                return
            }
            preparing = Task { [weak self, weak player] in
                let asset = AVURLAsset(url: url)
                let composition = try? await edit.videoComposition(for: asset)
                guard let self, let player, !Task.isCancelled else { return }
                guard let composition else { return end() }
                let item = AVPlayerItem(asset: asset)
                item.videoComposition = composition
                play(item, on: player)
            }
        }

        private func play(_ item: AVPlayerItem, on player: AVPlayer) {
            player.replaceCurrentItem(with: item)
            observer = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.finished() }
            }
            player.play()
        }

        /// 틀 수 없다. 사진으로 돌아간다. 여러 번 불러도 한 번만 알린다.
        func end() {
            stop()
            guard !hasEnded else { return }
            hasEnded = true
            finished()
        }

        func stop() {
            preparing?.cancel()
            preparing = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
