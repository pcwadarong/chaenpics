import SwiftUI

extension View {
    /// 화면 위에 떠 있는 알림 묶음. 화면은 알림 뒤와 옆까지 그대로 보이고 눌린다.
    /// 탭 화면이면 떠 있는 탭 막대 위에, 사진 화면이 떠 있으면 그 아래 막대 위에 놓인다(`noticeBottomInset`).
    /// 사진을 고르는 동안에는 화면 아래의 선택 바를 가리지 않게 화면 밑에 자리를 잡는다.
    func floatingNotices<Notices: View>(@ViewBuilder _ notices: () -> Notices) -> some View {
        modifier(FloatingNotices(notices: notices()))
    }
}

private struct FloatingNotices<Notices: View>: ViewModifier {
    let notices: Notices
    @Environment(\.noticeBottomInset) private var bottomInset
    @Environment(\.isSelectingPhotos) private var isSelecting

    // 두 자리 모두 늘 붙여 둔다. 고르기를 켜고 끌 때 화면을 if로 갈라 그리면 내비게이션 스택이 새로 만들어진다.
    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isSelecting.wrappedValue { stack }
            }
            .overlay(alignment: .bottom) {
                if !isSelecting.wrappedValue { stack.padding(.bottom, bottomInset + 4) }
            }
    }

    private var stack: some View {
        VStack(spacing: 0) { notices }
            // 알림마다 탭 막대 높이만큼 다시 올리지 않는다.
            .environment(\.tabBarHeight, 0)
    }
}

extension EnvironmentValues {
    /// 떠 있는 알림을 화면 아래 끝에서 얼마나 띄울지. 탭 막대와 그 위 알림, 떠 있는 사진 화면의 아래 막대 높이다. `RootView`가 정한다.
    @Entry var noticeBottomInset: CGFloat = 0
}
