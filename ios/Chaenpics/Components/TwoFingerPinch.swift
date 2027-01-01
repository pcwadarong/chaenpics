import UIKit
import UIKit.UIGestureRecognizerSubclass

/// 화면에 닿은 손가락 가운데 벌리기에 쓰는 두 손가락. 먼저 닿은 두 손가락을 쓰고, 둘 중 하나가 떨어지면 남은 손가락 중
/// 먼저 닿은 것이 대신 들어온다. 두 손가락이 바뀌면 그 자리에서 배율을 1부터 다시 잰다. 자리는 창의 pt다.
struct PinchTouches {
    private var touches: [(id: Int, point: CGPoint)] = []
    /// 배율을 재기 시작한 두 손가락과 그때의 거리.
    private var baseIds: [Int] = []
    private(set) var baseDistance: CGFloat = 0

    var count: Int { touches.count }
    /// 배율을 재는 두 손가락.
    var pairIds: [Int] { Array(touches.prefix(2).map(\.id)) }

    /// 두 손가락이 없으면 nil이다.
    var center: CGPoint? {
        guard let (a, b) = pair else { return nil }
        return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    /// 두 손가락을 잡은 때(또는 `rebase`한 때)부터 벌어진 배율. 두 손가락이 없으면 1이다.
    var ratio: CGFloat {
        guard let distance, baseDistance > 0 else { return 1 }
        return distance / baseDistance
    }

    /// 잡은 때부터 손가락 사이가 벌어지거나 좁아진 거리(pt).
    var spread: CGFloat {
        guard let distance else { return 0 }
        return abs(distance - baseDistance)
    }

    /// 손가락이 닿았다. 둘째 손가락이면 true다.
    mutating func began(_ id: Int, at point: CGPoint) -> Bool {
        touches.append((id, point))
        rebaseIfPairChanged()
        return touches.count == 2
    }

    mutating func moved(_ id: Int, to point: CGPoint) {
        guard let index = touches.firstIndex(where: { $0.id == id }) else { return }
        touches[index].point = point
    }

    /// 손가락을 뗐다. 두 손가락이 바뀌었으면 true다.
    mutating func ended(_ id: Int) -> Bool {
        touches.removeAll { $0.id == id }
        return rebaseIfPairChanged()
    }

    /// 지금 자리에서 배율을 1부터 다시 잰다.
    mutating func rebase() {
        baseIds = Array(touches.prefix(2).map(\.id))
        baseDistance = distance ?? 0
    }

    private var pair: (CGPoint, CGPoint)? {
        guard touches.count >= 2 else { return nil }
        return (touches[0].point, touches[1].point)
    }

    private var distance: CGFloat? {
        guard let (a, b) = pair else { return nil }
        return hypot(a.x - b.x, a.y - b.y)
    }

    @discardableResult
    private mutating func rebaseIfPairChanged() -> Bool {
        let ids = Array(touches.prefix(2).map(\.id))
        guard ids.count == 2, ids != baseIds else { return false }
        rebase()
        return true
    }
}

/// 두 손가락 벌리기 한 번의 흐름. 손가락이 닿고 움직이고 떨어질 때마다 어디까지 왔는지(`phase`)와 배율을 고친다.
/// 인식기(`TwoFingerPinch`)가 이것을 그대로 따르고, 단위 테스트가 손가락 순서를 직접 넣어 본다.
struct PinchSequence {
    enum Phase: Equatable { case possible, began, changed, ended, failed }
    enum Decision { case begin, wait, fail }
    /// 시작할지 묻는다. 지금까지의 배율과 초당 배율을 준다.
    typealias Decide = (_ scale: CGFloat, _ velocity: CGFloat) -> Decision

    /// 두 손가락이 닿은 뒤 손가락 사이가 이만큼(pt), 그리고 처음 사이의 `beginRatio`만큼 벌어지거나 좁아져야 시작한다.
    /// 손가락을 대기만 한 것은 벌리기로 보지 않고, 멀리 떨어진 두 손가락이 처음에 조금 흔들린 것으로 오므리기와 벌리기를 가르지 않는다.
    static let beginSpread: CGFloat = 6
    static let beginRatio: CGFloat = 0.04

