import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

@Suite(.serialized, .timeLimit(.minutes(1)))
struct AppThemeTests {
    /// 고르지 않았거나 모르는 값이면 시스템이다. 고른 값은 다음에 읽어도 그대로다.
    @Test func readsTheChosenTheme() throws {
        let defaults = try #require(UserDefaults(suiteName: "AppThemeTests-\(UUID().uuidString)"))
        #expect(AppTheme.stored(in: defaults) == .system)
        for theme in AppTheme.allCases {
            defaults.set(theme.rawValue, forKey: AppTheme.key)
            #expect(AppTheme.stored(in: defaults) == theme)
        }
        defaults.set("sepia", forKey: AppTheme.key)
        #expect(AppTheme.stored(in: defaults) == .system)
        defaults.set(3, forKey: AppTheme.key)
        #expect(AppTheme.stored(in: defaults) == .system)
    }

    /// `@AppStorage`는 고른 값을 rawValue로 쓴다. 저장된 글자가 바뀌면 앱을 새로 깐 것처럼 시스템으로 돌아간다.
    @Test func storesStableNames() {
        #expect(AppTheme.allCases.map(\.rawValue) == ["system", "light", "dark"])
        #expect(AppTheme.allCases.map(\.title) == ["시스템", "라이트", "다크"])
    }

    /// 시스템은 창에 아무것도 걸지 않아 앱을 쓰는 중에 폰 설정이 바뀌어도 따라간다.
    @MainActor
    @Test func appliesToEveryWindow() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true }
        AppTheme.dark.apply(to: [scene])
        #expect(window.overrideUserInterfaceStyle == .dark)
        #expect(window.traitCollection.userInterfaceStyle == .dark)
        AppTheme.light.apply(to: [scene])
        #expect(window.traitCollection.userInterfaceStyle == .light)
        AppTheme.stored().apply(to: [scene])
        AppTheme.system.apply(to: [scene])
        #expect(window.overrideUserInterfaceStyle == .unspecified)
        AppTheme.stored().apply(to: [scene])
    }

    /// 켤 때는 값이 바뀌지 않아도 저장된 테마를 창에 건다. 앱 화면이 붙이는 `followsAppTheme`을 새 창에 띄워 본다.
    @MainActor
    @Test func appliesTheStoredThemeOnLaunch() async throws {
        let before = UserDefaults.standard.string(forKey: AppTheme.key)
        defer { UserDefaults.standard.set(before, forKey: AppTheme.key) }
        // 앱 창도 같은 값을 보고 있어 저장하면 모든 창에 걸린다. 그게 끝난 뒤에 새 창을 만들어야 새 화면이 건 것만 본다.
        for theme in [AppTheme.dark, .light] {
            UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key)
            try await waitUntil { UIApplication.shared.appWindows.allSatisfy { $0.overrideUserInterfaceStyle == theme.interfaceStyle } }
            let screen = try HostedScreen(Color.clear)
            #expect(screen.window.overrideUserInterfaceStyle == .unspecified)
            let launched = try HostedScreen(Color.clear.followsAppTheme())
            try await waitUntil { launched.window.overrideUserInterfaceStyle == theme.interfaceStyle }
            #expect(launched.window.overrideUserInterfaceStyle == theme.interfaceStyle)
        }
    }

    /// 시트 위 알림은 앱 창과 따로 뜨는 창이라 띄울 때 저장된 테마를 직접 건다.
    @MainActor
    @Test func overSheetNoticeFollowsTheStoredTheme() {
        let before = UserDefaults.standard.string(forKey: AppTheme.key)
        defer {
            OverSheetNotice.hide()
            UserDefaults.standard.set(before, forKey: AppTheme.key)
        }
        for theme in [AppTheme.dark, .light, .system] {
            UserDefaults.standard.set(theme.rawValue, forKey: AppTheme.key)
            OverSheetNotice.show("알림") {}
            let window = UIApplication.shared.appWindows.first { $0.windowLevel == .alert + 1 && !$0.isHidden }
            #expect(window?.overrideUserInterfaceStyle == theme.interfaceStyle)
            OverSheetNotice.hide()
        }
    }

    @MainActor
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// 설정에서 고르면 바로 저장되고 앱의 창이 바뀐다. 시스템으로 돌아가면 창에 건 것이 풀린다.
    @MainActor
    @Test func settingsPickerChangesTheWindow() async throws {
        let before = UserDefaults.standard.string(forKey: AppTheme.key)
        defer { UserDefaults.standard.set(before, forKey: AppTheme.key) }
        let homes = HomeLocationStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let screen = try HostedScreen(SettingsScreen(notifier: .live, homes: homes))

        // 이미 다크로 저장돼 있으면 "다크"를 눌러도 값이 그대로라 앱이 창을 바꾸지 않는다. 다크가 아닌 다른 값에서 시작한다.
        // 값을 바꾸고 바로 누르면 앱이 두 번의 바뀜을 하나로 봐 넘기므로, 창에 다크를 걸어 두고 앱이 풀 때까지 기다린다.
        let start = AppTheme.stored() == .light ? AppTheme.system : .light
        screen.window.overrideUserInterfaceStyle = .dark
        UserDefaults.standard.set(start.rawValue, forKey: AppTheme.key)
        for _ in 0..<200 where screen.window.overrideUserInterfaceStyle != start.interfaceStyle {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.window.overrideUserInterfaceStyle == start.interfaceStyle)

        try await screen.tap("다크")
        #expect(AppTheme.stored() == .dark)
        for _ in 0..<200 where screen.window.traitCollection.userInterfaceStyle != .dark {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.window.overrideUserInterfaceStyle == .dark)

        try await screen.tap("시스템")
        #expect(AppTheme.stored() == .system)
        for _ in 0..<200 where screen.window.overrideUserInterfaceStyle != .unspecified {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(screen.window.overrideUserInterfaceStyle == .unspecified)
    }
}

