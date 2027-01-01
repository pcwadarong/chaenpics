import SwiftUI

/// 한 화면씩 좌우로 넘긴다. 보이는 장과 그 앞뒤만 만든다.
///
/// SwiftUI의 두 방법은 쓰지 못한다. `ScrollView`의 `scrollPosition`은 두 번째 장으로 들어오면 첫 번째 장이 보인 채 멈추고,
/// `TabView`의 `page`는 상태 막대까지 채운 화면에서 내용이 31pt 아래로 밀린다.
struct Pager<ID: Hashable, Page: View>: UIViewControllerRepresentable {
    let ids: [ID]
    @Binding var selection: ID
    /// 위아래로 끄는 손가락. nil이면 받지 않는다. 옆으로 넘기는 중에는 시작하지 않는다.
    var verticalDrag: VerticalDrag?
    /// 장이 움직이기 시작하면 true, 멈춰서 `selection`을 맞춘 뒤 false가 된다. 그동안 `selection`은 아직 앞 장이다.
    var isTurning: Binding<Bool>?
    /// 두 손가락으로 벌리기, 두 번 누르기, 커진 뒤 한 손가락으로 옮기기. nil이면 받지 않는다.
    var zoom: PagerZoom?
    /// 장 위의 다른 손가락(동영상의 진행 막대)이 잡고 있다. 그동안 장을 넘기지 않고 위아래 끌기와 확대도 시작하지 않는다.
    var holdsPage = false
    /// 보던 장이 목록에서 빠져 바깥에서 다른 장을 고르면, 그 장을 옆에서 밀어 넣는다(지운 뒤 다음 사진). false면 바로 바꾼다.
    var slidesInAfterRemoval = false
    @ViewBuilder let page: (ID) -> Page

