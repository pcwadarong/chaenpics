import SwiftUI

/// 사진 그리드의 손짓을 스크롤 뷰에 단다.
/// - 꾹 누르기: 고르기를 시작하거나 누른 칸을 고른다. 누르는 동안 손가락이 움직이면 취소되어 스크롤과 쓸어 돌아가기가 그대로 된다.
/// - 옆으로 끌기: 고르는 중에만 받는다. 위아래로 시작하면 바깥 `ScrollView`가 평소처럼 스크롤한다.
/// - 두 손가락으로 벌리고 오므리기: 칸 크기를 바꾼다. 하는 동안 스크롤을 멈추고, 칸의 탭과 위의 두 손짓은 시작하지 않는다.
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
    /// 칸 크기를 바꾸는 손짓. nil이면 받지 않는다.
    var pinch: Pinch?

    struct Pinch {
        /// 손짓이 달린 곳을 알려 준다. 손가락 없이 단계를 바꿀 때(VoiceOver) 스크롤을 옮기는 데 쓴다.
        let attach: (Area) -> Void
        /// 두 손가락 사이의 가운데. 이 뷰의 왼쪽 위가 원점이다.
        let began: (CGPoint) -> Void
        /// 두 번째 손가락이 닿은 때의 손가락 사이를 1로 잰 배율. 벌리는 중에 단계를 바꿨으면
        /// 손가락 밑의 사진을 제자리에 두려고 스크롤을 옮길 거리를 돌려준다.
        let changed: (CGFloat) -> Shift
        /// 놓은 배율과 놓는 순간의 빠르기(초당 배율). 취소되면 배율이 nil이다. 돌려주는 것은 `changed`와 같다.
        let ended: (_ scale: CGFloat?, _ velocity: CGFloat) -> Shift
        /// 놓은 뒤 새 칸 크기로 돌아가는 중인지. 그동안은 꾹 누르기와 끌어 고르기를 받지 않는다.
        var isSettling: () -> Bool = { false }
    }

    /// 칸 크기를 바꾼 뒤 스크롤을 옮길 거리와, 그리드의 높이가 바뀐 만큼.
    struct Shift: Equatable {
        var offset: CGFloat = 0
        var heightChange: CGFloat = 0
    }

    func zooming(_ pinch: Pinch?) -> Self {
        var area = self
        area.pinch = pinch
        return area
    }

    func makeUIView(context: Context) -> Area { Area() }

    func updateUIView(_ area: Area, context: Context) {
        area.pressed = pressed
        area.changed = changed
        area.ended = ended
        area.pinchHandlers = pinch
        pinch?.attach(area)
        // 인식기는 `.disabled`가 걸린 내용 밖의 스크롤 뷰에 달려 있어, 그리드를 막은 화면(휴지통을 비우는 중)도 따라가게 직접 끈다.
        let isEnabled = context.environment.isEnabled
        area.press.isEnabled = isPressEnabled && isEnabled
        area.pan.isEnabled = isDragEnabled && isEnabled
        area.pinch.isEnabled = pinch != nil && isEnabled
    }

    static func dismantleUIView(_ area: Area, coordinator: ()) { area.detach() }

    final class Area: UIView, UIGestureRecognizerDelegate {
        /// 화면 왼쪽 끝에서 시작한 것은 쓸어 돌아가기다.
        private static let backSwipeWidth: CGFloat = 24

        let pan = UIPanGestureRecognizer()
        let press = UILongPressGestureRecognizer()
        let pinch = UIPinchGestureRecognizer()
        var pinchHandlers: Pinch?
        /// 칸 크기를 바꾼 뒤 맞출 스크롤 자리. 새 배치로 그리드 높이가 바뀐 뒤에 옮긴다.
        private var pendingOffset: (y: CGFloat, height: CGFloat)?
        var pressed: (CGPoint) -> (() -> Void)? = { _ in nil }
        private var pressAction: (() -> Void)?
        var changed: (CGPoint, CGPoint) -> Void = { _, _ in }
        var ended: () -> Void = {}
        private var start = CGPoint.zero
        /// 벌리기에 들어온 손가락과, 두 번째 손가락이 닿은 때의 손가락 사이. `catchUp`을 잰다.
        private var pinchTouches: [UITouch] = []
        private var touchDownDistance: CGFloat?
        /// 인식기가 시작하기 전에 벌린 만큼. 인식기의 배율에 곱한다.
        private var catchUp: CGFloat = 1
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        init() {
            super.init(frame: .zero)
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.addTarget(self, action: #selector(panned))
            press.delegate = self
            // 사진 앱처럼 시스템의 기본(0.5초, 10pt)을 그대로 쓴다. 10pt를 넘게 움직이면 취소되고 스크롤이 이어받는다.
            press.addTarget(self, action: #selector(longPressed))
            pinch.delegate = self
            pinch.addTarget(self, action: #selector(pinched))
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
            scroll.addGestureRecognizer(pinch)
            scroll.panGestureRecognizer.require(toFail: pan)
        }

        /// 제스처는 스크롤 뷰에 달려 있다. 여기서 터치를 받으면 사진이 없는 곳을 쓸었을 때 스크롤되지 않는다.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func detach() {
            (pinch.view as? UIScrollView)?.panGestureRecognizer.isEnabled = true
            pan.view?.removeGestureRecognizer(pan)
            press.view?.removeGestureRecognizer(press)
            pinch.view?.removeGestureRecognizer(pinch)
        }

        enum Gesture: Hashable { case press, pan, pinch }

        /// 벌리는 중에 손가락 하나가 칸에 머물러도 고르기가 시작되지 않고, 고르는 손짓 중에는 크기가 바뀌지 않는다.
        /// 놓은 뒤 새 칸 크기로 돌아가는 동안(`settling`)은 그림과 칸 자리가 달라 고르는 손짓을 받지 않는다.
        nonisolated static func mayBegin(_ gesture: Gesture, while active: Set<Gesture>, settling: Bool = false) -> Bool {
            switch gesture {
            case .pinch: active.isDisjoint(with: [.press, .pan])
            case .press, .pan: !active.contains(.pinch) && !settling
            }
        }

        /// 사진이 적은 폴더를 작게 줄이면 화면 대부분이 그리드 아래 빈자리라 거기서도 받는다. 기준은 가장 가까운 칸이다.
        /// 두 손가락의 가운데가 그리드 위(하위 폴더 줄, 칩, 버튼)면 받지 않는다. 늦게 뗀 손가락이 그 버튼의 탭으로 들어갈 수 있다.
        nonisolated static func pinchMayStart(at point: CGPoint, in grid: CGRect) -> Bool {
            point.y >= grid.minY && point.x >= grid.minX && point.x <= grid.maxX
        }

        private var activeGestures: Set<Gesture> {
            let recognizers: [(Gesture, UIGestureRecognizer)] = [(.press, press), (.pan, pan), (.pinch, pinch)]
            return Set(recognizers.filter { [.began, .changed].contains($0.1.state) }.map(\.0))
        }

        override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            if recognizer === pinch {
                return pinchHandlers != nil && Self.mayBegin(.pinch, while: activeGestures)
                    && Self.pinchMayStart(at: pinch.location(in: self), in: bounds)
            }
            let settling = pinchHandlers?.isSettling() == true
            guard Self.mayBegin(recognizer === press ? .press : .pan, while: activeGestures, settling: settling) else { return false }
            if recognizer === press {
                // 두 손가락이면 벌리기다. 꾹 누르기는 손가락 하나일 때만 칸을 고른다.
                guard press.numberOfTouches == 1 else { return false }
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
        /// 벌리기는 기다리지 않는다. 두 손가락이 칸 위에서 가운데를 거의 그대로 둔 채 벌어지면 꾹 누르기가 언제 실패할지
        /// 시스템에 달려 있어, 그만큼 벌리기가 늦게 시작될 수 있다. 꾹 누르기는 손가락이 둘이면 시작하지 않는다.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            guard recognizer === press, press.isEnabled, other !== pan, other !== pinch,
                  let scroll = press.view as? UIScrollView, other !== scroll.panGestureRecognizer
            else { return false }
            let point = press.location(in: self)
            return bounds.contains(point) && convert(point, to: nil).x > Self.backSwipeWidth && pressed(point) != nil
        }

        /// 두 번째 손가락이 닿은 때의 손가락 사이를 잰다. 앞서 뗀 손가락은 뺀다.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard recognizer === pinch else { return true }
            pinchTouches.removeAll { [.ended, .cancelled].contains($0.phase) }
            pinchTouches.append(touch)
            if pinchTouches.count == 2 {
                touchDownDistance = Self.distance(pinchTouches[0].location(in: self), pinchTouches[1].location(in: self))
            }
            return true
        }

        /// 인식기가 시작하기 전에 벌린 만큼의 배율. UIPinch의 배율은 손가락이 몇 pt 움직여 인식기가 시작한 때를 1로 재서,
        /// 그대로 쓰면 그만큼이 문턱에서 빠진다. 시작한 때의 손가락 사이를 두 번째 손가락이 닿은 때와 견준다.
        /// 잴 수 없거나 터무니없으면(손가락 하나를 뗐다 다시 댄 것 등) 1이다.
        nonisolated static func catchUp(touchDown: CGFloat?, began: CGFloat?, recognizerScale: CGFloat) -> CGFloat {
            guard let touchDown, let began, touchDown > 0, recognizerScale > 0 else { return 1 }
            let value = began / touchDown / recognizerScale
            return value.isFinite && (0.5...2.5).contains(value) ? value : 1
        }

        private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

        /// 스크롤과 같이 시작해도 벌리기가 이기게 한다. 벌리기가 시작되면 스크롤을 멈춘다.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            recognizer === pinch && other === (pinch.view as? UIScrollView)?.panGestureRecognizer
        }

        @objc private func pinched() {
            if pinch.state == .began {
                let began = pinch.numberOfTouches >= 2
                    ? Self.distance(pinch.location(ofTouch: 0, in: self), pinch.location(ofTouch: 1, in: self)) : nil
                catchUp = Self.catchUp(touchDown: touchDownDistance, began: began, recognizerScale: pinch.scale)
            }
            handlePinch(pinch.state, scale: pinch.scale * catchUp, velocity: pinch.velocity * catchUp, at: pinch.location(in: self))
            if [.ended, .cancelled, .failed].contains(pinch.state) {
                pinchTouches = []
                touchDownDistance = nil
                catchUp = 1
            }
        }

        /// 시험에서 손가락 없이 같은 길을 밟을 수 있게 상태를 받아 처리한다. `scale`은 `catchUp`을 곱한 배율이다.
        func handlePinch(_ state: UIGestureRecognizer.State, scale: CGFloat, velocity: CGFloat = 0, at location: CGPoint) {
            guard let scroll = pinch.view as? UIScrollView else { return }
            // 벌리는 중에 칸 크기를 바꿀 수 없게 되어도(검색의 지도 보기) 스크롤은 되살린다.
            if [.ended, .cancelled, .failed].contains(state) { scroll.panGestureRecognizer.isEnabled = true }
            guard let handlers = pinchHandlers else { return }
            switch state {
            case .began:
                // 끄면 하던 스크롤과 미끄러짐이 멈추고, 손가락 둘이 움직여도 스크롤되지 않는다.
                scroll.panGestureRecognizer.isEnabled = false
                scroll.setContentOffset(scroll.contentOffset, animated: false)
                handlers.began(location)
            case .changed:
                shift(handlers.changed(scale))
            case .ended, .cancelled, .failed:
                shift(handlers.ended(state == .ended ? scale : nil, velocity))
            default:
                break
            }
        }

        /// 칸 크기를 바꾼 만큼 스크롤을 옮긴다.
        func shift(_ shift: Shift) {
            guard shift != Shift(), let scroll = pinch.view as? UIScrollView else { return }
            let bottom = scroll.contentSize.height + shift.heightChange - scroll.bounds.height + scroll.adjustedContentInset.bottom
            let top = -scroll.adjustedContentInset.top
            pendingOffset = (max(top, min(max(top, bottom), scroll.contentOffset.y + shift.offset)), bounds.height)
            // 그리드 높이가 그대로면 layoutSubviews가 불리지 않아 다음 차례에 옮긴다.
            // 높이가 바뀔 줄 알았는데 그대로여도 자리는 맞춘다.
            let delay: TimeInterval = shift.heightChange == 0 ? 0 : 0.3
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.applyPendingOffset() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if let pendingOffset, pendingOffset.height != bounds.height { applyPendingOffset() }
        }

        /// 새 배치가 스크롤 뷰에 들어간 뒤에 옮겨야 SwiftUI가 예전 높이로 자리를 되돌리지 않는다.
        private func applyPendingOffset() {
            guard let pendingOffset, let scroll = pinch.view as? UIScrollView else { return }
            self.pendingOffset = nil
            scroll.contentOffset.y = pendingOffset.y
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
