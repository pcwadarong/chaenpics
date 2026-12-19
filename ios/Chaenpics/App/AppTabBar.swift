import SwiftUI

struct AppTabBar: View {
    @Binding var selection: AppTab

    /// 시안의 탭 막대 84pt에서 홈 표시줄 영역 34pt를 뺀 높이.
    private static let itemHeight: CGFloat = 50

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                if tab != AppTab.allCases.first {
                    Theme.Colors.ink.frame(width: Theme.Shape.outline)
                }
                item(tab)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .overlay(alignment: .top) {
            Theme.Colors.ink.frame(height: Theme.Shape.outline)
        }
        .background(Theme.Colors.white, ignoresSafeAreaEdges: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func item(_ tab: AppTab) -> some View {
        let isSelected = tab == selection

        return Button {
            selection = tab
        } label: {
            Text(tab.label)
                .font(Theme.Fonts.label.weight(isSelected ? .bold : .regular))
                .foregroundStyle(isSelected ? Theme.Colors.white : Theme.Colors.ink)
                .frame(maxWidth: .infinity, minHeight: Self.itemHeight)
                // 기본값이면 잉크가 홈 표시줄 영역까지 번져 칸 구분선과 높이가 어긋난다.
                .background(isSelected ? Theme.Colors.ink : Theme.Colors.white, ignoresSafeAreaEdges: [])
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
