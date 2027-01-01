import CoreGraphics

/// 사진 화면에서 사진을 얼마나 키우고 어디로 옮겼는지. 사진 앱처럼 두 손가락으로 벌리거나 두 번 눌러 키우고, 커진 동안 한 손가락으로 옮긴다.
/// 배율은 화면에 다 들어오게 맞춘 크기에 곱한다. 옮긴 거리와 손가락 자리는 모두 화면 가운데에서 잰다(pt).
struct PhotoZoom: Equatable {
    var scale: CGFloat = 1
    /// 사진 가운데가 화면 가운데에서 떨어진 거리.
    var offset: CGSize = .zero

    /// 맞춘 크기의 4배까지 키운다. 1600px 썸네일은 2배쯤에서 흐려져 그 위는 원본을 받아 그린다.
    static let maxScale: CGFloat = 4
    /// 두 번 누르면 적어도 이만큼 키운다. 화면을 채우는 배율이 더 크면 그만큼 키운다(가로 사진은 세운 화면을 채운다).
    static let doubleTapScale: CGFloat = 2
    /// 끝을 넘어 벌리거나 오므리거나 옮길 때 손가락을 따라가는 비율. 놓으면 끝으로 돌아온다.
    static let overdragRatio: CGFloat = 0.3
    /// 놓을 때의 속도로 이 시간만큼 더 미끄러진 자리에 멈춘다(초).
    static let glide: CGFloat = 0.12

    /// 원래 크기보다 조금이라도 크면 커진 것으로 본다. 소수점 오차로 1을 살짝 넘는 것은 뺀다.
    var isZoomed: Bool { scale > 1.01 }

    /// 두 손가락을 대기 시작한 때(`start`)부터 `ratio`배로 벌렸고, 두 손가락 가운데가 `anchor`에서 `point`로 옮겨졌다.
    /// 손가락 사이에 있던 사진의 점이 손가락을 따라간다. 끝을 넘으면 덜 따라간다.
    static func pinched(
        from start: PhotoZoom, ratio: CGFloat, anchor: CGPoint, to point: CGPoint, content: CGSize, container: CGSize
    ) -> PhotoZoom {
        let scale = overdragged(start.scale * ratio, within: 1...maxScale)
        let grown = scale / start.scale
        let offset = CGSize(
            width: point.x - grown * (anchor.x - start.offset.width),
            height: point.y - grown * (anchor.y - start.offset.height)
        )
        return PhotoZoom(scale: scale, offset: overdragged(offset, within: limits(scale: scale, content: content, container: container)))
    }

    /// 커진 사진을 `start`에서 `translation`만큼 끌었다. 사진 끝을 넘어 끌면 덜 따라간다.
    static func panned(from start: PhotoZoom, by translation: CGSize, content: CGSize, container: CGSize) -> PhotoZoom {
        let offset = CGSize(width: start.offset.width + translation.width, height: start.offset.height + translation.height)
        return PhotoZoom(
            scale: start.scale, offset: overdragged(offset, within: limits(scale: start.scale, content: content, container: container))
        )
    }

    /// 손을 뗀 뒤 멈출 자리. 원래보다 작으면 원래 크기로, 4배를 넘으면 4배로 돌아오고, 사진 끝이 화면 안으로 들어오지 않게 옮긴다.
    /// `velocity`는 손을 뗄 때 끌던 속도(pt/초)다.
    func settled(content: CGSize, container: CGSize, velocity: CGSize = .zero) -> PhotoZoom {
        let scale = min(max(scale, 1), Self.maxScale)
        guard scale > 1 else { return PhotoZoom() }
        // 4배를 넘었다 돌아올 때는 화면 가운데를 두고 줄인다.
        let shrink = scale / self.scale
        let limits = Self.limits(scale: scale, content: content, container: container)
        let glided = CGSize(
            width: offset.width * shrink + velocity.width * Self.glide,
            height: offset.height * shrink + velocity.height * Self.glide
        )
        return PhotoZoom(scale: scale, offset: CGSize(
            width: min(max(glided.width, -limits.width), limits.width),
            height: min(max(glided.height, -limits.height), limits.height)
        ))
    }

