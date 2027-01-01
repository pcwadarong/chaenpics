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
            sequence.moved(id, to: CGPoint(x: x, y: y), time: time, decide: { _, _ in asked += 1; return decision })
            self.asked += asked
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

    @Test("장 넘기기와 iOS의 닫기는 한 손가락이 잠깐 지나거나 멀리 움직이면 기다리지 않아야 한다")
    func gateStopsWaiting() {
        #expect(!SecondFingerGate.stopsWaiting(elapsed: 0.08, moved: 15))
        #expect(SecondFingerGate.stopsWaiting(elapsed: SecondFingerGate.wait, moved: 0))
        #expect(SecondFingerGate.stopsWaiting(elapsed: 0.03, moved: SecondFingerGate.slop))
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
