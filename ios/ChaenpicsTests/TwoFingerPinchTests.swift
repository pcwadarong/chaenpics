import CoreGraphics
import Foundation
import Testing
@testable import Chaenpics

/// 사람 손처럼 손가락이 차례로 닿는 벌리기. XCTest의 화면 손가락 합성은 늦게 닿는 손가락을 닿자마자 한 번 떼어,
/// 이 순서는 손가락 흐름(`PinchSequence`)에 직접 넣어 본다.
struct TwoFingerPinchTests {
    /// 손가락 흐름에 닿기, 움직이기, 떼기를 차례로 넣는다. `decision`은 시작할지 물을 때의 답이다.
    struct Fingers {
        var sequence = PinchSequence()
        var decision = PinchSequence.Decision.begin
        var landed = 0
        var asked = 0

        mutating func down(_ id: Int, _ x: CGFloat, _ y: CGFloat, at time: TimeInterval) {
            var asked = 0
            let decision = decision
            if sequence.began(id, at: CGPoint(x: x, y: y), time: time, decide: { _, _ in asked += 1; return decision }) { landed += 1 }
            self.asked += asked
        }

        mutating func move(_ id: Int, _ x: CGFloat, _ y: CGFloat, at time: TimeInterval) {
            var asked = 0
            let decision = decision
            sequence.moved([(id, CGPoint(x: x, y: y))], time: time, decide: { _, _ in asked += 1; return decision })
            self.asked += asked
        }

        /// 한 이벤트에서 함께 움직인 손가락. 적은 순서대로 넣는다.
        mutating func move(_ points: [(id: Int, x: CGFloat, y: CGFloat)], at time: TimeInterval, decide: PinchSequence.Decide) {
            sequence.moved(points.map { ($0.id, CGPoint(x: $0.x, y: $0.y)) }, time: time, decide: decide)
        }

        mutating func up(_ id: Int, at time: TimeInterval) {
            let decision = decision
            sequence.ended(id, time: time, decide: { _, _ in decision })
        }
    }

    @Test("첫 손가락이 조금 움직인 뒤 둘째 손가락이 닿아 벌리면, 둘째가 닿은 것을 알리고 벌리기로 시작해야 한다")
    func lateSecondFingerBegins() {
        var fingers = Fingers()
        fingers.down(0, 170, 400, at: 0)
        fingers.move(0, 170, 415, at: 0.08)
        #expect(fingers.landed == 0)
        #expect(fingers.sequence.phase == .possible)

        fingers.down(1, 230, 415, at: 0.1)
        #expect(fingers.landed == 1)
        #expect(fingers.sequence.phase == .possible, "대기만 했는데 시작했다")

        fingers.move(1, 290, 415, at: 0.2)
        #expect(fingers.sequence.phase == .began)
        #expect(fingers.sequence.scale == 1, "기다리는 동안 벌어진 만큼 한 번에 커진다")
        fingers.move(0, 110, 415, at: 0.3)
        #expect(fingers.sequence.phase == .changed)
        // 두 손가락 사이 120pt에서 시작해 180pt가 됐다.
        #expect(abs(fingers.sequence.scale - 1.5) < 0.001)
        #expect(fingers.sequence.velocity > 0)
        #expect(fingers.sequence.center == CGPoint(x: 200, y: 415))
    }

    @Test("거둔 동작이 풀리는 동안은 기다렸다가, 시작할 수 있게 되면 그 자리부터 재야 한다")
    func waitsThenBegins() {
        var fingers = Fingers()
        fingers.decision = .wait
        fingers.down(0, 170, 400, at: 0)
        fingers.down(1, 230, 400, at: 0.05)
        fingers.move(1, 260, 400, at: 0.1)
        #expect(fingers.asked == 1)
        #expect(fingers.sequence.phase == .possible)
        fingers.decision = .begin
        fingers.move(1, 270, 400, at: 0.15)
        #expect(fingers.sequence.phase == .began)
        #expect(fingers.sequence.scale == 1)
    }

