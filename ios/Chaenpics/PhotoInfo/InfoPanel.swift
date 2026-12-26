import CoreGraphics

/// 사진 화면에서 정보를 얼마나 올렸는지. 들어오면 사진만 보이고, 위로 쓸거나 i를 누르면 정보가 올라온다.
/// 옆 사진으로 넘겨도 그대로라, 열린 채 넘기면 그 사진의 정보가 열린 채로 보인다.
struct InfoPanel: Equatable {
    private(set) var isOpen: Bool
    /// 손가락으로 끄는 동안의 자리. 0이면 사진만, 1이면 정보가 다 열린 자리다. 끌지 않으면 nil이다.
    private(set) var dragProgress: CGFloat?
    /// 끌기 시작할 때의 자리.
    private var dragStart: CGFloat = 0

    /// 이보다 빠르게 놓으면 놓은 자리와 상관없이 그 방향으로 간다(pt/초). 사진 앱처럼 짧게 튕겨도 열리고 닫힌다.
    static let flickSpeed: CGFloat = 300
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
        isOpen = Self.opens(at: dragProgress, velocity: velocity)
        self.dragProgress = nil
    }

    static func opens(at progress: CGFloat, velocity: CGFloat) -> Bool {
        if abs(velocity) >= flickSpeed { return velocity > 0 }
        return progress >= 0.5
    }

    mutating func toggle() { set(open: !isOpen) }

    mutating func close() { set(open: false) }

    private mutating func set(open: Bool) {
        isOpen = open
        dragProgress = nil
    }
}
