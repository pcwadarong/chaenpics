import SwiftUI

/// 내비게이션 막대(뒤로 버튼, 막대의 아이콘 버튼)는 ink로, 막대 아래 화면은 앱 tint(mint)로 칠한다.
/// 앱 전체 tint가 mint라 그대로 두면 막대도 mint가 되는데, mint는 선택과 주요 버튼에만 쓴다.
/// 뒤로 버튼(iOS 17~25의 "‹ 앞 화면")은 NavigationStack의 tint를, 막대 버튼은 `.toolbar`를 단 화면의 tint를 따른다.
/// 그래서 스택 바깥과 막대 버튼 묶음에 `barTint()`를, 스택 안 화면에 `screenTint()`를 붙인다.
/// `UINavigationBar.appearance().tintColor`는 SwiftUI가 막대 버튼에 tint를 따로 칠해 덮이므로 쓰지 않는다.
extension View {
    /// NavigationStack 바깥과 `ToolbarItemGroup` 안의 버튼에 붙인다.
    func barTint() -> some View {
        tint(Theme.Colors.ink)
    }

    /// `barTint()`를 붙인 NavigationStack 안의 맨 처음 화면과 들어간 화면에 붙여 앱 tint를 되돌린다.
    /// 스위치, 입력 커서가 ink로 바뀌지 않게 한다.
    func screenTint() -> some View {
        tint(Theme.Colors.accent)
    }

    /// 알림창과 확인 메뉴(`alert`, `confirmationDialog`)는 띄운 자리의 tint로 버튼 글자를 칠한다.
    /// mint 글자는 알림창의 옅은 바탕 위에서 대비가 2:1도 안 돼, 뒤에 깐 빈 뷰에서 ink로 띄운다.
    /// 화면의 tint는 그대로고, 파괴 버튼의 빨강은 시스템이 칠한다. `.dialogs { $0.alert(...) }`
    func dialogs<Dialogs: View>(@ViewBuilder _ attach: (Color) -> Dialogs) -> some View {
        background { attach(Color.clear).tint(Theme.Colors.ink) }
    }
}
