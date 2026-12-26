import SwiftUI

/// 사진 그리드에서 고르는 두 손짓을 스크롤 뷰에 단다.
/// - 꾹 누르기: 고르기를 시작하거나 누른 칸을 고른다. 누르는 동안 손가락이 움직이면 취소되어 스크롤과 쓸어 돌아가기가 그대로 된다.
/// - 옆으로 끌기: 고르는 중에만 받는다. 위아래로 시작하면 바깥 `ScrollView`가 평소처럼 스크롤한다.
/// SwiftUI의 `DragGesture`는 시작한 방향을 보고 스크롤에 넘길 수 없고, 칸마다 꾹 누르기를 달면 칸의 탭과 겹쳐
/// 손을 뗄 때 한 번 더 눌려 고른 칸이 바로 빠진다. 그래서 UIKit의 것을 스크롤 뷰에 하나씩 단다.
struct SelectGestureArea: UIViewRepresentable {
    /// 고르는 화면인지. 아니면 꾹 눌러도 아무 일이 없다.
    let isPressEnabled: Bool
    /// 고르는 중인지. 이때만 옆으로 끌어 고른다.
    let isDragEnabled: Bool
    /// 꾹 누른 곳에서 할 일. 이 뷰의 왼쪽 위가 원점이다. 칸이 없는 곳(칩, 지도, 하위 폴더)이면 nil이라
    /// 인식하지 않고, 그 자리의 버튼은 평소처럼 눌린다.
    let pressed: (CGPoint) -> (() -> Void)?
    /// 시작한 곳과 지금 곳. 이 뷰의 왼쪽 위가 원점이다.
    let changed: (_ start: CGPoint, _ current: CGPoint) -> Void
    let ended: () -> Void

    func makeUIView(context: Context) -> Area { Area() }

    func updateUIView(_ area: Area, context: Context) {
        area.pressed = pressed
        area.changed = changed
        area.ended = ended
        // 인식기는 `.disabled`가 걸린 내용 밖의 스크롤 뷰에 달려 있어, 그리드를 막은 화면(휴지통을 비우는 중)도 따라가게 직접 끈다.
        let isEnabled = context.environment.isEnabled
        area.press.isEnabled = isPressEnabled && isEnabled
        area.pan.isEnabled = isDragEnabled && isEnabled
    }

    static func dismantleUIView(_ area: Area, coordinator: ()) { area.detach() }

    final class Area: UIView, UIGestureRecognizerDelegate {
        /// 화면 왼쪽 끝에서 시작한 것은 쓸어 돌아가기다.
        private static let backSwipeWidth: CGFloat = 24

        let pan = UIPanGestureRecognizer()
        let press = UILongPressGestureRecognizer()
        var pressed: (CGPoint) -> (() -> Void)? = { _ in nil }
        private var pressAction: (() -> Void)?
        var changed: (CGPoint, CGPoint) -> Void = { _, _ in }
        var ended: () -> Void = {}
        private var start = CGPoint.zero
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        init() {
            super.init(frame: .zero)
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.addTarget(self, action: #selector(panned))
            press.delegate = self
            // 사진 앱처럼 시스템의 기본(0.5초, 10pt)을 그대로 쓴다. 10pt를 넘게 움직이면 취소되고 스크롤이 이어받는다.
            press.addTarget(self, action: #selector(longPressed))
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
            scroll.addGestureRecognizer(press)
            scroll.panGestureRecognizer.require(toFail: pan)
        }

        /// 제스처는 스크롤 뷰에 달려 있다. 여기서 터치를 받으면 사진이 없는 곳을 쓸었을 때 스크롤되지 않는다.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func detach() {
            pan.view?.removeGestureRecognizer(pan)
            press.view?.removeGestureRecognizer(press)
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            if recognizer === press {
                let point = press.location(in: self)
                guard bounds.contains(point), convert(point, to: nil).x > Self.backSwipeWidth else { return false }
                pressAction = pressed(point)
                return pressAction != nil
            }
            let moved = pan.translation(in: self)
            let current = pan.location(in: self)
            start = CGPoint(x: current.x - moved.x, y: current.y - moved.y)
            return abs(moved.x) > abs(moved.y) && bounds.contains(start) && convert(start, to: nil).x > Self.backSwipeWidth
        }

        /// 칸의 버튼은 꾹 누르기가 실패한 뒤에 눌린다. 그러지 않으면 버튼이 터치를 먼저 가져가 꾹 누르기가 인식되지 않는다.
        /// SwiftUI는 버튼의 손짓을 스크롤 뷰 위쪽 뷰에 달기도 해서, 달린 뷰로 가리지 않고 누른 곳이 칸인지로 정한다.
        /// 손을 떼거나 움직이면 꾹 누르기는 바로 실패하니 탭과 스크롤은 늦어지지 않는다.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard recognizer === press, press.isEnabled, other !== pan,
                  let scroll = press.view as? UIScrollView, other !== scroll.panGestureRecognizer
            else { return false }
            let point = press.location(in: self)
            return bounds.contains(point) && convert(point, to: nil).x > Self.backSwipeWidth && pressed(point) != nil
        }

        @objc private func panned() {
            switch pan.state {
            case .began, .changed: changed(start, pan.location(in: self))
            case .ended, .cancelled, .failed: ended()
            default: break
            }
        }

        @objc private func longPressed() {
            guard press.state == .began, let pressAction else { return }
            self.pressAction = nil
            pressAction()
            haptic.impactOccurred()
        }
    }
}
