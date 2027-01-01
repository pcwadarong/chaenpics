import SwiftUI
import UIKit

/// 시트가 떠 있을 때도 보여야 하는 `SaveNotice`. 앱 창 위에 작은 창을 하나 더 띄워 화면 위쪽에 그린다.
/// 탭 막대 위의 알림은 시트와 키보드에 가려서, 위젯을 눌렀는데 닫기를 막은 시트가 있을 때만 이걸 쓴다.
@MainActor
enum OverSheetNotice {
    private static var window: PassthroughWindow?

    static func show(_ message: String, close: @escaping () -> Void) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }) ?? UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let content = SaveNotice(message: message, buttonTitle: "확인", action: close)
            // 위쪽에 놓여 아래 선도 있어야 시트와 갈린다.
            .overlay(alignment: .bottom) { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
            .frame(maxHeight: .infinity, alignment: .top)
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        let window = self.window ?? PassthroughWindow(windowScene: scene)
        // 시트와 확인 창보다 위, 키보드는 아래쪽이라 위쪽 자리를 가리지 않는다.
        window.windowLevel = .alert + 1
        // 앱 창과 따로 있는 창이라 설정의 테마를 직접 건다.
        window.overrideUserInterfaceStyle = AppTheme.stored().interfaceStyle
        window.rootViewController = host
        window.isHidden = false
        self.window = window
    }

    static func hide() {
        window?.isHidden = true
        window = nil
    }
}

/// 알림 밖을 누르면 아래 앱 창이 받는다. 알림이 화면 위쪽만 차지하기 때문이다.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        return view === rootViewController?.view ? nil : view
    }
}
