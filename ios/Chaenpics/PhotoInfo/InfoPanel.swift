import Foundation

/// 사진 화면에서 정보를 얼마나 올렸는지. 들어오면 사진만 보이고, 위로 쓸거나 i를 누르면 정보가 올라온다.
/// 옆 사진으로 넘겨도 그대로라, 열린 채 넘기면 그 사진의 정보가 열린 채로 보인다.
///
/// 정보가 열리면 사진과 정보가 한 스크롤에 들어가 함께 올라간다. 스크롤 위치는 스크롤이 들고, 여기에는 기본 높이(맨 위)보다
/// 더 끌어 내린 만큼(`drag`)과 스크롤한 자리에서 닫을 때 자리를 잇는 거리(`shift`)만 둔다.
struct InfoPanel: Equatable {
    private(set) var isOpen: Bool
    /// 손가락으로 끄는 동안의 자리. 0이면 사진만, 1이면 정보가 다 열린 자리다. 끌지 않으면 nil이다.
    private(set) var dragProgress: CGFloat?
    /// 스크롤한 채 닫을 때 스크롤을 맨 위로 되돌린 거리(pt). 그만큼 위로 옮겨 그려 보이는 자리를 그대로 둔 채 닫기 시작한다.
    private var keptShift: CGFloat = 0
    /// 끌기 시작할 때의 자리.
    private var dragStart: CGFloat = 0
    /// 손을 뗀 뒤나 i를 누른 뒤 열리고 닫히는 움직임. 끝나면 nil이다.
    private var motion: Motion?
    /// `motion`이 지금 그리는 자리. 다시 잡으면 이 자리에서 이어서 끈다.
    private var movingProgress: CGFloat?

    private struct Motion: Equatable {
        let spring: InfoSpring
        let start: TimeInterval
    }

    /// 이보다 빠르게 놓으면 놓은 자리와 상관없이 그 방향으로 간다(pt/초). 사진 앱처럼 짧게 튕겨도 열리고 닫힌다.
    static let flickSpeed: CGFloat = 300
    /// 정보가 열린 채 이보다 빠르게 아래로 튕기면 얼마나 올려 봤든 정보를 닫는다(pt/초). 이보다 느리면 보통 스크롤처럼 되돌아간다.
    /// 천천히 끌다 놓는 손은 대개 이보다 느리고, 튕기는 손은 이보다 빠르다(소유자 결정, 2026-12-27).
    static let closingFlickSpeed: CGFloat = 1_000
    /// 위아래 끝을 넘어 끌 때 따라가는 비율. 끝에 닿았다는 것만 느껴지게 조금만 움직인다.
    static let overdragRatio: CGFloat = 0.15

    init(isOpen: Bool = false) {
        self.isOpen = isOpen
    }

    /// 지금 보여 줄 자리. 0이면 사진만, 1이면 정보가 다 열렸다.
    var progress: CGFloat { dragProgress ?? movingProgress ?? (isOpen ? 1 : 0) }

    /// 사진과 정보를 위로 옮겨 그리는 거리(pt). 닫히는 만큼 함께 줄어 사진만 남을 때 0이 된다.
    var shift: CGFloat { keptShift * min(max(progress, 0), 1) }

    /// 손을 뗀 뒤 저절로 움직이는 중인지. 그동안 화면이 `tick`을 부른다.
    var isMoving: Bool { motion != nil }

    /// 정보가 조금이라도 보이는지. 다 닫힌 뒤에는 정보를 만들지 않아 VoiceOver도 읽지 않는다.
    var showsInfo: Bool { progress > 0 }

    /// 위로 `lift`만큼 끌었다(아래로 끌면 음수). `distance`는 사진만인 자리에서 다 열린 자리까지의 거리다.
    /// 움직이는 중에 잡으면 그 자리에서 멈추고 손가락을 따른다.
    mutating func drag(lift: CGFloat, over distance: CGFloat) {
        if dragProgress == nil {
            dragStart = progress
            motion = nil
            movingProgress = nil
        }
        guard distance > 0 else { return }
        let raw = dragStart + lift / distance
        dragProgress = switch raw {
        case ..<0: raw * Self.overdragRatio
        case 1...: 1 + (raw - 1) * Self.overdragRatio
        default: raw
        }
    }

    /// 손을 뗐다. 빠르게 튕겼으면 그 방향으로, 아니면 반을 넘었는지로 열고 닫는다. `velocity`는 위로가 +다.
    mutating func endDrag(velocity: CGFloat) {
        guard let dragProgress else { return }
        set(open: Self.opens(at: dragProgress, velocity: velocity))
    }

    /// 손을 뗐다. 열지 닫을지는 `endDrag`와 같고, 놓은 빠르기(pt/초, 위로가 +)를 이어받아 `time`부터 움직인다.
    mutating func release(velocity: CGFloat, over distance: CGFloat, at time: TimeInterval) {
        guard let dragProgress else { return }
        move(open: Self.opens(at: dragProgress, velocity: velocity), velocity: velocity, over: distance, at: time)
    }

    /// 끌기를 거둔다. 손을 뗀 것과 달리 끌던 자리를 보지 않고, 잡기 전에 가던 쪽(`isOpen`)으로 `time`부터 돌아간다.
    /// 닫히는 중에 반 넘은 자리에서 잡았어도 닫힌다.
    mutating func cancelDrag(at time: TimeInterval) {
        guard dragProgress != nil else { return }
        move(open: isOpen, at: time)
    }