    /// 위아래로 끄는 손가락을 받는 곳. 거리와 속도는 위로가 +다.
    struct VerticalDrag {
        /// 지금 끌기를 시작해도 되는지. 라이브 포토를 길게 누르는 중처럼 다른 손가락 동작이 먼저면 false다.
        var canBegin: () -> Bool = { true }
        let changed: (_ lift: CGFloat) -> Void
        let ended: (_ velocity: CGFloat) -> Void
        /// 끌기를 거둔다. 놓은 자리와 상관없이 잡기 전으로 돌아간다. 뒤따라 오는 `ended`는 할 일이 없어야 한다.
        let cancelled: () -> Void
    }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let controller = UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal)
        controller.dataSource = context.coordinator
        controller.delegate = context.coordinator
        controller.view.backgroundColor = .clear
        controller.setViewControllers([context.coordinator.makePage(selection)], direction: .forward, animated: false)
        context.coordinator.addVerticalPan(to: controller)
        context.coordinator.addZoom(to: controller)
        context.coordinator.watchTurning(of: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIPageViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.pager = self
        for case let live as PageController in coordinator.livePages.allObjects { live.rootView = page(live.id) }
        coordinator.showSelectionIfChanged(in: controller)
        coordinator.yieldToEdgeSwipe(in: controller)
        coordinator.cancelZoomIfBlocked()
        coordinator.lockForZoom(controller.view)
        coordinator.shownIds = ids
    }

    func makeCoordinator() -> Coordinator { Coordinator(pager: self) }

    /// 벌리는 중에 화면이 사라지면 벌리기가 끝나지 않아, 꺼 둔 닫기와 쓸어 돌아가기를 여기서도 켠다.
    static func dismantleUIViewController(_ controller: UIPageViewController, coordinator: Coordinator) {
        coordinator.releaseClosers()
    }

    final class PageController: UIHostingController<Page> {
        let id: ID

        init(id: ID, page: Page) {
            self.id = id
            super.init(rootView: page)
            // 옆 장은 화면 밖에서 만들어져 여백이 다르게 잡힌다. 여백은 바깥 화면이 정한다.
            safeAreaRegions = []
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required dynamic init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate,
        PagerMotion {
        var pager: Pager
        /// 미리 만들어 둔 옆 장도 바뀐 값으로 다시 그려야 한다.
        let livePages = NSHashTable<UIViewController>.weakObjects()
        /// 마지막으로 `selection`과 맞춘 장. 넘어가는 동안에는 `viewControllers`가 이미 새 장이라, 보이는 장과 비교하면
        /// 다시 그리기만 해도 예전 장을 끼워 넣는다. 이 값과 비교해 바깥에서 고른 때만 가려낸다.
        private var settledId: ID
        private var settling: Task<Void, Never>?
        /// 앞서 그린 목록. 보던 장이 빠졌을 때 다음 장이 그 뒤였는지 앞이었는지 본다.
        var shownIds: [ID]
        /// 손가락으로 넘기는 상태를 단위 테스트에서 만들 수 없어 바꿔 끼운다.
        var isMoving: @MainActor (UIPageViewController) -> Bool = Coordinator.isScrolling

        init(pager: Pager) {
            self.pager = pager
            settledId = pager.selection
            shownIds = pager.ids
        }

        /// 바깥에서 다른 장을 골랐으면 보여준다.
        func showSelectionIfChanged(in controller: UIPageViewController) {
            guard pager.selection != settledId, !isSliding else { return }
            // 넘어가는 중에 장을 바꿔 끼우면 화면과 값이 어긋난 채 멈출 수 있다.
            guard !isMoving(controller) else { return settleAfterMoving(controller) }
            let removed = settledId
            settledId = pager.selection
            let page = makePage(settledId)
            guard pager.slidesInAfterRemoval, !pager.ids.contains(removed),
                  let from = shownIds.firstIndex(of: removed), let to = shownIds.firstIndex(of: settledId)
            else { return controller.setViewControllers([page], direction: .forward, animated: false) }
            // 사진 앱처럼 지운 자리에 다음 사진이 옆에서 들어온다. 뒤 사진은 오른쪽에서, 마지막 장을 지워 앞 사진으로 가면 왼쪽에서 온다.
            let direction: UIPageViewController.NavigationDirection = to > from ? .forward : .reverse
            isSliding = true
            setTurning(true)
            controller.setViewControllers([page], direction: direction, animated: true) { [weak self, weak controller] _ in
                // 밀어 넣은 뒤에는 옆 장을 예전 목록으로 들고 있어, 같은 장을 움직이지 않고 다시 끼워 옆 장을 새로 받게 한다.
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isSliding = false
                    if let controller, self.settledId == page.id {
                        controller.setViewControllers([page], direction: direction, animated: false)
                    }
                    self.setTurning(false)
                    if let controller { self.showSelectionIfChanged(in: controller) }
                }
            }
        }

        /// 지운 뒤 다음 장을 밀어 넣는 중. 그동안 바깥에서 고른 장은 끝난 뒤에 보여준다.
        private var isSliding = false

        /// 넘기기가 끝난 뒤 보이는 장과 `selection`을 맞춘다. 넘기는 동안 바깥에서 고른 장이 있으면 그 장을 보여준다.
        private func settle(_ controller: UIPageViewController) {
            guard pager.selection == settledId else { return showSelectionIfChanged(in: controller) }
            guard let shown = controller.viewControllers?.first as? PageController, shown.id != settledId else { return }
            settledId = shown.id
            pager.selection = shown.id
        }

        /// 끝났다는 알림이 빠질 때를 대비해, 멈춘 것을 직접 보고도 맞춘다. 늘 맞는다는 보장은 아니다. 손을 댔다 떼며 이어서
        /// 넘기면 시작 알림이 한 번만 올 때가 있고, 그때 끝났다는 알림까지 빠지면 다음에 넘길 때까지 어긋난 채 남는다.
        /// 움직이는 동안은 `isTurning`이 true다. 이 기다림만 false로 되돌려, 끝났다는 알림이 빠져도 켜진 채 남지 않는다.
        private func settleAfterMoving(_ controller: UIPageViewController) {
            guard settling == nil else { return }
            setTurning(true)
            settling = Task { [weak self, weak controller] in
                repeat {
                    try? await Task.sleep(for: .milliseconds(50))
                } while controller.map { self?.isMoving($0) == true } == true
                guard let self else { return }
                settling = nil
                setTurning(false)
                if let controller { settle(controller) }
            }
        }

        private func setTurning(_ isTurning: Bool) {
            guard let binding = pager.isTurning, binding.wrappedValue != isTurning else { return }
            binding.wrappedValue = isTurning
        }

        private var offsetObservations: [NSKeyValueObservation] = []

        /// 시작 알림(`willTransitionTo`)은 손을 댔다 떼며 이어서 넘길 때 빠지기도 한다. 스크롤이 실제로 움직이는 것을 보고도 시작으로 친다.
        func watchTurning(of controller: UIPageViewController) {
            offsetObservations = controller.view.subviews.compactMap { $0 as? UIScrollView }.map { scroll in
                scroll.observe(\.contentOffset) { [weak self, weak controller] _, _ in
                    MainActor.assumeIsolated {
                        guard let self, let controller, self.isMoving(controller) else { return }
                        self.settleAfterMoving(controller)
                    }
                }
            }
        }

        private static func isScrolling(_ controller: UIPageViewController) -> Bool {
            controller.view.subviews.contains { view in
                guard let scroll = view as? UIScrollView else { return false }
                return scroll.isTracking || scroll.isDragging || scroll.isDecelerating
            }
        }

        /// 옆으로 넘기는 스크롤은 위아래 끌기가 아니라고 판정된 뒤에 시작한다. 같이 받으면 비스듬히 쓸 때 장이 넘어가면서
        /// 정보도 열려, 넘어가는 장과 열리는 정보가 어긋날 수 있다.
        func addVerticalPan(to controller: UIPageViewController) {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(verticalPan(_:)))
            pan.delegate = self
            controller.view.addGestureRecognizer(pan)
            verticalPanRecognizer = pan
            for case let scroll as UIScrollView in controller.view.subviews {
                scroll.panGestureRecognizer.require(toFail: pan)
            }
        }

        private var yieldsToEdgeSwipe = false
        private weak var verticalPanRecognizer: UIPanGestureRecognizer?
        /// 위아래 끌기 인식기가 iOS의 닫기에 손가락을 넘기려고 시작했다. 이 손가락으로는 정보를 올리지 않는다.
        private var isHoldingForDismiss = false
        /// 이 손가락을 iOS의 닫기가 받아 화면이 손가락을 따라 작아지는 중이다.
        private var dismissTookOver = false

        /// 사진이 화면을 채우면 왼쪽 끝에서 쓸어 돌아가기가 장을 넘기는 스크롤에 먹힌다. 끝에서 시작한 쓸기는 돌아가기가 먼저 받는다.
        /// 화면에 들어간 뒤에야 내비게이션을 알 수 있어 다시 그릴 때 한 번 건다.
        func yieldToEdgeSwipe(in controller: UIPageViewController) {
            guard !yieldsToEdgeSwipe, let pop = controller.navigationController?.interactivePopGestureRecognizer else { return }
            yieldsToEdgeSwipe = true
            for case let scroll as UIScrollView in controller.view.subviews {
                scroll.panGestureRecognizer.require(toFail: pop)
            }
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            // 손가락이 닿기만 해도 스크롤은 `isTracking`이라 `isMoving`으로는 거를 수 없다. 장이 실제로 움직이는 중만 막는다.
            // 벌리기는 시작할지를 스스로 묻는다(`decidePinch`).
            if recognizer === pinch { return true }
            guard let view = recognizer.view, !Self.isPaging(view), !pager.holdsPage else { return false }
            let gestures = zoomGestures
            switch recognizer {
            case doubleTap: return pager.zoom?.canBegin == true
            case zoomPan: return gestures.movesPhoto
            default:
                guard let pan = recognizer as? UIPanGestureRecognizer, gestures.liftsInfo else { return false }
                // 빠르게 쓸면 시작하는 순간 빠르기가 아직 0이다. 그때는 움직인 거리로 방향을 본다. 0으로 보면 방향이 없어 아무도 받지 않았다.
                let measured = pan.velocity(in: pan.view)
                let velocity = measured == .zero ? pan.translation(in: pan.view) : measured
                // 사진만 보이고 원래 크기에서 아래로 끌면 iOS의 닫기가 받는다. 이 인식기도 같이 시작해 장을 넘기는 스크롤을 막는다.
                // 실패로 물러나면 비스듬히 아래로 끈 손가락을 스크롤이 먼저 잡아 사진이 작아지지 않고 옆 장이 밀려 들어온다.
                isHoldingForDismiss = yieldsToDismiss(.drag(velocity: CGVector(dx: velocity.x, dy: velocity.y)))
                if isHoldingForDismiss { return pager.verticalDrag?.canBegin() ?? true }
                // 위로 끌면 정보를 올린다.
                guard let drag = pager.verticalDrag else { return false }
                return abs(velocity.y) > abs(velocity.x) && drag.canBegin()
            }
        }

        private func yieldsToDismiss(_ motion: PhotoZoom.DismissMotion) -> Bool {
            guard let zoom = pager.zoom else { return false }
            return PhotoZoom.yieldsToDismiss(
                motion, canDismiss: zoom.dismiss != nil, infoProgress: zoom.infoProgress, isZoomed: zoom.isZoomed, isPinching: isPinching
            )
        }

        /// 사진 화면의 끌기와 벌리기가 먼저다. iOS의 닫기와 왼쪽 끝 돌아가기는 사진 화면이 받지 않은 손가락만 받는다.
        /// 커진 사진을 끌거나 오므리는 손가락, 정보를 닫는 아래 끌기가 화면을 닫지 않는다.
        /// iOS의 닫기는 둘째 손가락 기다리기(`SecondFingerGate`)도 기다린다. 한 번 시작하면 늦게 닿은 둘째 손가락이 벌리기에 닿지 않아서다.
        /// 벌리기는 한 손가락이면 손을 뗄 때까지 물러나지 않아 기다리게 하지 않는다.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            // 위아래 끌기는 iOS의 닫기와 함께 시작해야 해서 기다리게 하지 않는다. 정보를 올리는 중에는 둘이 함께 받지 않아 닫기가 끼지 않는다.
            recognizer !== doubleTap && recognizer !== verticalPanRecognizer && recognizer !== pinch
                && DismissGestures.makesWait(other, for: recognizer)
        }

        private static func isPaging(_ view: UIView) -> Bool {
            view.subviews.contains { ($0 as? UIScrollView).map { $0.isDragging || $0.isDecelerating } ?? false }
        }

        /// 사진 버튼은 첫 누름에서 끝나, 함께 받지 않으면 두 번 누르기가 두 번째 누름을 기다리지 못하고 실패한다.
        /// 벌리기는 시작하기 전에는 모두와 함께 받는다. 손가락이 움직이면 SwiftUI의 인식기(`UIKitResponderGestureRecognizer`)나
        /// iOS의 끌어 닫기가 먼저 시작해, 함께 받지 않으면 벌리기가 그때 떨어져 늦게 닿은 둘째 손가락을 받지 못했다(시뮬레이터에서 확인).
        /// 시작한 뒤에는 iOS의 닫기와 함께 받지 않는다. 함께 받으면 커진 사진을 오므리는 손가락에 화면이 닫힌다.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            // 둘째 손가락 기다리기는 잡아 둔 두 손가락이 떨어질 때 끝나는데, 그때 다른 손가락 동작을 끊지 않는다.
            if recognizer is SecondFingerGate || other is SecondFingerGate { return true }
            if let pinch, let view = pinch.view, recognizer === pinch || other === pinch {
                let partner = recognizer === pinch ? other : recognizer
                return pinch.state == .possible || !DismissGestures.dismissRecognizers(around: view).contains(partner)
            }
            return recognizer === doubleTap || (recognizer === verticalPanRecognizer && isHoldingForDismiss)
        }

        // MARK: 확대

        private weak var pinch: TwoFingerPinch?
        private weak var doubleTap: UITapGestureRecognizer?
        private weak var zoomPan: UIPanGestureRecognizer?
        private var isPinching = false

        private var zoomGestures: PhotoZoom.Gestures {
            PhotoZoom.gestures(isZoomed: pager.zoom?.isZoomed == true, isPinching: isPinching)
        }

        /// 확대 손가락을 단다. 장을 넘기는 스크롤과 위아래 끌기는 한 손가락만 받아, 두 손가락은 벌리기가 받는다.
        func addZoom(to controller: UIPageViewController) {
            guard pager.zoom != nil else { return }
            let view = controller.view!
            let pinch = TwoFingerPinch(target: self, action: #selector(pinched(_:)))
            pinch.secondFingerLanded = { [weak self] in self?.secondFingerLanded() }
            pinch.decide = { [weak self] scale, velocity in self?.decidePinch(scale: scale, velocity: velocity) ?? .fail }
            // 벌리기가 끝나면 장 넘기기 잠금을 다시 맞춘다. 배율이 그대로면 다시 그리지 않아 여기서 푼다.
            pinch.didReset = { [weak self, weak view] in
                self?.undoingForPinch = false
                self?.holdsTwoFingers = false
                self?.releaseClosers()
                if let view { self?.lockForZoom(view) }
            }
            let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            doubleTap.numberOfTapsRequired = 2
            // 사진만 볼 때 한 번 누르기는 하는 일이 없지만, 정보가 열렸을 때 사진을 눌러 닫는 것이 두 번째 누름을 기다리지 않게 한다.
            doubleTap.delaysTouchesEnded = false
            let zoomPan = UIPanGestureRecognizer(target: self, action: #selector(zoomPanned(_:)))
            zoomPan.maximumNumberOfTouches = 1
            for recognizer in [pinch, doubleTap, zoomPan] as [UIGestureRecognizer] {
                recognizer.delegate = self
                view.addGestureRecognizer(recognizer)
            }
            for case let pan as UIPanGestureRecognizer in view.gestureRecognizers ?? [] where pan !== zoomPan {
                pan.maximumNumberOfTouches = 1
            }
            let gate = SecondFingerGate(target: nil, action: nil)
            gate.cancelsTouchesInView = false
            gate.delaysTouchesEnded = false
            gate.delegate = self
            gate.keepsTwoFingers = { [weak self] in self?.pager.zoom?.isZoomed == true }
            view.addGestureRecognizer(gate)
            // 장을 넘기는 스크롤은 한 번 시작하면 늦게 닿은 둘째 손가락이 벌리기에 닿지 않아, 둘째 손가락을 잠깐 기다린 뒤 시작한다.
            for case let scroll as UIScrollView in view.subviews {
                scroll.panGestureRecognizer.maximumNumberOfTouches = 1
                scroll.panGestureRecognizer.require(toFail: gate)
            }
            self.pinch = pinch
            self.doubleTap = doubleTap
            self.zoomPan = zoomPan
        }

        /// 벌리거나 끄는 중에 i로 정보가 열리면 그 손가락 동작을 취소한다. 두 손가락이 남아 있어도 정보가 열린 채 다시 커지지 않고,
        /// 취소가 `pinched`의 끝으로 와 장 넘기기와 위로 쓸기의 잠금도 풀린다.
        /// 다시 그리는 중에 취소하면 취소 동작이 그 자리에서 화면 상태를 바꿀 수 있어 다음 차례로 미룬다. 그사이 정보를 닫고
        /// 새로 시작한 손짓은 끊지 않게, 미룬 뒤에 아직 막혔는지 다시 본다. 그사이 온 움직임은 `ZoomTracking`이 무시한다.
        func cancelZoomIfBlocked() {
            guard isZoomBlocked, !activeZoomRecognizers.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, isZoomBlocked else { return }
                for recognizer in activeZoomRecognizers {
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                }
            }
        }

        private var isZoomBlocked: Bool { pager.zoom?.canBegin == false }

        private var activeZoomRecognizers: [UIGestureRecognizer] {
            [pinch, zoomPan].compactMap(\.self).filter { $0.state == .began || $0.state == .changed }
        }

        /// 커져 있거나 벌리는 중에는 장이 넘어가지 않게 스크롤을 끈다. 끄면 하던 스크롤도 멈춘다.
        func lockForZoom(_ view: UIView) {
            let turnsPage = zoomGestures.turnsPage && !pager.holdsPage && !holdsTwoFingers
            for case let scroll as UIScrollView in view.subviews where scroll.isScrollEnabled != turnsPage {
                scroll.isScrollEnabled = turnsPage
            }
        }

        @objc private func pinched(_ pinch: TwoFingerPinch) {
            guard let zoom = pager.zoom, let view = pinch.view else { return }
            switch pinch.state {
            case .began:
                isPinching = true
                lockForZoom(view)
                zoom.pinch(pinch.scale, pinch.location(in: view), view.bounds.size, .moved)
            case .changed:
                // 한 손가락을 먼저 떼면 가운데가 남은 손가락으로 튄다. 두 손가락일 때만 따라간다.
                guard pinch.pairCount >= 2 else { return }
                // 다시 대거나 셋째 손가락으로 바뀌면 가운데가 달라져, 그 자리와 배율 1에서 새로 잰다.
                let phase: ZoomTracking.PinchPhase = pinch.takeRegrab() ? .regrabbed : .moved
                zoom.pinch(pinch.scale, pinch.location(in: view), view.bounds.size, phase)
            case .ended, .cancelled, .failed:
                isPinching = false
                zoom.pinch(pinch.scale, pinch.location(in: view), view.bounds.size, .ended)
                // 배율이 그대로면 다시 그리지 않아 여기서 푼다. 커진 채 놓았으면 계속 잠긴다.
                lockForZoom(view)
            default: break
            }
        }

        /// 지금 벌리기를 시작할지. 사진만 보이고 원래 크기에서 오므리면 iOS의 닫기에 넘기고, 거둔 동작이 아직 풀리는 중이면 기다린다.
        private func decidePinch(scale: CGFloat, velocity: CGFloat) -> PinchSequence.Decision {
            guard let zoom = pager.zoom, let pinch, let view = pinch.view, !pager.holdsPage else { return .wait }
            // 창에서 빠진 화면은 끌 닫기를 찾지 못해, 시작하면 닫기가 켜진 채 벌리기가 돈다.
            guard view.window != nil else { return .fail }
            if !undoingForPinch, zoom.pinchDismisses, yieldsToDismiss(.pinch(scale: scale, velocity: velocity)) { return .fail }
            guard zoom.canBegin, !Self.isPaging(view) else { return .wait }
            undoingForPinch = false
            // 벌리기가 시작하면 장 넘기기를 끄고(`lockForZoom`), 넘길 스크롤이 없으면 쓸어 돌아가기가 손가락을 받는다.
            hold(DismissGestures.dismissRecognizers(around: view) + Self.contentPop(around: view))
            return .begin
        }

        /// 벌리기가 받을 두 손가락이 닿아 있다. 그동안 장을 넘기지 않아, 한 손가락 동작을 거두는 사이 남은 손가락으로 장이 넘어가지 않는다.
        /// 거둔 동작이 화면을 다시 그려도(`lockForZoom`) 풀리지 않고, 벌리기가 끝나면 푼다.
        private var holdsTwoFingers = false

        /// 둘째 손가락이 닿아 거둔 동작이 있다. 그 손짓에서는 오므려도 iOS의 닫기에 넘기지 않는다. 닫기는 이미 거뒀다.
        private var undoingForPinch = false

        /// 한 손가락이 먼저 닿아 시작한 동작을 거두고 벌리기에 넘긴다. 올리던 정보는 닫고, 끌어 닫으려고 들고 있던 손가락과
        /// iOS의 닫기는 놓아도 닫지 않게 취소하고, 옮기던 사진은 그 자리에 둔다.
        private func secondFingerLanded() {
            guard let zoom = pager.zoom else { return }
            let rule = PhotoZoom.secondFinger(
                landedDuring: oneFingerMotion(), holdsPage: pager.holdsPage, hasImage: zoom.hasImage, infoProgress: zoom.infoProgress
            )
            guard rule.zooms else { return }
            if let view = pinch?.view, !Self.isPaging(view) {
                holdsTwoFingers = true
                lockForZoom(view)
                hold(Self.contentPop(around: view))
            }
            // 커진 사진의 두 손가락은 오므려도 닫지 않는다.
            if let view = pinch?.view {
                let closers = DismissGestures.dismissRecognizers(around: view)
                // 거둘 동작이 없어도 한 손가락 끌어 닫기(팬)는 끈다. 켜 두면 옆으로 움직인 첫 손가락을 벌리기가 시작하기 전에 받아 화면이 닫혔다.
                // 두 손가락 오므려 닫기는 팬이 아니라 그대로 두어, 원래 크기에서 늦게 닿은 둘째 손가락으로 오므려도 닫힌다.
                hold(rule.undoes != nil || zoom.isZoomed ? closers : closers.filter { $0 is UIPanGestureRecognizer })
            }
            guard let motion = rule.undoes else { return }
            undoingForPinch = true
            switch motion {
            case .liftingInfo:
                // 잡은 자리로 되돌려 놓기만 하면, 닫히는 중에 반 넘은 자리에서 잡았을 때 취소의 `ended(0)`이 다시 연다.
                pager.verticalDrag?.cancelled()
                cancel(verticalPanRecognizer)
            case .closing: cancel(verticalPanRecognizer)
            case .movingPhoto: cancel(zoomPan)
            }
        }

        /// 벌리기가 받는 동안 화면을 닫는 손가락을 끈다. 끄면 하던 닫기는 제자리로 돌아오고, 벌리기가 끝나면 다시 켠다.
        /// 벌리기가 시작했거나 한 손가락 동작을 거둔 손짓, 커진 사진의 두 손가락에서는 iOS의 닫기를 끈다. 첫 손가락이 오래 닿아 있으면
        /// 둘째 손가락 기다리기가 이미 물러나, 늦게 닿은 둘째 손가락을 iOS의 닫기가 받을 수 있다.
        /// 장 넘기기를 끈 동안에는 iOS 26의 가운데에서 쓸어 돌아가기도 끈다. 넘길 스크롤이 없으면 벌리던 손가락을 돌아가기가 받아
        /// 화면이 닫혔다(시뮬레이터에서 확인).
        private func hold(_ recognizers: [UIGestureRecognizer]) {
            for recognizer in recognizers where !heldClosers.contains(recognizer) {
                if DismissGestures.lock(recognizer) { heldClosers.add(recognizer) }
            }
        }

        /// 두 번 불러도 한 번만 푼다.
        func releaseClosers() {
            for recognizer in heldClosers.allObjects { DismissGestures.unlock(recognizer) }
            heldClosers.removeAllObjects()
        }

        private let heldClosers = NSHashTable<UIGestureRecognizer>.weakObjects()

        private static func contentPop(around view: UIView) -> [UIGestureRecognizer] {
            guard #available(iOS 26, *) else { return [] }
            let navigation = sequence(first: view as UIResponder, next: { $0.next }).first { $0 is UINavigationController }
            return [(navigation as? UINavigationController)?.interactiveContentPopGestureRecognizer].compactMap { $0 }
        }

        private func oneFingerMotion() -> PhotoZoom.OneFingerMotion? {
            let active: (UIGestureRecognizer?) -> Bool = { [.began, .changed].contains($0?.state) }
            if active(zoomPan) { return .movingPhoto }
            if active(verticalPanRecognizer) { return isHoldingForDismiss ? .closing : .liftingInfo }
            return nil
        }

        /// 끄거나 켜면 하던 동작이 취소로 끝난다.
        private func cancel(_ recognizer: UIGestureRecognizer?) {
            guard let recognizer, recognizer.isEnabled else { return }
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }

        @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
            guard tap.state == .ended, let zoom = pager.zoom, let view = tap.view else { return }
            zoom.doubleTap(tap.location(in: view), view.bounds.size)
        }

        @objc private func zoomPanned(_ pan: UIPanGestureRecognizer) {
            guard let zoom = pager.zoom, let view = pan.view else { return }
            let translation = pan.translation(in: view)
            let moved = CGSize(width: translation.x, height: translation.y)
            switch pan.state {
            case .began, .changed: zoom.pan(moved, view.bounds.size, nil)
            case .ended:
                let velocity = pan.velocity(in: view)
                zoom.pan(moved, view.bounds.size, CGSize(width: velocity.x, height: velocity.y))
            case .cancelled, .failed: zoom.pan(moved, view.bounds.size, .zero)
            default: break
            }
        }

        @objc private func verticalPan(_ pan: UIPanGestureRecognizer) {
            guard !isHoldingForDismiss else { return holdForDismiss(pan) }
            guard let drag = pager.verticalDrag else { return }
            switch pan.state {
            case .began, .changed: drag.changed(-pan.translation(in: pan.view).y)
            case .ended: drag.ended(-pan.velocity(in: pan.view).y)
            case .cancelled, .failed: drag.ended(0)
            default: break
            }
        }

        /// iOS의 닫기는 거의 곧게 누른 채 내린 손가락만 받는다(시뮬레이터에서 확인). 빠르게 쓸거나 비스듬히 내린 손가락은 받지 않아
        /// 아무 일도 없었다. 그 손가락이 닫을 만큼 내려왔으면 놓을 때 닫는다. 닫힐 때도 보던 사진의 칸으로 줄어든다.
        private func holdForDismiss(_ pan: UIPanGestureRecognizer) {
            let recognizers = DismissGestures.dismissRecognizers(around: pan.view ?? UIView())
            if recognizers.contains(where: { $0.state == .began || $0.state == .changed }) { dismissTookOver = true }
            guard [.ended, .cancelled, .failed].contains(pan.state) else { return }
            defer {
                isHoldingForDismiss = false
                dismissTookOver = false
            }
            let translation = pan.translation(in: pan.view)
            let velocity = pan.velocity(in: pan.view)
            guard pan.state == .ended, !dismissTookOver, recognizers.contains(where: \.isEnabled),
                  PhotoZoom.closesOnRelease(
                      translation: CGVector(dx: translation.x, dy: translation.y), velocity: CGVector(dx: velocity.x, dy: velocity.y)
                  )
            else { return }
            pager.zoom?.dismiss?()
        }

        func makePage(_ id: ID) -> PageController {
            let page = PageController(id: id, page: pager.page(id))
            livePages.add(page)
            return page
        }

        func pageViewController(
            _ controller: UIPageViewController, viewControllerBefore viewController: UIViewController
        ) -> UIViewController? {
            neighbor(of: viewController, offset: -1)
        }

        func pageViewController(
            _ controller: UIPageViewController, viewControllerAfter viewController: UIViewController
        ) -> UIViewController? {
            neighbor(of: viewController, offset: 1)
        }

        func pageViewController(
            _ controller: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]
        ) {
            settleAfterMoving(controller)
        }

        func pageViewController(
            _ controller: UIPageViewController,
            didFinishAnimating finished: Bool,
            previousViewControllers: [UIViewController],
            transitionCompleted completed: Bool
        ) {
            settle(controller)
        }

        private func neighbor(of viewController: UIViewController, offset: Int) -> UIViewController? {
            guard let id = (viewController as? PageController)?.id, let index = pager.ids.firstIndex(of: id),
                  pager.ids.indices.contains(index + offset)
            else { return nil }
            return makePage(pager.ids[index + offset])
        }
    }
}