    private(set) var phase = Phase.possible
    /// 시작한 때(또는 두 손가락이 바뀐 때)부터의 배율.
    private(set) var scale: CGFloat = 1
    /// 초당 배율. 오므리면 -다.
    private(set) var velocity: CGFloat = 0
    private var regrabbed = false
    private var touches = PinchTouches()
    private var last: (ratio: CGFloat, time: TimeInterval)?

    var pairCount: Int { min(touches.count, 2) }
    var center: CGPoint? { touches.center }

    /// 손가락이 닿았다. 시작하기 전에 둘째 손가락이 닿았으면 true다. 먼저 시작한 한 손가락 동작을 거둘 때다.
    mutating func began(_ id: Int, at point: CGPoint, time: TimeInterval, decide: Decide) -> Bool {
        let pair = touches.pairIds
        let isSecond = touches.began(id, at: point) && phase == .possible
        update(pairChanged: touches.pairIds != pair, time: time, decide: decide)
        return isSecond
    }

    /// 한 이벤트에서 움직인 손가락을 모두 옮긴 뒤 한 번만 재고 묻는다. 하나씩 재면 두 손가락이 같은 쪽으로 흐르며 벌어질 때
    /// 먼저 옮긴 손가락만 반영된 거리로 벌리기와 오므리기를 거꾸로 가르고, 같은 시각에 두 번 재어 속도도 틀린다.
    /// 다른 이벤트에서 한 손가락만 움직였으면 실제로 그만큼 벌어지거나 좁아진 것이라 그대로 잰다.
    mutating func moved(_ points: [(id: Int, point: CGPoint)], time: TimeInterval, decide: Decide) {
        for (id, point) in points { touches.moved(id, to: point) }
        update(pairChanged: false, time: time, decide: decide)
    }

    /// 손가락을 뗐다. 모두 떼면 시작했으면 끝나고, 아니면 물러난다. 한 손가락이 남으면 벌리기는 그대로 이어진다.
    mutating func ended(_ id: Int, time: TimeInterval, decide: Decide) {
        let pairChanged = touches.ended(id)
        guard touches.count > 0 else {
            phase = phase == .began || phase == .changed ? .ended : .failed
            return
        }
        update(pairChanged: pairChanged, time: time, decide: decide)
    }

    /// 벌리는 동안 두 손가락이 바뀌어 배율을 1부터 다시 잰다. 읽으면 지운다.
    mutating func takeRegrab() -> Bool {
        defer { regrabbed = false }
        return regrabbed
    }

    private mutating func update(pairChanged: Bool, time: TimeInterval, decide: Decide) {
        switch phase {
        case .possible:
            // 기다리는 동안 두 손가락이 바뀌면 이전 두 손가락의 기록을 버린다. 남겨 두면 새로 벌린 첫 측정이 그 배율과 견줘져 속도가 -로 나온다.
            if pairChanged {
                last = nil
                velocity = 0
            }
            guard touches.count >= 2, touches.spread >= max(Self.beginSpread, touches.baseDistance * Self.beginRatio) else { return }
            measure(time)
            switch decide(scale, velocity) {
            case .begin:
                // 기다리는 동안 벌어진 만큼 한 번에 커지지 않게 지금 자리에서 잰다.
                touches.rebase()
                scale = 1
                last = (1, time)
                phase = .began
            case .fail: phase = .failed
            case .wait: break
            }
        case .began, .changed:
            if pairChanged, touches.count >= 2 {
                regrabbed = true
                last = nil
            }
            if touches.count >= 2 { measure(time) }
            phase = .changed
        case .ended, .failed: break
        }
    }