    /// `time`부터 `open` 쪽으로 움직인다. `velocity`는 pt/초(위로가 +)이고, `distance`는 사진만인 자리에서 다 열린 자리까지다.
    /// 움직이는 중에 다시 부르면 그때의 빠르기를 이어받는다(i를 잇달아 누를 때).
    mutating func move(open: Bool, velocity: CGFloat = 0, over distance: CGFloat = 1, at time: TimeInterval) {
        let start = progress
        let inherited = motion.map { $0.spring.state(at: time - $0.start).velocity } ?? 0
        let speed = velocity == 0 ? inherited : (distance > 0 ? velocity / distance : 0)
        isOpen = open
        dragProgress = nil
        let spring = InfoSpring(from: start, to: open ? 1 : 0, velocity: speed)
        guard !spring.isSettled(at: 0) else { return finishMotion() }
        motion = Motion(spring: spring, start: time)
        movingProgress = start
    }

    /// 화면이 그릴 때마다 부른다. 다 왔으면 움직임을 끝낸다.
    mutating func tick(at time: TimeInterval) {
        guard let motion else { return }
        let elapsed = time - motion.start
        guard !motion.spring.isSettled(at: elapsed) else { return finishMotion() }
        movingProgress = motion.spring.state(at: elapsed).value
    }

    private mutating func finishMotion() {
        motion = nil
        movingProgress = nil
        keptShift = 0
    }

    static func opens(at progress: CGFloat, velocity: CGFloat) -> Bool {
        if abs(velocity) >= flickSpeed { return velocity > 0 }
        return progress >= 0.5
    }

    /// 정보가 열린 채 사진과 정보를 끌던 손을 뗐을 때 할 일.
    enum Release: Equatable {
        /// 정보를 닫고 사진만 남긴다.
        case close
        /// 기본 높이보다 끌어 내렸던 정보를 기본 높이로 되돌린다.
        case open
        /// 보통 스크롤처럼 둔다. 손을 뗀 자리에서 미끄러지다 멈춘다.
        case scroll
    }

    /// `pulled`는 기본 높이보다 더 끌어 내린 거리(pt, 0 이상), `distance`는 사진만인 자리에서 기본 높이까지의 거리,
    /// `velocity`는 놓을 때의 빠르기(pt/초, 위로가 +)다.
    /// 빠르게 아래로 튕겼으면 얼마나 올려 봤든 닫는다. 아니면 기본 높이보다 내렸을 때만 사진만인 자리로 끌 때처럼 닫을지 정하고,
    /// 정보 안에서 천천히 내렸으면 스크롤로 둔다.
    static func release(pulled: CGFloat, over distance: CGFloat, velocity: CGFloat) -> Release {
        if -velocity >= closingFlickSpeed { return .close }
        guard pulled > 0, distance > 0 else { return .scroll }
        return opens(at: 1 - pulled / distance, velocity: velocity) ? .open : .close
    }

    /// 열린 채 끄는 손가락을 끝낸다. 닫히면 사진만, 아니면 기본 높이에 둔다.
    mutating func settle(_ release: Release) {
        set(open: release != .close)
    }

    /// 스크롤을 `scrolled`만큼 맨 위로 되돌렸다. 보이는 자리가 그대로이게 그만큼 위로 옮겨 그린다.
    mutating func keepPlace(scrolledBack scrolled: CGFloat) {
        keptShift = max(scrolled, 0)
    }

    mutating func toggle() { set(open: !isOpen) }

    mutating func close() { set(open: false) }

    /// 움직이지 않고 바로 열거나 닫는다(움직임 줄이기).
    mutating func jump(open: Bool) { set(open: open) }

    private mutating func set(open: Bool) {
        isOpen = open
        dragProgress = nil
        finishMotion()
    }
}

/// 정보를 여닫는 스프링. 튀지 않는(bounce 0) 스프링이라 목표를 지나치지 않고 멈춘다.
/// 놓은 빠르기에서 시작해 손가락과 움직임이 끊기지 않는다(WWDC23 "Animate with springs", WWDC18 "Designing Fluid Interfaces").
/// SwiftUI의 `withAnimation`은 그리는 중의 자리를 알려 주지 않아, 움직이는 중에 다시 잡으면 끝 자리로 튄다. 그래서 자리를 직접 센다.
struct InfoSpring: Equatable {
    let from: CGFloat
    let to: CGFloat
    /// 시작 빠르기(1초에 움직이는 자리, 위로가 +).
    let velocity: CGFloat

    /// 정보를 여닫던 `.spring(duration: 0.35, bounce: 0)`과 같은 빠르기다.
    static let duration: CGFloat = 0.35
    private static let stiffness = 2 * CGFloat.pi / duration

    init(from: CGFloat, to: CGFloat, velocity: CGFloat) {
        self.from = from
        self.to = to
        // 목표 쪽으로 너무 빠르면 지나쳤다가 돌아온다. 지나치지 않는 가장 빠른 값까지만 이어받는다.
        let limit = Self.stiffness * abs(from - to)
        self.velocity = (to - from) * velocity > 0 ? min(max(velocity, -limit), limit) : velocity
    }

    /// 시작하고 `time`초 뒤의 자리와 빠르기.
    func state(at time: TimeInterval) -> (value: CGFloat, velocity: CGFloat) {
        let omega = Self.stiffness
        let t = CGFloat(max(time, 0))
        let start = from - to
        let pull = velocity + omega * start
        let decay = exp(-omega * t)
        return (to + (start + pull * t) * decay, (velocity - omega * pull * t) * decay)
    }

    /// 눈에 보이지 않을 만큼 가까워졌다.
    func isSettled(at time: TimeInterval) -> Bool {
        let state = state(at: time)
        return abs(state.value - to) < 0.001 && abs(state.velocity) < 0.01
    }
}
