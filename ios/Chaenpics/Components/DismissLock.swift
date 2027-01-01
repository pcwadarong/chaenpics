import SwiftUI
import UIKit

/// iOS 확대 전환이 사진 화면에 단 닫는 손가락(아래로 끌어 닫기, 오므려 닫기)을 다루는 규칙.
/// SwiftUI에는 이 손가락을 조건부로 끄는 공개 API가 없고, UIKit의 `interactiveDismissShouldBegin`은 SwiftUI 내비게이션에서 닿지 않는다.
@MainActor
enum DismissGestures {
    /// `other`가 `recognizer`의 실패를 기다려야 하는지. 사진 화면의 손가락이 먼저 받게 할 때 쓴다.
    /// 내비게이션(전체 화면으로 띄운 화면이면 창) 안에서 `recognizer`가 달린 뷰를 감싼 뷰의 인식기만 기다리게 한다.
    /// 창(UIWindow)의 홈 화면 가기 같은 시스템 손가락,
    /// 같은 뷰나 안쪽 뷰의 인식기, 왼쪽 끝 돌아가기, 감싼 스크롤 뷰의 인식기는 기다리게 하지 않는다.
    /// 감싼 스크롤은 정보가 열린 동안 사진과 정보를 함께 움직인다. 사진 칸의 오므리기는 한 손가락이면 손을 뗄 때까지 끝나지 않아,
    /// 그것을 기다리면 사진 위에서 시작한 스크롤이 움직이지 않는다.
    static func makesWait(_ other: UIGestureRecognizer, for recognizer: UIGestureRecognizer) -> Bool {
        guard !(other is UIScreenEdgePanGestureRecognizer), !(other.view is UIScrollView), !(other.view is UIWindow),
              let view = recognizer.view, let otherView = other.view, otherView !== view, view.isDescendant(of: otherView),
              let root = root(of: view)
        else { return false }
        return otherView.isDescendant(of: root)
    }

    /// `view`를 감싼 뷰에 달린 닫는 손가락. 내비게이션(또는 창) 안에서 UIKit이 단 인식기 중 왼쪽 끝 돌아가기와 스크롤의 것을 뺀 것이다.
    /// SwiftUI가 단 인식기(버튼, 손짓)는 SwiftUI 묶음의 클래스라 이름을 보지 않고도 뺄 수 있다.
    static func dismissRecognizers(around view: UIView) -> [UIGestureRecognizer] {
        guard let root = root(of: view) else { return [] }
        let uiKit = Bundle(for: UIGestureRecognizer.self)
        var found: [UIGestureRecognizer] = []
        var current = view.superview
        while let ancestor = current, ancestor !== root {
            if !(ancestor is UIScrollView) {
                found += (ancestor.gestureRecognizers ?? []).filter {
                    !($0 is UIScreenEdgePanGestureRecognizer) && Bundle(for: type(of: $0)) == uiKit
                }
            }
            current = ancestor.superview
        }
        return found
    }

    /// 닫는 손가락을 끈 곳의 수. 사진 화면(`DismissLock`)과 벌리기(`Pager`)가 따로 끄고 켜, 모두 풀어야 다시 켠다.
    /// 한쪽이 켜면 다른 쪽이 끈 채 두려던 닫기가 손가락을 받아, 벌리던 중에 화면이 닫혔다(시뮬레이터에서 확인).
    private static let locks = NSMapTable<UIGestureRecognizer, NSNumber>.weakToStrongObjects()

    /// 끈다. 다른 까닭(iOS가 끈 것)으로 이미 꺼져 있으면 손대지 않고 false를 준다. 그때는 `unlock`도 부르지 않는다.
    static func lock(_ recognizer: UIGestureRecognizer) -> Bool {
        let count = locks.object(forKey: recognizer)?.intValue ?? 0
        guard count > 0 || recognizer.isEnabled else { return false }
        locks.setObject(NSNumber(value: count + 1), forKey: recognizer)
        recognizer.isEnabled = false
        return true
    }

    static func unlock(_ recognizer: UIGestureRecognizer) {
        let count = (locks.object(forKey: recognizer)?.intValue ?? 1) - 1
        if count > 0 { return locks.setObject(NSNumber(value: count), forKey: recognizer) }
        locks.removeObject(forKey: recognizer)
        recognizer.isEnabled = true
    }

    /// 닫는 손가락을 찾는 바깥 끝. 밀어 들어온 사진 화면은 내비게이션의 뷰, 전체 화면으로 띄운 얼굴 크게 보기는 창이다.
    /// 응답 사슬이 아니라 감싼 뷰를 따라 올라간다. 띄운 화면의 응답 사슬은 띄운 쪽 화면으로 넘어가 그쪽 내비게이션을 잡는다.
    private static func root(of view: UIView) -> UIView? {
        sequence(first: view, next: { $0.superview }).first { $0.next is UINavigationController || $0 is UIWindow }
    }
}

/// `isLocked`인 동안 사진 화면의 닫는 손가락을 끈다. 정보가 열렸거나 장이 넘어가는 동안처럼 사진 화면이 손가락을 써야 할 때다.
///
/// 사진 화면의 인식기가 먼저 받게 하는 것(`DismissGestures.makesWait`)만으로는 모자라다. 정보 칸 같은 스크롤은 iOS의 닫기가 실패하길
/// 기다리는데, 닫기는 그 손가락을 뗄 때까지 기다림 상태로 남아 스크롤이 움직이지 않는다(시뮬레이터에서 확인). 그래서 미리 끈다.
struct DismissLock: UIViewRepresentable {
    let isLocked: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) { view.isLocked = isLocked }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.unlock() }

    final class Anchor: UIView {
        var isLocked = false {
            didSet { apply() }
        }
        /// 이 화면이 끈 인식기. 켤 때 이것만 켠다.
        private let disabled = NSHashTable<UIGestureRecognizer>.weakObjects()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("스토리보드를 쓰지 않는다") }

        /// 내비게이션에 들어간 뒤에야 감싼 뷰를 찾을 수 있다. 화면을 떠나면 켜 둔다.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { unlock() } else { apply() }
        }

        func unlock() {
            for recognizer in disabled.allObjects { DismissGestures.unlock(recognizer) }
            disabled.removeAllObjects()
        }

        private func apply() {
            guard isLocked, window != nil else { return unlock() }
            for recognizer in DismissGestures.dismissRecognizers(around: self) where !disabled.contains(recognizer) {
                if DismissGestures.lock(recognizer) { disabled.add(recognizer) }
            }
        }
    }
}