/// 확대하는 손가락. 자리는 모두 보이는 장의 왼쪽 위에서 재고, `bounds`는 장의 크기다.
/// 커져 있거나 벌리는 중에는 장을 넘기지 않고 위아래 끌기도 받지 않는다(`PhotoZoom.gestures`).
struct PagerZoom {
    /// 지금 벌리거나 두 번 눌러 키울 수 있는지.
    let canBegin: Bool
    let isZoomed: Bool
    /// 화면을 닫는다. nil이면 아래로 끌거나 오므려 닫지 않는다. iOS의 확대 전환으로 들어왔을 때만 닫는 손가락이 있다.
    /// 끄는 동안은 iOS의 닫기가 받고, iOS가 받지 않은 빠른 쓸기나 비스듬한 끌기는 놓을 때 이것으로 닫는다.
    var dismiss: (() -> Void)?
    /// 오므려서도 닫히는지. 전체 화면으로 띄운 확대 전환은 아래로 끌기로만 닫혀(시뮬레이터에서 확인), 그때는 오므리기를 넘기지 않는다.
    var pinchDismisses = true
    /// 정보가 올라온 정도. 0이면 사진만 보인다.
    var infoProgress: CGFloat = 0
    /// 그림을 받았는지. 받기 전에는 둘째 손가락이 닿아도 하던 한 손가락 동작을 거두지 않는다.
    var hasImage = true
    /// 벌리기 시작한 때부터의 배율과 두 손가락 가운데. 끝나면 `ended`가 true다.
    let pinch: (_ ratio: CGFloat, _ location: CGPoint, _ bounds: CGSize, _ phase: ZoomTracking.PinchPhase) -> Void
    /// 커진 사진을 끈 거리. 끝나면 놓을 때의 속도(pt/초)를 준다.
    let pan: (_ translation: CGSize, _ bounds: CGSize, _ endVelocity: CGSize?) -> Void
    let doubleTap: (_ location: CGPoint, _ bounds: CGSize) -> Void
}

