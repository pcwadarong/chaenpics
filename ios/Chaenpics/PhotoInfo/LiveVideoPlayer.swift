import AVFoundation
import SwiftUI

/// 라이브 포토의 짧은 영상을 사진 자리에 한 번 재생한다. 컨트롤은 없다.
struct LiveVideoPlayer: UIViewRepresentable {
    let url: URL
    /// 사진처럼 자리를 채우고 넘치는 부분을 자를지. 아니면 영상 전체를 보여 준다.
    let fills: Bool
    let finished: () -> Void

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isUserInteractionEnabled = false
        let player = AVPlayer(url: url)
        view.playerLayer.player = player
        context.coordinator.observe(player)
        player.play()
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        view.playerLayer.videoGravity = fills ? .resizeAspectFill : .resizeAspect
        context.coordinator.finished = finished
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
        private var observer: (any NSObjectProtocol)?

        init(finished: @escaping () -> Void) {
            self.finished = finished
        }

        func observe(_ player: AVPlayer) {
            observer = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.finished() }
            }
        }

        func stop() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
