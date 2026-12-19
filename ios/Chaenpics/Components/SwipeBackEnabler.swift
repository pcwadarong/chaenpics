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

        /// 맨 처음 화면에서 허용하면 돌아갈 곳이 없어 화면이 멈춘다.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1
        }
    }
}
