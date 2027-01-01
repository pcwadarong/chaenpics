import Testing
import UIKit
@testable import Chaenpics

/// 사진 화면(`DismissLock`)과 벌리기(`Pager`)가 같은 닫기 인식기를 따로 끄고 켠다.
@MainActor
struct DismissGesturesTests {
    /// `HostedScreen`이 `NSObject`에 접근성용 `isEnabled`를 더해 UIKit의 것과 모호해, UIKit의 속성 이름으로 읽는다.
    private func isOn(_ recognizer: UIGestureRecognizer) -> Bool { recognizer.value(forKey: "enabled") as? Bool ?? false }

    @Test("두 곳이 겹쳐 끄면, 둘 다 풀어야 다시 켜져야 한다")
    func overlappingLocks() {
        let recognizer = UIPanGestureRecognizer()
        #expect(DismissGestures.lock(recognizer))
        #expect(DismissGestures.lock(recognizer))
        #expect(!isOn(recognizer))
        DismissGestures.unlock(recognizer)
        #expect(!isOn(recognizer), "한쪽이 풀었는데 다른 쪽이 끈 닫기가 켜졌다")
        DismissGestures.unlock(recognizer)
        #expect(isOn(recognizer))
    }

    @Test("다른 까닭으로 이미 꺼진 인식기는, 끄지도 켜지도 않아야 한다")
    func alreadyDisabled() {
        let recognizer = UIPanGestureRecognizer()
        recognizer.setValue(false, forKey: "enabled")
        #expect(!DismissGestures.lock(recognizer))
        #expect(!isOn(recognizer))
    }

    @Test("끈 것보다 한 번 더 풀어도, 수가 어긋나 다음 잠금이 바로 풀리지 않아야 한다")
    func extraUnlock() {
        let recognizer = UIPanGestureRecognizer()
        #expect(DismissGestures.lock(recognizer))
        DismissGestures.unlock(recognizer)
        DismissGestures.unlock(recognizer)
        #expect(isOn(recognizer))

        #expect(DismissGestures.lock(recognizer))
        #expect(DismissGestures.lock(recognizer))
        DismissGestures.unlock(recognizer)
        #expect(!isOn(recognizer))
        DismissGestures.unlock(recognizer)
        #expect(isOn(recognizer))
    }
}
