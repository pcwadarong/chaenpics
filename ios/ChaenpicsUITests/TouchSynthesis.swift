import XCTest

/// 손가락마다 닿고 움직이고 떼는 때를 따로 정해 한 번에 보낸다. XCUITest의 `pinch`는 두 손가락이 함께 닿아서,
/// 한 손가락으로 스크롤하던 중에 둘째 손가락이 닿는 경우를 만들지 못한다.
/// XCTest가 공개하지 않은 `XCPointerEventPath`와 `XCSynthesizedEventRecord`를 쓴다. 화면 시험에서만 쓴다.
enum TouchSynthesis {
    /// 한 손가락. 첫 자리에서 닿고 차례로 움직인 뒤 마지막 때에 뗀다. 자리는 화면 왼쪽 위가 원점인 pt, 때는 시작부터의 초다.
    struct Finger {
        var moves: [(point: CGPoint, time: Double)]
        var liftAt: Double
    }

    /// 보낼 수 없으면(XCTest가 바뀌어 이름이 없으면) false다.
    @MainActor
    static func perform(_ fingers: [Finger]) -> Bool {
        guard let pathClass = NSClassFromString("XCPointerEventPath") as? NSObject.Type,
              let recordClass = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type
        else { return false }
        guard let record = make(recordClass, "initWithName:interfaceOrientation:", as: InitRecord.self, {
            $0($1, $2, "fingers" as NSString, 1)
        }) else { return false }
        for finger in fingers {
            guard let first = finger.moves.first,
                  let path = make(pathClass, "initForTouchAtPoint:offset:", as: InitPath.self, { $0($1, $2, first.point, first.time) })
            else { return false }
            for move in finger.moves.dropFirst() {
                call(path, "moveToPoint:atOffset:", as: Move.self) { $0(path, $1, move.point, move.time) }
            }
            call(path, "liftUpAtOffset:", as: Lift.self) { $0(path, $1, finger.liftAt) }
            call(record, "addPointerEventPath:", as: Add.self) { $0(record, $1, path) }
        }
        if record.responds(to: NSSelectorFromString("synthesizeWithError:")) {
            var result = false
            call(record, "synthesizeWithError:", as: Synthesize.self) { result = $0(record, $1, nil) }
            return result
        }
        guard let synthesizer = XCUIDevice.shared.perform(NSSelectorFromString("eventSynthesizer"))?.takeUnretainedValue() else {
            return false
        }
        let done = XCTestExpectation(description: "touches")
        var result = false
        let completion: @convention(block) (Bool, NSError?) -> Void = { ok, _ in
            result = ok
            done.fulfill()
        }
        call(synthesizer, "synthesizeEvent:completion:", as: SynthesizeAsync.self) { $0(synthesizer, $1, record, unsafeBitCast(completion, to: AnyObject.self)) }
        _ = XCTWaiter.wait(for: [done], timeout: 20)
        return result
    }

    /// 손가락을 뒤에서 보낸다. 끄는 도중의 화면을 읽으려고 쓴다. 다 보내면 `done`이 채워진다.
    /// XCTest가 기록을 바로 보내는 길(`synthesizeWithError:`)이 있을 때만 된다.
    static func performInBackground(_ fingers: [Finger], done: XCTestExpectation) {
        Thread.detachNewThread {
            if let record = record(fingers), record.responds(to: NSSelectorFromString("synthesizeWithError:")) {
                call(record, "synthesizeWithError:", as: Synthesize.self) { _ = $0(record, $1, nil) }
            }
            done.fulfill()
        }
    }

    private static func record(_ fingers: [Finger]) -> AnyObject? {
        guard let pathClass = NSClassFromString("XCPointerEventPath") as? NSObject.Type,
              let recordClass = NSClassFromString("XCSynthesizedEventRecord") as? NSObject.Type,
              let record = make(recordClass, "initWithName:interfaceOrientation:", as: InitRecord.self, {
                  $0($1, $2, "fingers" as NSString, 1)
              })
        else { return nil }
        for finger in fingers {
            guard let first = finger.moves.first,
                  let path = make(pathClass, "initForTouchAtPoint:offset:", as: InitPath.self, { $0($1, $2, first.point, first.time) })
            else { return nil }
            for move in finger.moves.dropFirst() {
                call(path, "moveToPoint:atOffset:", as: Move.self) { $0(path, $1, move.point, move.time) }
            }
            call(path, "liftUpAtOffset:", as: Lift.self) { $0(path, $1, finger.liftAt) }
            call(record, "addPointerEventPath:", as: Add.self) { $0(record, $1, path) }
        }
        return record
    }

    private typealias InitRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> Unmanaged<AnyObject>?
    private typealias InitPath = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Unmanaged<AnyObject>?
    private typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
    private typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Synthesize = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Bool
    private typealias SynthesizeAsync = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void

    private static func make<F>(_ type: NSObject.Type, _ name: String, as _: F.Type, _ body: (F, AnyObject, Selector) -> Unmanaged<AnyObject>?) -> AnyObject? {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(type, selector),
              let allocated = type.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue()
        else { return nil }
        let function = unsafeBitCast(method_getImplementation(method), to: F.self)
        return body(function, allocated, selector)?.takeUnretainedValue()
    }

    private static func call<F>(_ object: AnyObject, _ name: String, as _: F.Type, _ body: (F, Selector) -> Void) {
        let selector = NSSelectorFromString(name)
        guard let method = class_getInstanceMethod(object_getClass(object), selector) else {
            XCTFail("\(name)이 없다")
            return
        }
        body(unsafeBitCast(method_getImplementation(method), to: F.self), selector)
    }
}