    /// 두 번 눌렀다. 커져 있으면 원래대로 돌아가고, 아니면 누른 점이 손가락 아래에 남게 키운다.
    func doubleTapped(at point: CGPoint, content: CGSize, container: CGSize) -> PhotoZoom {
        guard !isZoomed else { return PhotoZoom() }
        guard content.width > 0, content.height > 0 else { return self }
        let fills = max(container.width / content.width, container.height / content.height)
        let scale = min(max(fills, Self.doubleTapScale), Self.maxScale)
        return PhotoZoom(scale: scale, offset: CGSize(width: point.x * (1 - scale), height: point.y * (1 - scale)))
            .settled(content: content, container: container)
    }

    /// 사진 끝이 화면 끝에 닿을 때까지 옮길 수 있는 거리. 사진이 화면보다 작은 방향은 0이라 가운데에 둔다.
    static func limits(scale: CGFloat, content: CGSize, container: CGSize) -> CGSize {
        CGSize(
            width: max(0, (content.width * scale - container.width) / 2),
            height: max(0, (content.height * scale - container.height) / 2)
        )
    }

    /// 확대한 크기에서 지금 그림의 픽셀이 화면 픽셀보다 모자라 흐려 보이는지. 원본이 지금 그림보다 크지 않으면 받아도 나아지지 않는다.
    /// 모두 긴 변으로 잰다. `fittedEdge`는 맞춘 크기(pt), `imageEdge`와 `originalEdge`는 픽셀이다.
    /// 사진 정보의 가로세로는 방향을 맞추기 전일 수 있어 긴 변끼리 견준다.
    /// 원래 크기에서는 받지 않는다. 세로로 긴 사진은 1배에서도 썸네일이 모자라지만, 오므렸다 놓기만 해도 큰 파일을 받게 된다.
    static func needsSharper(
        scale: CGFloat, fittedEdge: CGFloat, displayScale: CGFloat, imageEdge: CGFloat, originalEdge: CGFloat
    ) -> Bool {
        let margin: CGFloat = 1.1
        guard PhotoZoom(scale: scale).isZoomed else { return false }
        return scale * fittedEdge * displayScale > imageEdge * margin && originalEdge > imageEdge * margin
    }

    /// 그림을 자리에 다 들어오게 맞춘 크기.
    static func fitted(_ image: CGSize, in container: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0 else { return .zero }
        let fit = min(container.width / image.width, container.height / image.height)
        return CGSize(width: image.width * fit, height: image.height * fit)
    }

    // MARK: 손가락 동작

    /// 지금 사진을 키울 수 있는지. 사진만 보일 때, 장이 멈춰 있고 그림을 받은 뒤에만 키운다.
    /// 정보가 조금이라도 올라와 있으면 사진이 작아져 있어 키우지 않는다.
    static func canZoom(infoProgress: CGFloat, isTurning: Bool, isLoaded: Bool) -> Bool {
        infoProgress == 0 && !isTurning && isLoaded
    }

    /// 지금 받을 한 손가락 동작. 커져 있거나 벌리는 중에는 장을 넘기거나 정보를 올리지 않고 사진을 옮긴다.
    /// 원래 크기에서는 지금처럼 장을 넘기고 정보를 올린다.
    struct Gestures: Equatable {
        var turnsPage: Bool
        var liftsInfo: Bool
        var movesPhoto: Bool
    }

    static func gestures(isZoomed: Bool, isPinching: Bool) -> Gestures {
        let isHolding = isZoomed || isPinching
        return Gestures(turnsPage: !isHolding, liftsInfo: !isHolding, movesPhoto: isZoomed && !isPinching)
    }

    /// 둘째 손가락이 닿을 때 먼저 시작해 있던 한 손가락 동작.
    /// 장을 넘기는 스크롤과 iOS의 닫기는 여기 없다. 둘 다 한 번 시작하면 둘째 손가락이 벌리기에 닿지 않아(시뮬레이터에서 확인),
    /// 둘째 손가락을 잠깐 기다린 뒤 시작한다(`SecondFingerGate`).
    enum OneFingerMotion: Equatable {
        case liftingInfo
        /// iOS의 닫기가 받지 않은 빠른 쓸기나 비스듬한 끌기를 놓을 때 닫으려고 들고 있는 중.
        case closing
        /// 커진 사진을 옮기는 중.
        case movingPhoto
    }

