import UIKit
import UIKit.UIGestureRecognizerSubclass

/// 사진 그리드의 두 손가락 벌리기. 두 번째 손가락이 닿은 뒤 처음 움직이는 차례(한 프레임 남짓)에 시작하고,
/// 손가락 사이는 두 번째 손가락이 닿은 때를 1로 잰다.
/// `UIPinchGestureRecognizer`는 손가락 사이가 몇 pt 바뀐 뒤에야 시작해서, 그 전에 두 손가락이 함께 움직이면 스크롤이
/// 목록을 끌고 갔다. 사진 앱처럼 두 손가락이면 바로 확대가 이기게 직접 센다.
final class GridPinchRecognizer: UIGestureRecognizer {
    private var fingers = PinchFingers<ObjectIdentifier>()
    private var touches: [ObjectIdentifier: UITouch] = [:]

    /// 두 번째 손가락이 닿은 때를 1로 잰 손가락 사이.
    var scale: CGFloat { fingers.scale }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            // 셋째 손가락부터는 받지 않는다. 두 손가락의 사이와 가운데만 본다.
            guard fingers.down(id, at: touch.location(in: nil)) else {
                ignore(touch, for: event)
                continue
            }
            self.touches[id] = touch
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        for touch in touches { fingers.move(ObjectIdentifier(touch), to: touch.location(in: nil)) }
        switch state {
        case .possible: if fingers.start() { state = .began }
        case .began, .changed: state = .changed
        default: break
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, as: .ended) }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches, as: .cancelled) }

    /// 손가락 하나만 떼도 끝난다. 남은 손가락은 스크롤도 확대도 하지 않는다.
    private func lift(_ touches: Set<UITouch>, as ending: State) {
        for touch in touches {
            fingers.up(ObjectIdentifier(touch))
            self.touches[ObjectIdentifier(touch)] = nil
        }
        if [.began, .changed].contains(state) {
            state = ending
        } else if state == .possible, self.touches.isEmpty {
            state = .failed
        }
    }

    override func reset() {
        super.reset()
        fingers = PinchFingers()
        touches = [:]
    }

    /// 두 손가락의 가운데. 손가락이 하나면 그 손가락이다.
    override func location(in view: UIView?) -> CGPoint {
        let points = fingers.points.compactMap { touches[$0.id]?.location(in: view) }
        guard !points.isEmpty else { return super.location(in: view) }
        let count = CGFloat(points.count)
        return CGPoint(x: points.map(\.x).reduce(0, +) / count, y: points.map(\.y).reduce(0, +) / count)
    }

    override var numberOfTouches: Int { touches.count }

    /// 다른 인식기가 먼저 시작해도 실패하지 않는다. 칸의 SwiftUI 버튼은 손가락이 닿자마자 인식기를 시작해서,
    /// 막히면 첫 손가락을 놓쳐 둘째 손가락이 닿아도 한 손가락으로 센다. 꾹 누르기와 끌어 고르기와는 `mayBegin`이 가른다.
    override func canBePrevented(by preventing: UIGestureRecognizer) -> Bool { false }
}

/// 벌리기에 쓰는 두 손가락. 손가락이 닿고 움직이고 떨어지는 것만 받아, 인식기 없이 시험할 수 있다.
struct PinchFingers<ID: Hashable> {
    private(set) var points: [(id: ID, point: CGPoint)] = []
    /// 두 번째 손가락이 닿은 때의 손가락 사이. 시작하기 전에 손가락 하나를 떼면 지운다.
    private(set) var startDistance: CGFloat?
    /// 벌리는 중인지. 하나를 떼면 끝나고, 다른 손가락을 다시 대도 돌아오지 않는다(인식기는 모든 손가락을 뗀 뒤에 다시 쓴다).
    private(set) var isPinching = false
    private var hasStarted = false
    /// 두 번째 손가락이 닿은 때를 1로 잰 손가락 사이. 손가락을 떼면 뗀 때의 값이 남는다. 겹쳐 닿았으면 1이다.
    private(set) var scale: CGFloat = 1

    /// 받았으면 true다. 이미 두 손가락이면 받지 않는다.
    @discardableResult
    mutating func down(_ id: ID, at point: CGPoint) -> Bool {
        guard points.count < 2 else { return false }
        points.append((id, point))
        if points.count == 2, !hasStarted { startDistance = distance }
        return true
    }

    /// 두 손가락이 닿아 있으면 벌리기를 시작한다. 닿고 움직이기 전에 떨어진 손가락은 벌리기로 치지 않는다.
    /// 둘째 손가락으로 톡 친 것이고, XCTest가 합성한 손가락도 닿자마자 떨어지는 터치가 먼저 온다.
    mutating func start() -> Bool {
        guard points.count == 2, let startDistance, !hasStarted else { return false }
        hasStarted = true
        isPinching = true
        // 시작하게 한 움직임도 배율에 넣는다.
        if startDistance > 0 { scale = distance / startDistance }
        return true
    }

    mutating func move(_ id: ID, to point: CGPoint) {
        guard let index = points.firstIndex(where: { $0.id == id }) else { return }
        points[index].point = point
        if isPinching, points.count == 2, let startDistance, startDistance > 0 { scale = distance / startDistance }
    }

    mutating func up(_ id: ID) {
        points.removeAll { $0.id == id }
        guard points.count < 2 else { return }
        isPinching = false
        if !hasStarted {
            startDistance = nil
            scale = 1
        }
    }

    private var distance: CGFloat {
        guard points.count == 2 else { return 0 }
        return hypot(points[0].point.x - points[1].point.x, points[0].point.y - points[1].point.y)
    }
}
