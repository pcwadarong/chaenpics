import SwiftUI
import UIKit

/// 설정의 "테마". 이 폰에만 저장하고 서버에 보내지 않는다. 처음에는 폰 설정을 따른다.
enum AppTheme: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    var title: String {
        switch self {
        case .system: "시스템"
        case .light: "라이트"
        case .dark: "다크"
        }
    }

    /// 창에 거는 값. 시스템이면 걸지 않아 앱을 쓰는 중에 폰 설정이 바뀌어도 따라간다.
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// `@AppStorage`도 같은 키를 쓴다.
    static let key = "app.theme"
    static let defaultTheme = AppTheme.system

    /// 모르는 값(다음 판에서 지운 테마 등)이면 시스템이다.
    static func stored(in defaults: UserDefaults = .standard) -> AppTheme {
        defaults.string(forKey: key).flatMap(AppTheme.init(rawValue:)) ?? defaultTheme
    }

    /// 앱의 모든 창에 건다. 시트, 확인 창, 메뉴, 키보드, 지도, 상태 막대, UIKit으로 띄운 화면이 창을 따라간다.
    /// `preferredColorScheme`은 떠 있는 시트에서 nil(시스템)로 돌아갈 때 한 박자 늦게 풀려 쓰지 않는다.
    /// 나중에 만드는 창(`OverSheetNotice`)은 만들 때 `stored()`를 건다.
    @MainActor
    func apply(to scenes: Set<UIScene> = UIApplication.shared.connectedScenes) {
        for window in scenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) {
            window.overrideUserInterfaceStyle = interfaceStyle
        }
    }
}

/// 앱의 맨 위 화면에 붙인다. 켤 때 저장된 값을 걸고, 설정에서 바꾸면 다시 건다.
private struct AppThemeFollower: ViewModifier {
    @AppStorage(AppTheme.key) private var theme = AppTheme.defaultTheme

    func body(content: Content) -> some View {
        content.onChange(of: theme, initial: true) { theme.apply() }
    }
}

extension View {
    func followsAppTheme() -> some View { modifier(AppThemeFollower()) }
}