    @Test("닫기에 넘기면 물러나고, 두 손가락을 대기만 하고 떼도 물러나야 한다")
    func fails() {
        var yielding = Fingers()
        yielding.decision = .fail
        yielding.down(0, 170, 400, at: 0)
        yielding.down(1, 230, 400, at: 0)
        yielding.move(1, 200, 400, at: 0.1)
        #expect(yielding.sequence.phase == .failed)

        var resting = Fingers()
        resting.down(0, 170, 400, at: 0)
        resting.down(1, 230, 400, at: 0.05)
        resting.move(1, 233, 400, at: 0.1)
        #expect(resting.asked == 0)
        resting.up(0, at: 0.2)
        resting.up(1, at: 0.2)
        #expect(resting.sequence.phase == .failed)
    }

    /// 사진 화면처럼 오므리면 닫기에 넘기고 벌리면 시작한다.
    private static func yieldsWhenClosing(_ scale: CGFloat, _: CGFloat) -> PinchSequence.Decision { scale < 1 ? .fail : .begin }

    @Test("같은 이벤트의 두 손가락이 한쪽으로 흐르며 벌어지거나 좁아질 때, 어느 손가락을 먼저 넣어도 둘을 모두 옮긴 거리로 갈라야 한다", arguments: [
        // 사이 60pt에서 66pt로 벌어진다. 왼쪽만 먼저 옮기면 54pt로 좁아져 보인다.
        (left: 176.0, right: 242.0, phase: PinchSequence.Phase.began),
        // 사이 60pt에서 54pt로 좁아진다. 오른쪽만 먼저 옮기면 66pt로 벌어져 보인다.
        (left: 182.0, right: 236.0, phase: PinchSequence.Phase.failed),
    ])
    func sameEventFingers(left: CGFloat, right: CGFloat, phase: PinchSequence.Phase) {
        let moves: [(id: Int, x: CGFloat, y: CGFloat)] = [(0, left, 400), (1, right, 400)]
        for order in [moves, Array(moves.reversed())] {
            var fingers = Fingers()
            fingers.down(0, 170, 400, at: 0)
            fingers.down(1, 230, 400, at: 0)
            var asked = 0
            fingers.move(order, at: 0.1) { scale, velocity in
                asked += 1
                return Self.yieldsWhenClosing(scale, velocity)
            }
            #expect(asked == 1, "한 이벤트에 여러 번 물었다")
            #expect(fingers.sequence.phase == phase, "손가락 \(order[0].id)을 먼저 넣었을 때")
        }
    }

    @Test("다른 이벤트에서 한 손가락만 움직여 좁아졌으면, 실제로 좁아진 것이라 닫기에 넘겨야 한다")
    func oneFingerClosing() {
        var fingers = Fingers()
        fingers.down(0, 170, 400, at: 0)
        fingers.down(1, 230, 400, at: 0)
        fingers.move([(0, 176, 400)], at: 0.1, decide: Self.yieldsWhenClosing)
        #expect(fingers.sequence.phase == .failed)
    }

    @Test("기다리는 동안 두 손가락이 함께 벌어질 때, 다시 물을 때의 속도는 +여야 한다")
    func velocityWhileWaiting() {
        var fingers = Fingers()
        fingers.down(0, 170, 400, at: 0)
        fingers.down(1, 230, 400, at: 0)
        var asked: [(scale: CGFloat, velocity: CGFloat)] = []
        let wait: PinchSequence.Decide = { scale, velocity in
            asked.append((scale, velocity))
            return .wait
        }
        // 사이 60pt에서 80pt, 90pt로 벌어진다.
        fingers.move([(0, 160, 400), (1, 240, 400)], at: 0.1, decide: wait)
        fingers.move([(1, 245, 400), (0, 155, 400)], at: 0.2, decide: wait)
        #expect(asked.count == 2)
        #expect(asked[0].velocity == 0, "처음 물을 때는 잰 속도가 없다")
        #expect(abs(asked[1].scale - 1.5) < 0.001)
        // 0.1초에 배율이 80/60에서 90/60으로 늘었다.
        #expect(abs(asked[1].velocity - 10.0 / 6) < 0.001)
    }

