import SwiftUI

/// 옆으로 시작한 드래그만 받는다. 위아래로 시작하면 바깥 `ScrollView`가 평소처럼 스크롤한다.
/// SwiftUI의 `DragGesture`는 시작한 방향을 보고 스크롤에 넘길 수 없어 UIKit의 것을 스크롤 뷰에 단다.
struct DragSelectArea: UIViewRepresentable {
    let isEnabled: Bool
    /// 시작한 곳과 지금 곳. 이 뷰의 왼쪽 위가 원점이다.
    let changed: (_ start: CGPoint, _ current: CGPoint) -> Void
    let ended: () -> Void

    func makeUIView(context: Context) -> Area { Area() }

    func updateUIView(_ area: Area, context: Context) {
        area.changed = changed
        area.ended = ended
        area.pan.isEnabled = isEnabled
    }

    static func dismantleUIView(_ area: Area, coordinator: ()) { area.detach() }

    final class Area: UIView, UIGestureRecognizerDelegate {
        /// 화면 왼쪽 끝에서 시작한 것은 쓸어 돌아가기다.
        private static let backSwipeWidth: CGFloat = 24

        let pan = UIPanGestureRecognizer()
        var changed: (CGPoint, CGPoint) -> Void = { _, _ in }
        var ended: () -> Void = {}
        private var start = CGPoint.zero

        init() {
            super.init(frame: .zero)
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.addTarget(self, action: #selector(panned))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, pan.view == nil else { return }
            var next = superview
            while let view = next, !(view is UIScrollView) { next = view.superview }
            guard let scroll = next as? UIScrollView else { return }
            scroll.addGestureRecognizer(pan)
            scroll.panGestureRecognizer.require(toFail: pan)
        }

        /// 제스처는 스크롤 뷰에 달려 있다. 여기서 터치를 받으면 사진이 없는 곳을 쓸었을 때 스크롤되지 않는다.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func detach() { pan.view?.removeGestureRecognizer(pan) }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let moved = pan.translation(in: self)
            let current = pan.location(in: self)
            start = CGPoint(x: current.x - moved.x, y: current.y - moved.y)
            return abs(moved.x) > abs(moved.y) && bounds.contains(start) && convert(start, to: nil).x > Self.backSwipeWidth
        }

        @objc private func panned() {
            switch pan.state {
            case .began, .changed: changed(start, pan.location(in: self))
            case .ended, .cancelled, .failed: ended()
            default: break
            }
        }
    }
}