/// 색 토큰의 실제 값. 밝은 화면은 다크 테마 전과 같은 값이어야 하고, 어두운 화면은 대비 기준을 넘어야 한다.
@Suite
struct ThemeColorTests {
    private typealias C = Theme.Colors

    /// 다크 테마 전의 밝은 화면 값. 바꾸면 밝은 화면이 달라진다.
    @Test(arguments: [
        (C.ink, 0x1A1A1A), (C.paper, 0xF5F5F3), (C.surface, 0xFFFFFF), (C.onInk, 0xFFFFFF), (C.pencil, 0x555555),
        (C.line, 0xDCDCD8), (C.accent, 0x85CED1), (C.red, 0xC93A15),
        (C.bar, 0x1A1A1A), (C.onBar, 0xFFFFFF), (C.barAccent, 0x85CED1), (C.onBarAccent, 0x1A1A1A),
        (C.Fixed.ink, 0x1A1A1A), (C.Fixed.white, 0xFFFFFF), (C.Fixed.accent, 0x85CED1),
    ])
    func lightValuesStayTheSame(color: Color, hex: Int) {
        #expect(RGB(color, .light).hex == hex)
    }

    /// 사진 위 표시는 어두운 화면에서도 밝은 화면의 값이다.
    @Test(arguments: [C.Fixed.ink, C.Fixed.white, C.Fixed.accent])
    func fixedColorsIgnoreTheme(color: Color) {
        #expect(RGB(color, .dark).hex == RGB(color, .light).hex)
    }

    /// 선과 그림자의 진하기는 그대로다.
    @Test func lightAlphasStayTheSame() {
        #expect(abs(RGB(C.softEdge, .light).alpha - 0.14) < 0.001)
        #expect(abs(RGB(C.divider, .light).alpha - 0.09) < 0.001)
        #expect(abs(RGB(C.rule, .light).alpha - 0.35) < 0.001)
        #expect(RGB(C.shadow, .light).hex == 0x1A1A1A)
        #expect(abs(RGB(C.shadow, .light).alpha - 0.12) < 0.001)
    }