    private mutating func measure(_ time: TimeInterval) {
        let ratio = touches.ratio
        if let last, time > last.time { velocity = (ratio - last.ratio) / CGFloat(time - last.time) }
        last = (ratio, time)
        scale = ratio
    }
}

/// 두 손가락 벌리기. `UIPinchGestureRecognizer` 대신 쓴다. 그것은 한 손가락이 먼저 닿으면 그 뒤의 움직임과 둘째 손가락을 받지 않아,
/// 사람 손처럼 손가락이 차례로 닿으면 커지지 않았다(시뮬레이터에서 확인).
/// 이것은 사진 화면의 한 손가락 동작(정보 올리기, 끌어 닫기, 커진 사진 옮기기)과 함께 손가락을 받다가 둘째 손가락이 닿으면
/// 알리고(`secondFingerLanded`), 손가락 사이가 벌어지면 `decide`에 물어 시작한다. 시작할 수 없는 동안에는 기다리고, 닫기에 넘길 때는
/// 물러난다. 한 손가락이 닿아 있는 동안은 물러나지 않아, 늦게 닿은 둘째 손가락도 받는다.
final class TwoFingerPinch: UIGestureRecognizer {
    /// 둘째 손가락이 막 닿았다. 먼저 시작한 한 손가락 동작을 거둘 때 쓴다.
    var secondFingerLanded: () -> Void = {}
    /// 손가락 사이가 벌어졌을 때 시작할지. 이때는 `scale`과 `velocity`를 읽지 말고 받은 값을 쓴다(흐름을 고치는 중이다).
    var decide: PinchSequence.Decide = { _, _ in .begin }
    /// 손짓이 끝나 처음 상태로 돌아왔다. 시작하지 못하고 끝난 때도 부른다.
    var didReset: () -> Void = {}

    private var sequence = PinchSequence()
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextId = 0

    var scale: CGFloat { sequence.scale }
    var velocity: CGFloat { sequence.velocity }
    var pairCount: Int { sequence.pairCount }
    func takeRegrab() -> Bool { sequence.takeRegrab() }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            let id = nextId
            nextId += 1
            ids[ObjectIdentifier(touch)] = id
            if sequence.began(id, at: touch.location(in: nil), time: touch.timestamp, decide: decide) { secondFingerLanded() }
        }
        follow()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        let moved = touches.compactMap { touch in
            ids[ObjectIdentifier(touch)].map { (id: $0, point: touch.location(in: nil), time: touch.timestamp) }
        }
        guard let time = moved.map(\.time).max() else { return }
        sequence.moved(moved.map { ($0.id, $0.point) }, time: time, decide: decide)
        follow()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    override func location(in view: UIView?) -> CGPoint {
        guard let center = sequence.center else { return super.location(in: view) }
        return view?.convert(center, from: nil) ?? center
    }

    override func reset() {
        super.reset()
        sequence = PinchSequence()
        ids = [:]
        didReset()
    }

    private func lift(_ touches: Set<UITouch>) {
        for touch in touches {
            guard let id = ids.removeValue(forKey: ObjectIdentifier(touch)) else { continue }
            sequence.ended(id, time: touch.timestamp, decide: decide)
        }
        follow()
    }

    /// 흐름을 인식기의 상태로 옮긴다. UIKit이 이미 끝낸 인식기(다른 인식기에 밀려 실패)는 건드리지 않는다.
    private func follow() {
        switch sequence.phase {
        case .possible: break
        case .began, .changed:
            if state == .possible { state = .began } else if state == .began || state == .changed { state = .changed }
        case .ended:
            // 셋째 손가락을 떼며 시작한 같은 이벤트에 남은 손가락도 떼면 시작한 적 없이 끝난다. 그대로 두면 손가락 없이 대기에 남는다.
            if state == .began || state == .changed { state = .ended } else if state == .possible { state = .failed }
        case .failed: if state == .possible { state = .failed }
        }
    }
}