    @Test("기다리는 동안 한 손가락을 바꿔 대고 벌리면, 이전 두 손가락의 기록과 견주지 않아 닫기에 넘기지 않고 시작해야 한다")
    func swappedFingerWhileWaiting() {
        var fingers = Fingers()
        fingers.decision = .wait
        fingers.down(0, 170, 400, at: 0)
        fingers.down(1, 234, 400, at: 0)
        // 사이 64pt에서 96pt로 벌렸지만 아직 시작할 수 없어 기다린다.
        fingers.move(1, 266, 400, at: 0.1)
        #expect(fingers.asked == 1)
        #expect(fingers.sequence.phase == .possible)

        fingers.up(1, at: 0.5)
        fingers.down(2, 234, 400, at: 0.6)
        var asked: [(scale: CGFloat, velocity: CGFloat)] = []
        // 새 두 손가락이 64pt에서 72pt로 벌어진다. 사진 화면처럼 속도가 -거나, 속도가 0이고 오므렸으면 닫기에 넘긴다.
        fingers.move([(2, 242, 400)], at: 0.85) { scale, velocity in
            asked.append((scale, velocity))
            return velocity < 0 || (velocity == 0 && scale < 1) ? .fail : .begin
        }
        #expect(asked.count == 1)
        #expect(abs((asked.first?.scale ?? 0) - 1.125) < 0.001)
        #expect(asked.first?.velocity == 0, "이전 두 손가락의 배율 1.5와 견줘 오므린 것으로 쟀다")
        #expect(fingers.sequence.phase == .began)
    }

    @Test("셋째 손가락은 무시하고, 벌리던 손가락 하나를 떼면 남은 두 손가락에서 배율을 다시 재야 한다. 한 손가락만 남아도 멈추지 않는다")
    func thirdFingerAndLifts() {
        var fingers = Fingers()
        fingers.down(0, 100, 400, at: 0)
        fingers.down(1, 200, 400, at: 0)
        fingers.move(1, 220, 400, at: 0.1)
        fingers.move(1, 300, 400, at: 0.2)
        #expect(fingers.sequence.phase == .changed)
        fingers.down(2, 100, 600, at: 0.25)
        #expect(fingers.landed == 1, "셋째 손가락을 둘째로 알렸다")
        let regrab1 = fingers.sequence.takeRegrab()
        #expect(!regrab1)

        fingers.up(1, at: 0.3)
        #expect(fingers.sequence.phase == .changed)
        let regrab2 = fingers.sequence.takeRegrab()
        #expect(regrab2)
        #expect(fingers.sequence.scale == 1)
        #expect(fingers.sequence.pairCount == 2)

        fingers.up(0, at: 0.35)
        #expect(fingers.sequence.pairCount == 1)
        #expect(fingers.sequence.phase == .changed, "한 손가락이 남았는데 끝났다")
        fingers.down(3, 300, 600, at: 0.4)
        #expect(fingers.landed == 1, "벌리는 중에 다시 댄 손가락을 둘째로 알렸다")
        let regrab3 = fingers.sequence.takeRegrab()
        #expect(regrab3)
        fingers.up(2, at: 0.5)
        fingers.up(3, at: 0.5)
        #expect(fingers.sequence.phase == .ended)
    }

    /// 첫 손가락을 `at`초에 닿게 하고, `path`대로 움직인다. 자리는 닿은 곳부터 잰 pt다.
    private func waited(_ path: [(x: CGFloat, y: CGFloat, time: TimeInterval)], zoomed: Bool = false) -> SecondFingerWait {
        var wait = SecondFingerWait()
        _ = wait.began(count: 1, at: CGPoint(x: 170, y: 400), time: 0, keepsTwoFingers: zoomed)
        for step in path { _ = wait.moved(to: CGPoint(x: 170 + step.x, y: 400 + step.y), time: step.time) }
        return wait
    }