extension PagerZoom {
    /// 그림 한 장을 키우는 손가락. 크게 보는 화면(사진 화면, 얼굴 크게 보기)이 모두 이것으로 `tracking`을 고쳐 같게 움직인다.
    /// 손을 뗀 자리로는 움직임 줄이기를 따라 옮기고, 그 뒤 `settled`를 부른다. 그림이 없으면(읽는 중) 손가락을 받지 않는다.
    @MainActor
    static func image(
        _ image: UIImage?, tracking: Binding<ZoomTracking>, canBegin: Bool, reduceMotion: Bool,
        dismiss: (() -> Void)? = nil, pinchDismisses: Bool = true, infoProgress: CGFloat = 0,
        settled: @escaping (_ step: ZoomTracking.Step, _ image: UIImage, _ container: CGSize) -> Void = { _, _, _ in }
    ) -> PagerZoom {
        func apply(_ step: ZoomTracking.Step, _ image: UIImage, _ bounds: CGSize) {
            if let zoom = step.settled {
                withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)) { tracking.wrappedValue.settle(to: zoom) }
            }
            settled(step, image, bounds)
        }
        // Pager는 자리를 장의 왼쪽 위에서 재고, `PhotoZoom`은 화면 가운데에서 잰다.
        func centered(_ location: CGPoint, in bounds: CGSize) -> CGPoint {
            CGPoint(x: location.x - bounds.width / 2, y: location.y - bounds.height / 2)
        }
        return PagerZoom(
            canBegin: canBegin,
            isZoomed: tracking.wrappedValue.zoom.isZoomed,
            dismiss: dismiss,
            pinchDismisses: pinchDismisses,
            infoProgress: infoProgress,
            hasImage: image != nil,
            pinch: { ratio, location, bounds, phase in
                guard let image else { return }
                let step = tracking.wrappedValue.pinch(
                    ratio: ratio, at: centered(location, in: bounds), phase: phase, canZoom: canBegin,
                    content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image, bounds)
            },
            pan: { translation, bounds, velocity in
                guard let image else { return }
                let step = tracking.wrappedValue.pan(
                    by: translation, velocity: velocity, canZoom: canBegin,
                    content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image, bounds)
            },
            doubleTap: { location, bounds in
                guard let image, canBegin else { return }
                let step = tracking.wrappedValue.doubleTap(
                    at: centered(location, in: bounds), content: PhotoZoom.fitted(image.size, in: bounds), container: bounds
                )
                apply(step, image, bounds)
            }
        )
    }
}

/// 손가락으로 넘기는 상태를 단위 테스트에서 만들 때 쓴다. 장의 종류와 상관없이 `Coordinator`를 꺼내도록 따로 둔다.
@MainActor
protocol PagerMotion: AnyObject {
    var isMoving: @MainActor (UIPageViewController) -> Bool { get set }
}
