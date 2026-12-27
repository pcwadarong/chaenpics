import SwiftUI
import UIKit

/// 화면이 그릴 때마다 `tick`을 부른다. `TimelineView(.animation)` 안의 `onChange`는 내용이 바뀌지 않으면 불리지 않아
/// 정보가 움직이다 멈춰 섰다. 화면 갱신(`CADisplayLink`)에 직접 건다.
struct FrameTicker: UIViewRepresentable {
    let tick: (TimeInterval) -> Void

    func makeUIView(context: Context) -> TickerView {
        let view = TickerView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: TickerView, context: Context) { view.tick = tick }

    static func dismantleUIView(_ view: TickerView, coordinator: ()) { view.stop() }

    final class TickerView: UIView {
        var tick: (TimeInterval) -> Void = { _ in }
        private var link: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { return stop() }
            guard link == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func step(_ link: CADisplayLink) {
            // 다음 화면이 그려질 때의 시각에 맞춘다. `move`가 쓰는 시각과 같은 기준이다.
            tick(Date.timeIntervalSinceReferenceDate + (link.targetTimestamp - CACurrentMediaTime()))
        }
    }
}
