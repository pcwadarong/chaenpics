import SwiftUI

struct AppTabBar: View {
    @Binding var selection: AppTab
    /// 기기의 홈 표시줄 영역 높이. 막대를 얼마나 띄울지 정한다.
    var homeIndicator: CGFloat = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 고른 탭의 회색 알약이 탭 사이를 옮겨 가게 한다.
    @Namespace private var selectionSpace

    /// 막대 안쪽 칸의 높이. 칸 전체가 터치 영역이다.
    private static let itemHeight: CGFloat = 58
    /// 고른 탭의 회색 알약을 막대 안쪽으로 들여 놓는 폭. 알약이 막대 끝에 붙지 않는다.
    private static let selectionInset: CGFloat = 4
    /// 아이콘 크기. 글자와 함께 커지되, 가장 큰 글자에서 막대가 화면을 덮지 않게 `maxIconSize`에서 멈춘다.
    @ScaledMetric(relativeTo: .caption2) private var iconSize: CGFloat = 20
    private static let maxIconSize: CGFloat = 30
    /// 고른 탭 알약 안에서 글자 양옆을 비우는 폭. 글자와 함께 커져, 가장 큰 글자에서도 글자 끝이 알약 반원 밖으로 나가지 않는다.
    @ScaledMetric(relativeTo: .caption2) private var labelInset: CGFloat = 6
    /// 위 알림과 막대 사이. 알림이 막대에 붙어 한 덩어리로 보이지 않게 한다.
    private static let gapAbove: CGFloat = 8

    /// 화면 아래 끝에서 막대 아래 끝까지. 홈 표시줄이 있으면 그 영역에 반쯤 걸쳐 막대가 표시줄 바로 위에 서고,
    /// 없으면(홈 버튼 기기) 화면 끝에서 띄운다.
    nonisolated static func gapFromScreenEdge(homeIndicator: CGFloat) -> CGFloat {
        max(12, homeIndicator - 12)
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                item(tab)
            }
        }
        .padding(.horizontal, Self.selectionInset)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(TabBarBackground())
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, Self.gapAbove)
        // 안전 영역 아래 끝 기준이라, 홈 표시줄 영역에 걸치는 만큼은 음수다. 잰 높이도 그만큼 줄어
        // 스크롤 끝 여백과 알림이 막대 위 끝에 맞는다.
        .padding(.bottom, Self.gapFromScreenEdge(homeIndicator: homeIndicator) - homeIndicator)
    }

    private func item(_ tab: AppTab) -> some View {
        let isSelected = tab == selection

        return Button {
            select(tab)
        } label: {
            VStack(spacing: 2) {
                Image(systemName: tab.icon)
                    .symbolVariant(isSelected ? .fill : .none)
                    .font(.system(size: min(iconSize, Self.maxIconSize)))
                    // 선 아이콘과 채운 아이콘의 높이가 달라도 글자가 들썩이지 않게 아이콘 칸을 고정한다.
                    .frame(height: min(iconSize, Self.maxIconSize) * 1.2)
                Text(tab.label)
                    .font(.caption2.weight(.medium))
                    // 양옆을 띄운 만큼 칸이 좁아, 가장 큰 글자에서 두 글자가 세로로 갈라지지 않게 한 줄에서 줄인다.
                    .lineLimit(1)
                    .shrinksToMinimum(from: .caption2)
            }
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, labelInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Theme.Colors.ink.opacity(0.08))
                        .matchedGeometryEffect(id: "selection", in: selectionSpace)
                }
            }
            .padding(Self.selectionInset)
            .frame(minHeight: Self.itemHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // 아이콘과 글자가 버튼 안의 요소로 따로 잡혀 탭 이름이 두 번 나오고 아이콘은 이름("gearshape")으로 읽혔다.
        // 탭 이름 하나만 가진 버튼으로 대신 알린다.
        .accessibilityRepresentation {
            Button(tab.label) { select(tab) }
        }
        // 줄여 보이는 큰 글자에서도 길게 누르면 탭 이름을 크게 보여 준다.
        .accessibilityShowsLargeContentViewer()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ tab: AppTab) {
        // 움직임 줄이기를 켰으면 알약이 미끄러지지 않고 바로 옮겨 앉는다.
        withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0)) { selection = tab }
    }
}

/// 탭 막대의 바탕. iOS 26은 surface를 섞은 시스템 유리, 그 아래는 흐린 재료 위에 종이를 옅게 덮고 약한 그림자를 둔다.
private struct TabBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // 유리만 두면 뒤 사진의 밝기를 따라가 ink 아이콘과 글자가 묻힌다. surface를 섞어 테마의 바탕 밝기에 묶어 둔다.
            content.glassEffect(.regular.tint(Theme.Colors.surface.opacity(0.8)), in: .capsule)
        } else {
            content.background {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(Theme.Colors.paper.opacity(0.35)))
                    .shadow(color: Theme.Colors.shadow, radius: 10, y: 2)
            }
        }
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
