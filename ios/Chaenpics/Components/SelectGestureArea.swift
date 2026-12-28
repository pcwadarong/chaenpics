import SwiftUI

/// 사진 그리드의 손짓을 스크롤 뷰에 단다.
/// - 꾹 누르기: 고르기를 시작하거나 누른 칸을 고른다. 알아듣기 전에 손가락이 움직이면 취소되어 스크롤과 쓸어 돌아가기가 그대로 된다.
///   알아들은 뒤 손을 떼지 않고 끌면 사진 앱처럼 지나간 칸을 이어서 고른다. 이때는 위아래로 끌어도 스크롤하지 않는다.
/// - 옆으로 끌기: 고르는 중에만 받는다. 위아래로 시작하면 바깥 `ScrollView`가 평소처럼 스크롤한다.
/// - 끌어 고르는 동안 손가락이 보이는 영역의 위나 아래 끝에 가면 그쪽으로 저절로 스크롤하며 계속 고른다.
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
    /// 시작한 곳과 지금 곳. 이 뷰의 왼쪽 위가 원점이다. 꾹 누른 뒤 끌 때도 부른다.
    /// 지금 곳은 보이는 영역 안으로 당겨 둔다. 저절로 스크롤하는 동안 손가락이 끝 밖에 있어도 끝 줄의 칸을 가리킨다.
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
        /// 놓은 배율. 취소되면 nil이다. 돌려주는 것은 `changed`와 같다.
        let ended: (CGFloat?) -> Shift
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
        let pinch = GridPinchRecognizer()
        var pinchHandlers: Pinch?
        /// 칸 크기를 바꾼 뒤 맞출 스크롤 자리. 새 배치로 그리드 높이가 바뀐 뒤에 옮긴다.
        private var pendingOffset: (y: CGFloat, height: CGFloat)?
        var pressed: (CGPoint) -> (() -> Void)? = { _ in nil }
        private var pressAction: (() -> Void)?
        var changed: (CGPoint, CGPoint) -> Void = { _, _ in }
        var ended: () -> Void = {}
        private var start = CGPoint.zero
        /// 꾹 누르기를 알아들은 뒤 손가락이 움직였는지. 움직이기 전에 떼면 누른 칸만 고른 채 끝난다.
        private var hasMovedAfterPress = false
        private var autoScroll: CADisplayLink?
        private var lastScrollTime: CFTimeInterval?
        /// 이번 끌기에서 저절로 스크롤한 적이 있는지. 있으면 시작한 곳이 화면 밖이라 방향 조건 없이 끝에서 스크롤한다.
        private var hasAutoScrolled = false
        /// 꾹 누르기나 옆으로 끌기로 고르는 중인지. 그리드가 사라질 때 끝내지 않으면 다음 끌기가 그사이 고른 것을 되돌린다.
        private var isDragging = false
        private let haptic = UIImpactFeedbackGenerator(style: .light)

        /// 끝에서 이만큼 안쪽부터 저절로 스크롤한다. 손가락 끝이 닿는 높이쯤이다.
        nonisolated static let autoScrollEdge: CGFloat = 60
        /// 가장 빠른 스크롤(pt/초). 끝 밖에 있으면 이 빠르기다. 1만 장도 몇 초 안에 지나가되 칸이 보일 만큼이다.
        nonisolated static let autoScrollMaxSpeed: CGFloat = 1_400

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
        }

        /// 제스처는 스크롤 뷰에 달려 있다. 여기서 터치를 받으면 사진이 없는 곳을 쓸었을 때 스크롤되지 않는다.
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }

        func detach() {
            stopAutoScroll()
            // 끄던 중에 그리드가 사라졌을 때다. SwiftUI가 뷰를 떼는 중이라 고르기 상태는 다음 차례에 바꾼다.
            if isDragging {
                isDragging = false
                DispatchQueue.main.async(execute: ended)
            }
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
                guard bounds.contains(point), convert(point, to: nil).x > Self.backSwipeWidth, !isOnScrollIndicator(point) else { return false }
                pressAction = pressed(point)
                return pressAction != nil
            }
            // 꾹 누른 채 끄는 중에는 그 손짓이 고른다. 시작한 곳을 덮어쓰지 않는다.
            guard ![.began, .changed].contains(press.state) else { return false }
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
        /// 옆으로 끌기는 스크롤보다 먼저 정한다. `require(toFail:)`로 걸면 떼어 낸 뒤에도 스크롤 뷰에 관계가 남아, 그리드를 다시 그릴 때마다 쌓인다.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            if recognizer === pan { return other === (pan.view as? UIScrollView)?.panGestureRecognizer }
            guard recognizer === press, press.isEnabled, other !== pan, other !== pinch,
                  let scroll = press.view as? UIScrollView, other !== scroll.panGestureRecognizer
            else { return false }
            let point = press.location(in: self)
            return bounds.contains(point) && convert(point, to: nil).x > Self.backSwipeWidth && !isOnScrollIndicator(point)
                && pressed(point) != nil
        }

        /// 떠 있는 스크롤 막대를 잡았는지. 잡고 끌면 긴 목록을 빠르게 옮기는 시스템 손짓이라 칸 고르기를 시작하지 않는다.
        /// 막대는 공개된 뷰가 아니라 이름으로 찾고, 못 찾으면 예전처럼 고르기가 시작된다.
        private func isOnScrollIndicator(_ point: CGPoint) -> Bool {
            guard let scroll = press.view as? UIScrollView else { return false }
            let inScroll = convert(point, to: scroll)
            return scroll.subviews.contains { view in
                !view.isHidden && view.alpha > 0.01 && String(describing: type(of: view)).contains("ScrollIndicator")
                    && view.frame.insetBy(dx: -Self.indicatorSlop, dy: -Self.indicatorSlop).contains(inScroll)
            }
        }

        /// 막대는 몇 pt로 가늘어서 손가락이 조금 비껴도 막대로 본다.
        private static let indicatorSlop: CGFloat = 16

        /// 스크롤하던 중에 둘째 손가락이 닿아도 벌리기가 시작되게 한다. 시작하면 스크롤을 끈다(`handlePinch`).
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            recognizer === pinch && other === (pinch.view as? UIScrollView)?.panGestureRecognizer
        }

        @objc private func pinched() {
            handlePinch(pinch.state, scale: pinch.scale, at: pinch.location(in: self))
        }

        /// 시험에서 손가락 없이 같은 길을 밟을 수 있게 상태를 받아 처리한다.
        func handlePinch(_ state: UIGestureRecognizer.State, scale: CGFloat, at location: CGPoint) {
            guard let scroll = pinch.view as? UIScrollView else { return }
            // 벌리는 중에 칸 크기를 바꿀 수 없게 되어도(검색의 지도 보기) 스크롤은 되살린다.
            if [.ended, .cancelled, .failed].contains(state) { scroll.panGestureRecognizer.isEnabled = true }
            guard let handlers = pinchHandlers else { return }
            switch state {
            case .began:
                // 둘째 손가락이 닿고 처음 움직인 차례다. 끄면 하던 스크롤과 미끄러짐이 그 자리에 멈추고, 손가락 둘이 움직여도 스크롤되지 않는다.
                // 다시 켠 스크롤은 대고 있던 손가락을 받지 않아, 하나를 먼저 떼고 남은 손가락을 움직여도 목록이 흐르지 않는다.
                scroll.panGestureRecognizer.isEnabled = false
                scroll.setContentOffset(scroll.contentOffset, animated: false)
                handlers.began(location)
            case .changed:
                shift(handlers.changed(scale))
            case .ended, .cancelled, .failed:
                shift(handlers.ended(state == .ended ? scale : nil))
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
            case .began:
                beginDrag()
                follow(pan)
            case .changed:
                follow(pan)
            case .ended, .cancelled, .failed:
                endDrag()
            default: break
            }
        }

        private func beginDrag() {
            isDragging = true
            hasAutoScrolled = false
        }

        private func endDrag() {
            stopAutoScroll()
            guard isDragging else { return }
            isDragging = false
            ended()
        }

        @objc private func longPressed() {
            switch press.state {
            case .began:
                start = fingerLocation(of: press, in: self)
                hasMovedAfterPress = false
                guard let pressAction else { return }
                self.pressAction = nil
                beginDrag()
                pressAction()
                haptic.impactOccurred()
            case .changed:
                // 알아들을 때의 시스템 문턱(10pt)만큼 움직여야 끌기로 본다. 이미 고른 칸을 꾹 누르고 떼면 빠지지 않는다.
                let point = fingerLocation(of: press, in: self)
                if !hasMovedAfterPress { hasMovedAfterPress = hypot(point.x - start.x, point.y - start.y) > Self.pressDragSlop }
                if hasMovedAfterPress { follow(press) }
            case .ended, .cancelled, .failed:
                endDrag()
            default: break
            }
        }

        /// 첫 손가락의 자리. 끄는 중에 둘째 손가락이 닿으면 `location(in:)`은 두 손가락의 가운데라 고르는 칸이 튄다.
        private func fingerLocation(of recognizer: UIGestureRecognizer, in view: UIView) -> CGPoint {
            recognizer.numberOfTouches > 0 ? recognizer.location(ofTouch: 0, in: view) : recognizer.location(in: view)
        }

        private static let pressDragSlop: CGFloat = 10

        /// 끄는 손가락을 따라 고르고, 끝에 가까우면 저절로 스크롤을 건다.
        private func follow(_ recognizer: UIGestureRecognizer) {
            changed(start, clampedLocation(of: recognizer))
            if autoScrollSpeed(following: recognizer) == 0 { stopAutoScroll() } else { startAutoScroll() }
        }

        private func autoScrollSpeed(following recognizer: UIGestureRecognizer) -> CGFloat {
            guard let scroll = pan.view as? UIScrollView else { return 0 }
            return Self.autoScrollSpeed(
                at: fingerLocation(of: recognizer, in: scroll).y, from: convert(start, to: scroll).y,
                in: Self.visibleRange(of: scroll), hasScrolled: hasAutoScrolled
            )
        }

        /// 시작한 곳에서 그 끝 쪽으로 끌어 간 때만 스크롤한다. 아래 끝 줄을 옆으로 끌어 고르는 동안 목록이 흐르지 않는다.
        /// 한 번 스크롤한 뒤에는 시작한 곳이 화면 밖으로 나가 방향을 잴 수 없어, 어느 끝이든 스크롤해 손을 떼지 않고 되돌아갈 수 있다.
        nonisolated static func autoScrollSpeed(
            at y: CGFloat, from startY: CGFloat, in visible: ClosedRange<CGFloat>, hasScrolled: Bool
        ) -> CGFloat {
            let speed = autoScrollSpeed(at: y, in: visible)
            if hasScrolled { return speed }
            let moved = y - startY
            return speed * moved > 0 && abs(moved) > autoScrollEdge / 2 ? speed : 0
        }

        /// 보이는 영역 안으로 당긴 손가락 자리. 칸 사이 틈에 걸리지 않게 끝에서 1pt 안쪽이다.
        private func clampedLocation(of recognizer: UIGestureRecognizer) -> CGPoint {
            let point = fingerLocation(of: recognizer, in: self)
            guard let scroll = pan.view as? UIScrollView else { return point }
            let visible = Self.visibleRange(of: scroll)
            let top = convert(CGPoint(x: 0, y: visible.lowerBound), from: scroll).y + 1
            let bottom = convert(CGPoint(x: 0, y: visible.upperBound), from: scroll).y - 1
            guard top < bottom else { return point }
            return CGPoint(x: min(max(point.x, 0), max(bounds.width - 1, 0)), y: min(max(point.y, top), bottom))
        }

        /// 스크롤 뷰 안에서 가려지지 않은 세로 범위. 위의 내비게이션 막대와 아래 안전 영역을 뺀다.
        private static func visibleRange(of scroll: UIScrollView) -> ClosedRange<CGFloat> {
            let top = scroll.bounds.minY + scroll.adjustedContentInset.top
            return top...max(top, scroll.bounds.maxY - scroll.adjustedContentInset.bottom)
        }

        /// 손가락 높이에서의 스크롤 빠르기(pt/초). 위로는 음수다. 끝에 가까울수록 빠르고 끝 밖이면 가장 빠르다.
        nonisolated static func autoScrollSpeed(at y: CGFloat, in visible: ClosedRange<CGFloat>) -> CGFloat {
            let edge = min(autoScrollEdge, (visible.upperBound - visible.lowerBound) / 3)
            guard edge > 0 else { return 0 }
            let fromTop = y - visible.lowerBound
            let fromBottom = visible.upperBound - y
            if fromTop < edge { return -autoScrollMaxSpeed * min(1, (edge - fromTop) / edge) }
            if fromBottom < edge { return autoScrollMaxSpeed * min(1, (edge - fromBottom) / edge) }
            return 0
        }

        private func startAutoScroll() {
            guard autoScroll == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(autoScrolled(_:)))
            link.add(to: .main, forMode: .common)
            autoScroll = link
            lastScrollTime = nil
        }

        private func stopAutoScroll() {
            autoScroll?.invalidate()
            autoScroll = nil
            lastScrollTime = nil
        }

        @objc private func autoScrolled(_ link: CADisplayLink) {
            let recognizer: UIGestureRecognizer? = [press, pan].first { [.began, .changed].contains($0.state) }
            guard let recognizer, let scroll = pan.view as? UIScrollView else { return stopAutoScroll() }
            let elapsed = lastScrollTime.map { link.timestamp - $0 } ?? link.duration
            lastScrollTime = link.timestamp
            let speed = autoScrollSpeed(following: recognizer)
            let top = -scroll.adjustedContentInset.top
            let bottom = max(top, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            let y = min(max(scroll.contentOffset.y + speed * CGFloat(min(elapsed, 0.05)), top), bottom)
            guard speed != 0, y != scroll.contentOffset.y else { return }
            scroll.contentOffset.y = y
            hasAutoScrolled = true
            changed(start, clampedLocation(of: recognizer))
        }
    }
}