    /// 둘째 손가락이 닿으면 벌리기가 이기는지와, 그때 되돌릴 한 손가락 동작.
    struct SecondFinger: Equatable {
        var zooms: Bool
        /// 거둘 동작. 올리던 정보는 제자리로, 끌어 닫던 화면은 닫지 않고, 옮기던 사진은 그 자리에 둔다.
        var undoes: OneFingerMotion?
    }

    /// 한 손가락이 먼저 닿아 `motion`을 시작한 뒤 둘째 손가락이 닿았다. 사진만 보이거나 손가락으로 정보를 올리던 중이면 벌리기가 이긴다.
    /// 동영상 막대를 잡고 있거나(`holdsPage`), 그림을 아직 받지 못했거나, 정보가 열려 있으면 하던 동작을 그대로 둔다.
    static func secondFinger(landedDuring motion: OneFingerMotion?, holdsPage: Bool, hasImage: Bool, infoProgress: CGFloat) -> SecondFinger {
        let zooms = !holdsPage && hasImage && (infoProgress == 0 || motion == .liftingInfo)
        return SecondFinger(zooms: zooms, undoes: zooms ? motion : nil)
    }

    // MARK: 닫기

    /// 사진 화면을 닫을 수도 있는 손가락의 시작.
    enum DismissMotion: Equatable {
        /// 한 손가락 끌기. 속도는 pt/초이고 아래와 오른쪽이 +다.
        case drag(velocity: CGVector)
        /// 두 손가락. `scale`은 대기 시작한 때부터의 배율, 속도는 초당 배율이고 오므리면 -다.
        case pinch(scale: CGFloat, velocity: CGFloat)
    }

    /// 이 손가락을 사진 화면의 동작으로 받지 않고 iOS 확대 전환의 닫기(목록의 칸으로 줄어들기)에 넘길지.
    /// 사진 앱처럼 사진만 보이고 원래 크기일 때 아래로 끌거나 오므리면 닫힌다. 닫을지는 놓을 때 iOS가 정한다.
    /// 커져 있거나 벌리는 중이면 넘기지 않는다. 커진 사진을 오므려 원래 크기로 돌아온 손가락은 시작할 때 커져 있어 사진 화면이 받고,
    /// 그 손가락으로는 닫히지 않는다. 정보가 조금이라도 올라와 있으면 아래로 끌기는 정보를 닫는다.
    static func yieldsToDismiss(
        _ motion: DismissMotion, canDismiss: Bool, infoProgress: CGFloat, isZoomed: Bool, isPinching: Bool
    ) -> Bool {
        guard canDismiss, infoProgress == 0, !isZoomed, !isPinching else { return false }
        switch motion {
        case .drag(let velocity): return velocity.dy > 0 && velocity.dy > abs(velocity.dx)
        // 시작하는 순간 빠르기가 아직 0이면 그때까지 오므렸는지로 본다.
        case .pinch(let scale, let velocity): return velocity < 0 || (velocity == 0 && scale < 1)
        }
    }

    /// 놓을 때 닫는 빠르기(pt/초)와 거리(pt). 사진 앱처럼 짧게 쓸어도 닫히고, 천천히 조금 내렸다 놓으면 남는다.
    static let closeVelocity: CGFloat = 700
    static let closeDistance: CGFloat = 120

    /// iOS의 닫기가 받지 않은 아래 끌기를 놓을 때 닫을지. 아래로 빠르게 쓸었거나 충분히 내렸고, 옆보다 아래로 더 움직였어야 한다.
    /// 거리와 속도는 아래와 오른쪽이 +다.
    static func closesOnRelease(translation: CGVector, velocity: CGVector) -> Bool {
        guard translation.dy > 0, translation.dy > abs(translation.dx) else { return false }
        return velocity.dy > closeVelocity || (translation.dy > closeDistance && velocity.dy >= 0)
    }

    private static func overdragged(_ value: CGFloat, within range: ClosedRange<CGFloat>) -> CGFloat {
        if value < range.lowerBound { return range.lowerBound - (range.lowerBound - value) * overdragRatio }
        if value > range.upperBound { return range.upperBound + (value - range.upperBound) * overdragRatio }
        return value
    }

    private static func overdragged(_ offset: CGSize, within limits: CGSize) -> CGSize {
        CGSize(
            width: overdragged(offset.width, within: -limits.width...limits.width),
            height: overdragged(offset.height, within: -limits.height...limits.height)
        )
    }
}

