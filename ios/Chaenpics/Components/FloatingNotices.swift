import SwiftUI

extension View {
    /// 화면 위에 떠 있는 알림 묶음. 화면은 알림 뒤와 옆까지 그대로 보이고 눌린다.
    /// 탭 화면이면 떠 있는 탭 막대 위에, 사진 화면이 떠 있으면 그 아래 막대 위에 놓인다(`noticeBottomInset`).
    /// 사진을 고르는 동안에는 화면 아래의 선택 바 위에 놓인다(`SelectionBarHeightKey`).
    func floatingNotices<Notices: View>(@ViewBuilder _ notices: () -> Notices) -> some View {
        modifier(FloatingNotices(notices: notices()))
    }
}

private struct FloatingNotices<Notices: View>: ViewModifier {
    let notices: Notices
    @Environment(\.noticeBottomInset) private var bottomInset
    @Environment(\.isSelectingPhotos) private var isSelecting

    @State private var selectionBarHeight: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onPreferenceChange(SelectionBarHeightKey.self) { selectionBarHeight = $0 }
            .overlay(alignment: .bottom) {
                stack.padding(.bottom, (isSelecting.wrappedValue ? selectionBarHeight : bottomInset) + 4)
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
