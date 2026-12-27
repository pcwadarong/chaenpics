import CoreGraphics

/// 사진 화면에서 정보를 얼마나 올렸는지. 들어오면 사진만 보이고, 위로 쓸거나 i를 누르면 정보가 올라온다.
/// 옆 사진으로 넘겨도 그대로라, 열린 채 넘기면 그 사진의 정보가 열린 채로 보인다.
///
/// 정보가 열리면 사진과 정보가 한 스크롤에 들어가 함께 올라간다. 스크롤 위치는 스크롤이 들고, 여기에는 기본 높이(맨 위)보다
/// 더 끌어 내린 만큼(`drag`)과 스크롤한 자리에서 닫을 때 자리를 잇는 거리(`shift`)만 둔다.
struct InfoPanel: Equatable {
    private(set) var isOpen: Bool
    /// 손가락으로 끄는 동안의 자리. 0이면 사진만, 1이면 정보가 다 열린 자리다. 끌지 않으면 nil이다.
    private(set) var dragProgress: CGFloat?
    /// 사진과 정보를 위로 옮겨 그리는 거리(pt). 스크롤한 채 닫을 때 스크롤을 맨 위로 되돌리고 그만큼 옮겨, 보이는 자리를 그대로 둔 채
    /// 닫는 움직임을 시작한다. 그 밖에는 0이다.
    private(set) var shift: CGFloat = 0
    /// 끌기 시작할 때의 자리.
    private var dragStart: CGFloat = 0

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
    var progress: CGFloat { dragProgress ?? (isOpen ? 1 : 0) }

    /// 정보가 조금이라도 보이는지. 다 닫힌 뒤에는 정보를 만들지 않아 VoiceOver도 읽지 않는다.
    var showsInfo: Bool { progress > 0 }

    /// 위로 `lift`만큼 끌었다(아래로 끌면 음수). `distance`는 사진만인 자리에서 다 열린 자리까지의 거리다.
    mutating func drag(lift: CGFloat, over distance: CGFloat) {
        if dragProgress == nil { dragStart = progress }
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
        shift = max(scrolled, 0)
    }

    mutating func toggle() { set(open: !isOpen) }

    mutating func close() { set(open: false) }

    private mutating func set(open: Bool) {
        isOpen = open
        dragProgress = nil
        shift = 0
    }
}