/// 손가락 동작마다 확대를 고친다. 벌리기와 끌기의 시작값을 들고 있다가, 손을 떼면 멈출 자리를 준다.
/// 정보가 열려 있거나 열리는 중(`canZoom`이 false)에 온 움직임은 무시한다. 손가락이 남아 있어도 정보가 열린 채 다시 커지거나 밀리지 않는다.
struct ZoomTracking: Equatable {
    private(set) var zoom = PhotoZoom()
    /// 벌리기나 끌기를 시작한 때의 확대와 두 손가락 가운데.
    private var start: PhotoZoom?
    private var anchor: CGPoint = .zero
    /// 정보가 열려 무시하기 시작한 손가락 동작. 그 동작이 끝날 때까지 무시한다. 정보를 닫은 뒤에도 같은 손가락이 이어지면
    /// 벌리기의 배율이 처음부터 쌓인 값이라, 새로 시작한 것으로 치면 한 번에 커진다.
    private var isIgnoring = false

    /// 손가락 동작 하나가 바꾼 것.
    struct Step: Equatable {
        /// 원래 크기에서 새로 키우기 시작했다. 앞서 원본을 받지 못했어도 이번에는 다시 받아 본다.
        var beginsZoom = false
        /// 손을 뗐다. 이 자리로 옮긴다.
        var settled: PhotoZoom?
    }

    /// 벌리기의 어느 때인지.
    enum PinchPhase: Equatable {
        /// 두 손가락이 움직였다.
        case moved
        /// 한 손가락을 뗐다가 다시 댔다. 가운데가 바뀌어 지금 자리에서 새로 잰다. 배율도 1부터 다시 센다.
        case regrabbed
        /// 손을 뗐거나 취소됐다. 이때의 자리는 먼저 뗀 손가락을 빼고 남은 손가락이라 쓰지 않는다.
        case ended
    }

    /// 두 손가락으로 벌린다. `ratio`는 벌리기(또는 다시 댄 때)부터의 배율, `point`는 화면 가운데에서 잰 두 손가락 가운데다.
    mutating func pinch(
        ratio: CGFloat, at point: CGPoint, phase: PinchPhase, canZoom: Bool, content: CGSize, container: CGSize
    ) -> Step {
        guard canZoom, !isIgnoring else { return ignore(ended: phase == .ended) }
        // 끝에서는 마지막 두 손가락 때의 배율과 자리로 멈출 자리만 정한다. 끝의 자리로 다시 재면 놓는 순간 사진이 옆으로 튄다.
        if phase == .ended {
            start = nil
            return Step(settled: zoom.settled(content: content, container: container))
        }
        var step = Step()
        if start == nil {
            step.beginsZoom = !zoom.isZoomed
        }
        if start == nil || phase == .regrabbed {
            start = zoom
            anchor = point
        }
        zoom = PhotoZoom.pinched(from: start ?? zoom, ratio: ratio, anchor: anchor, to: point, content: content, container: container)
        return step
    }

    /// 커진 사진을 한 손가락으로 끈다. 손을 떼면 `velocity`가 있다.
    mutating func pan(by translation: CGSize, velocity: CGSize?, canZoom: Bool, content: CGSize, container: CGSize) -> Step {
        guard canZoom, !isIgnoring else { return ignore(ended: velocity != nil) }
        let from = start ?? zoom
        start = from
        zoom = PhotoZoom.panned(from: from, by: translation, content: content, container: container)
        guard let velocity else { return Step() }
        start = nil
        return Step(settled: zoom.settled(content: content, container: container, velocity: velocity))
    }

    mutating func doubleTap(at point: CGPoint, content: CGSize, container: CGSize) -> Step {
        start = nil
        isIgnoring = false
        return Step(beginsZoom: !zoom.isZoomed, settled: zoom.doubleTapped(at: point, content: content, container: container))
    }

    /// 손을 뗀 자리로 옮긴다. 화면이 움직임을 입혀 부른다.
    mutating func settle(to zoom: PhotoZoom) { self.zoom = zoom }

    /// 다른 사진으로 넘기거나 정보를 열었다. 하던 손가락 동작도 잊는다.
    mutating func reset() {
        zoom = PhotoZoom()
        start = nil
    }

    private mutating func ignore(ended: Bool) -> Step {
        start = nil
        isIgnoring = !ended
        return Step()
    }
}