/// 한 손가락만 닿은 동안 둘째 손가락을 기다리는 흐름. 자리는 창의 pt, 시각은 초다.
struct SecondFingerWait {
    /// 한 손가락만 닿은 채 이만큼 지나거나(초) 움직이면(pt) 기다림을 끝낸다. 장 넘기기, iOS의 닫기, iOS 26의 가운데에서 쓸어 돌아가기는
    /// 이만큼 늦게 시작할 수 있다.
    /// 빠른 넘기기와 쓸어 닫기는 거리로 먼저 끝나 늦지 않고, 늦어지는 것은 천천히 끄는 손가락뿐이다.
    /// 0.12초에서는 0.13초에 닿은 둘째 손가락보다 iOS의 끌어 닫기가 먼저 시작해 화면이 닫혔다(시뮬레이터에서 잼).
    static let wait: TimeInterval = 0.3
    static let slop: CGFloat = 24

    enum Outcome: Equatable {
        case waiting
        /// 기다리는 동안 둘째 손가락이 닿았다. 두 손가락은 벌리기가 받는다.
        case secondFinger
        /// 한 손가락이 기다림 한도를 넘었다. 장 넘기기와 iOS의 닫기가 그제야 시작한다.
        case oneFinger
        /// 커진 사진에 두 손가락이 닿았다. 손을 모두 뗄 때까지 잡아 둔다.
        case holding
    }

    private var first: (time: TimeInterval, point: CGPoint)?
    private(set) var outcome = Outcome.waiting

    private static func stopsWaiting(elapsed: TimeInterval, moved: CGFloat) -> Bool {
        elapsed >= wait || moved >= slop
    }

    /// 손가락이 닿았다. `count`는 이번에 함께 닿은 손가락 수다. `keepsTwoFingers`는 두 손가락을 벌리기에만 줄지다.
    mutating func began(count: Int, at point: CGPoint, time: TimeInterval, keepsTwoFingers: Bool) -> Outcome {
        guard outcome == .waiting else { return outcome }
        if first == nil, count == 1 {
            first = (time, point)
        } else {
            outcome = keepsTwoFingers ? .holding : .secondFinger
        }
        return outcome
    }

    mutating func moved(to point: CGPoint, time: TimeInterval) -> Outcome {
        guard outcome == .waiting, let first else { return outcome }
        if Self.stopsWaiting(elapsed: time - first.time, moved: hypot(point.x - first.point.x, point.y - first.point.y)) {
            outcome = .oneFinger
        }
        return outcome
    }
}

/// 한 손가락이 먼저 닿은 뒤 둘째 손가락을 잠깐 기다리는 인식기. 스스로 시작하지 않고, 장을 넘기는 스크롤과 iOS의 닫기가
/// 이것이 물러나길 기다린다. 둘 다 한 번 시작하면 늦게 닿은 둘째 손가락이 벌리기에 닿지 않아(시뮬레이터에서 확인),
/// 시작한 뒤에 거둘 수 없다. 사진 화면의 한 손가락 동작(정보 올리기, 끌어 닫기, 커진 사진 옮기기)은 기다리지 않는다.
final class SecondFingerGate: UIGestureRecognizer {
    /// 두 손가락을 벌리기에만 줄지. 커진 사진을 오므리면 iOS의 닫기가 받지 않고 작아져야 한다.
    var keepsTwoFingers: () -> Bool = { false }

    private var wait = SecondFingerWait()

    /// 둘째 손가락이 닿으면 물러난다. 두 손가락은 벌리기가 받고, 원래 크기에서 오므리면 iOS의 닫기가 받아야 한다.
    /// 커져 있으면 손가락을 모두 뗄 때까지 물러나지 않는다.
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        let outcome = wait.began(count: touches.count, at: touch.location(in: nil), time: touch.timestamp, keepsTwoFingers: keepsTwoFingers())
        if outcome == .secondFinger { state = .failed }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = touches.first else { return }
        if wait.moved(to: touch.location(in: nil), time: touch.timestamp) == .oneFinger { state = .failed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard wait.outcome == .holding else { return state = .failed }
        if touches.count >= numberOfTouches { state = .ended }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

    override func reset() {
        super.reset()
        wait = SecondFingerWait()
    }
}
