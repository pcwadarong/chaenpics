import SwiftUI

/// 탭 첫 화면의 머리글. 오른쪽 위 버튼은 탭마다 다르다.
struct TabHeader<Actions: View>: View {
    let tab: AppTab
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AdaptiveStack(spacing: 6) {
                Text("chaenpics")
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                actions
            }
            Text(tab.title)
                .titleStyle(.tab)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(tab.label)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 4)
    }
}

extension TabHeader where Actions == EmptyView {
    init(tab: AppTab) {
        self.init(tab: tab) { EmptyView() }
    }
}
