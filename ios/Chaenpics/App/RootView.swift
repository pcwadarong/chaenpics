import SwiftUI

enum AppTab: CaseIterable {
    case folders, cleanup, people

    var label: String {
        switch self {
        case .folders: "폴더"
        case .cleanup: "정리"
        case .people: "인물"
        }
    }

    var title: String {
        switch self {
        case .folders: "folders"
        case .cleanup: "cleanup"
        case .people: "people"
        }
    }
}

struct RootView: View {
    @State private var selection = AppTab.folders

    var body: some View {
        VStack(spacing: 0) {
            // 기본 탭 막대는 iOS 26에서 둥근 유리 모양이라 숨기고 AppTabBar를 쓴다.
            // TabView 자체는 남겨야 탭을 오가도 각 탭의 스크롤과 화면 이동 상태가 유지된다.
            TabView(selection: $selection) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    EmptyTabScreen(tab: tab)
                        .toolbar(.hidden, for: .tabBar)
                        .tag(tab)
                }
            }
            AppTabBar(selection: $selection)
        }
        .background(Theme.Colors.paper)
    }
}

private struct EmptyTabScreen: View {
    let tab: AppTab

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("chaenpics")
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.ink)
            Text(tab.title)
                .titleStyle(.tab)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(tab.label)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.Colors.paper)
    }
}