    /// 글자와 바탕. 본문 글자는 4.5:1 이상이다(WCAG AA).
    /// 보조 버튼은 ink 7%, 막대 위 버튼은 글자색 16%를 바탕에 깐다(`OutlineButtonStyle`).
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func textContrast(style: UIUserInterfaceStyle) {
        let pairs: [(String, Color, Color, Color?)] = [
            ("본문/종이", C.ink, C.paper, nil),
            ("본문/카드", C.ink, C.surface, nil),
            ("보조 글자/종이", C.pencil, C.paper, nil),
            ("보조 글자/카드", C.pencil, C.surface, nil),
            ("빨강 글자/종이", C.red, C.paper, nil),
            ("빨강 글자/카드", C.red, C.surface, nil),
            ("잉크 버튼 글자", C.onInk, C.ink, nil),
            ("빨강 버튼 글자", C.onInk, C.red, nil),
            ("고른 카드 글자", C.ink, C.accent, nil),
            ("보조 버튼 글자/종이", C.ink, C.ink.opacity(OutlineButtonStyle.tint), C.paper),
            ("보조 버튼 글자/카드", C.ink, C.ink.opacity(OutlineButtonStyle.tint), C.surface),
            ("보조 글자/카드 안 버튼", C.pencil, C.ink.opacity(OutlineButtonStyle.tint), C.surface),
            ("선택 바 글자", C.onBar, C.bar, nil),
            ("선택 바 흐린 버튼 글자", C.onBar, C.onBar.opacity(OutlineButtonStyle.onBarTint), C.bar),
            ("선택 바 이동 버튼 글자", C.onBarAccent, C.barAccent, nil),
            ("사진 위 배지", C.Fixed.white, C.Fixed.ink, nil),
            ("사진 위 이름표", C.Fixed.ink, C.Fixed.accent, nil),
        ]
        for (name, text, fill, under) in pairs {
            let ratio = contrast(text, fill, under: under, style)
            #expect(ratio >= 4.5, "\(name) \(style == .dark ? "다크" : "라이트") \(ratio)")
        }
    }

    /// 큰 글자와 아이콘, 바탕으로 경계를 보이는 버튼은 3:1 이상이다.
    @Test(arguments: [UIUserInterfaceStyle.light, .dark])
    func iconContrast(style: UIUserInterfaceStyle) {
        let pairs: [(String, Color, Color)] = [
            ("선택 바 이동 버튼", C.barAccent, C.bar),
            ("잉크 버튼/종이", C.ink, C.paper),
            ("빨강 버튼/종이", C.red, C.paper),
            ("빨강 버튼/선택 바", C.red, C.bar),
        ]
        for (name, front, back) in pairs {
            let ratio = contrast(front, back, under: nil, style)
            #expect(ratio >= 3, "\(name) \(style == .dark ? "다크" : "라이트") \(ratio)")
        }
    }

    /// 막대는 테두리 없이 밝기로 뒤 목록(paper)과 카드(surface)보다 밝아야 갈린다. 어두운 화면에서 흰 막대가 되지 않는다.
    @Test func barStandsApartInDark() {
        let bar = RGB(C.bar, .dark).luminance
        #expect(bar > RGB(C.surface, .dark).luminance)
        #expect(bar > RGB(C.paper, .dark).luminance)
        #expect(contrast(C.bar, C.paper, under: nil, .dark) >= 1.2)
        #expect(bar < 0.05)
    }

    /// 반투명한 바탕은 `under` 위에 겹친 색으로 잰다.
    private func contrast(_ text: Color, _ fill: Color, under: Color?, _ style: UIUserInterfaceStyle) -> Double {
        var back = RGB(fill, style)
        if let under { back = back.over(RGB(under, style)) }
        let front = RGB(text, style).over(back)
        let (high, low) = (max(front.luminance, back.luminance), min(front.luminance, back.luminance))
        return (high + 0.05) / (low + 0.05)
    }
}

private struct RGB {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    init(_ color: Color, _ style: UIUserInterfaceStyle) {
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        (red, green, blue, alpha) = (r, g, b, a)
    }

    private init(red: Double, green: Double, blue: Double) {
        (self.red, self.green, self.blue, alpha) = (red, green, blue, 1)
    }

    var hex: Int {
        [red, green, blue].reduce(0) { $0 << 8 | Int(($1 * 255).rounded()) }
    }

    func over(_ back: RGB) -> RGB {
        RGB(
            red: red * alpha + back.red * (1 - alpha),
            green: green * alpha + back.green * (1 - alpha),
            blue: blue * alpha + back.blue * (1 - alpha)
        )
    }

    var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }
}

private extension UIApplication {
    var appWindows: [UIWindow] { connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows) }
}
