import SwiftUI

struct AppTabBar: View {
    @Binding var selection: AppTab

    /// 시안의 탭 막대 84pt에서 홈 표시줄 영역 34pt를 뺀 높이. 칸 전체가 터치 영역이다.
    private static let itemHeight: CGFloat = 50
    /// 고른 탭의 잉크 칸을 터치 영역 안쪽으로 들여 놓는 폭. 칸끼리 붙지 않아 구분선이 없어도 갈린다.
    private static let selectionInset: CGFloat = 6

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                item(tab)
            }
        }
        .padding(.horizontal, Self.selectionInset)
        .fixedSize(horizontal: false, vertical: true)
        // 위 경계선 없이 흐린 바탕이 홈 표시줄 영역까지 이어 덮는다. 스크롤한 사진이 아래로 비쳐 보인다.
        .background {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Theme.Colors.paper.opacity(0.35))
                .ignoresSafeArea(edges: .bottom)
        }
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(isSelected ? Theme.Colors.ink : .clear, ignoresSafeAreaEdges: [])
                .padding(Self.selectionInset)
                .frame(minHeight: Self.itemHeight)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

extension EnvironmentValues {
    /// 탭 막대와 그 위 알림을 합친 높이. 탭 화면에만 내려 보낸다. 고르는 중처럼 막대가 없거나 탭 막대 묶음 안이면 0이다.
    @Entry var tabBarHeight: CGFloat = 0
}

extension View {
    /// 탭 화면 맨 아래에 두는 알림과 버튼에 붙인다. 떠 있을 때만 탭 막대 높이만큼 올리고, 비어 있을 때는
    /// 자리를 차지하지 않아 화면이 탭 막대 뒤까지 이어진다. `SaveNotice`는 스스로 붙인다.
    /// 안쪽에는 0을 내려 보내, 알림 묶음에 붙이면 그 안의 알림마다 겹쳐 올리지 않는다.
    func clearsTabBar() -> some View {
        modifier(TabBarClearance())
    }
}

/// 탭 화면 맨 아래에 알림이 떠 있는지. 떠 있으면 탭이 스크롤 끝 여백을 빼서 빈 자리가 두 번 생기지 않는다.
struct TabBarClearanceKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct TabBarClearance: ViewModifier {
    @Environment(\.tabBarHeight) private var tabBarHeight
    @State private var isShowing = false

    func body(content: Content) -> some View {
        content
            .environment(\.tabBarHeight, 0)
            .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { isShowing = $0 }
            .padding(.bottom, isShowing ? tabBarHeight : 0)
            .preference(key: TabBarClearanceKey.self, value: isShowing && tabBarHeight > 0)
    }
}
