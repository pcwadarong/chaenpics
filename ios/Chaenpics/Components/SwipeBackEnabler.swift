import SwiftUI

/// 내비게이션 막대를 숨기면 왼쪽 끝에서 쓸어 돌아가는 동작도 꺼져서 다시 켠다.
/// 들어간 화면에 두면 돌아올 때 함께 사라지므로 `NavigationStack`의 맨 처음 화면에 둔다.
struct SwipeBackEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.interactivePopGestureRecognizer?.delegate = self
        }

        /// 맨 처음 화면에서 허용하면 돌아갈 곳이 없어 화면이 멈춘다. 들어간 화면이 잠시 막았으면 허용하지 않는다.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController, navigationController.viewControllers.count > 1 else { return false }
            return !SwipeBackBlocker.isBlocking(navigationController)
        }
    }
}

/// 들어간 화면이 하는 일이 끝날 때까지 쓸어 돌아가기를 막는다. 뒤로 버튼을 숨겨도 `SwipeBackEnabler`가 쓸기를 다시 허용해서 따로 둔다.
/// 막는 동안에만 그 화면의 스택에 걸리고, 화면이 스택에서 빠지거나 사라지면 저절로 풀린다.
struct SwipeBackBlocker: UIViewControllerRepresentable {
    let isBlocked: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.isBlocked = isBlocked }

    /// 화면이 풀어 주지 못하고 사라져도 남지 않게 약하게 든다.
    private static let controllers = NSHashTable<Controller>.weakObjects()

    static func isBlocking(_ navigationController: UINavigationController) -> Bool {
        controllers.allObjects.contains { $0.isBlocked && $0.navigationController === navigationController }
    }

    final class Controller: UIViewController {
        var isBlocked = false {
            didSet { if isBlocked { SwipeBackBlocker.controllers.add(self) } else { SwipeBackBlocker.controllers.remove(self) } }
        }
    }
}