    @Test(
        "첫 손가락이 조금 움직인 뒤 늦게 닿은 둘째 손가락은 장 넘기기와 iOS의 닫기보다 먼저 닿아 벌리기가 받아야 한다",
        arguments: [0.13, 0.2, 0.29]
    )
    func lateSecondFingerBeatsOneFinger(landing: TimeInterval) {
        // 손가락 합성처럼 0.08초 동안 15pt 내린 뒤, 둘째가 닿기 직전까지 60Hz로 조금씩 더 움직인다.
        var path: [(x: CGFloat, y: CGFloat, time: TimeInterval)] = (1...5).map { (0, 3 * CGFloat($0), 0.016 * Double($0)) }
        var time = 0.08 + 1.0 / 60
        while time < landing {
            path.append((0, 15 + CGFloat((time - 0.08) * 20), time))
            time += 1.0 / 60
        }
        var wait = waited(path)
        #expect(wait.outcome == .waiting, "둘째 손가락이 닿기 전에 기다림이 끝났다")
        // 둘째 손가락이 든 이벤트에서 첫 손가락도 함께 움직인다.
        _ = wait.moved(to: CGPoint(x: 170, y: 416), time: landing)
        #expect(wait.began(count: 1, at: CGPoint(x: 230, y: 416), time: landing, keepsTwoFingers: false) == .secondFinger)

        var fingers = Fingers()
        fingers.down(0, 170, 400, at: 0)
        fingers.move(0, 170, 415, at: 0.08)
        fingers.down(1, 230, 416, at: landing)
        fingers.move(1, 290, 416, at: landing + 0.05)
        #expect(fingers.sequence.phase == .began)
    }

    @Test("24pt를 먼저 움직인 한 손가락은 시간을 기다리지 않고 바로 장 넘기기와 iOS의 닫기에 넘겨야 한다")
    func farFingerStopsWaiting() {
        #expect(waited([(23, 0, 0.03)]).outcome == .waiting)
        #expect(waited([(24, 0, 0.03)]).outcome == .oneFinger)
        #expect(waited([(0, 24, 0.03)]).outcome == .oneFinger)
        // 초당 900pt로 빠르게 넘기면 둘째 프레임(0.033초, 30pt)에서 끝난다.
        #expect(waited([(-15, 0, 1.0 / 60)]).outcome == .waiting)
        #expect(waited([(-15, 0, 1.0 / 60), (-30, 0, 2.0 / 60)]).outcome == .oneFinger)
    }

    @Test("천천히 끄는 한 손가락도 기다림 한도가 지나면 장 넘기기와 iOS의 닫기에 넘겨야 한다")
    func slowFingerStopsAtLimit() {
        #expect(waited([(0, 10, SecondFingerWait.wait - 0.01)]).outcome == .waiting)
        #expect(waited([(0, 10, SecondFingerWait.wait)]).outcome == .oneFinger)
    }

    @Test("커진 사진에 둘째 손가락이 닿으면 물러나지 않고 잡아 두어야 한다")
    func zoomedHoldsTwoFingers() {
        var wait = waited([(0, 5, 0.05)], zoomed: true)
        #expect(wait.began(count: 1, at: CGPoint(x: 230, y: 400), time: 0.1, keepsTwoFingers: true) == .holding)
        #expect(wait.moved(to: CGPoint(x: 170, y: 600), time: 1) == .holding, "잡아 둔 두 손가락이 한도를 넘어 물러났다")
        var twoAtOnce = SecondFingerWait()
        #expect(twoAtOnce.began(count: 2, at: .zero, time: 0, keepsTwoFingers: false) == .secondFinger)
    }

    @Test("벌리기는 한 손가락이 오래 닿아 움직여도 물러나지 않고, 늦게 닿은 둘째 손가락으로 시작해야 한다")
    func pinchKeepsWaiting() {
        var fingers = Fingers()
        fingers.down(0, 170, 400, at: 0)
        fingers.move(0, 170, 600, at: 0.8)
        #expect(fingers.sequence.phase == .possible)
        fingers.down(1, 230, 600, at: 1.0)
        #expect(fingers.landed == 1)
        fingers.move(1, 300, 600, at: 1.1)
        #expect(fingers.sequence.phase == .began)
    }
}
