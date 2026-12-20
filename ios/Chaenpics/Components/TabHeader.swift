import SwiftUI

/// 탭 첫 화면의 머리글. 오른쪽 위 버튼은 탭마다 다르다. `amount`를 정하면 탭 이름을 작게 올리고 그 값을 크게 보여준다.
struct TabHeader<Actions: View>: View {
    let tab: AppTab
    var amount: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AdaptiveStack(spacing: 6) {
                Text(amount == nil ? "chaenpics" : tab.title)
                    .accessibilityLabel(amount == nil ? "chaenpics" : tab.label)
                    .centeredMetaFont()
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                actions
            }
            Text(amount ?? tab.title)
                .titleStyle(.tab)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .accessibilityLabel(amount ?? tab.label)
                .accessibilityAddTraits(.isHeader)
        }
        .padding(.top, 4)
    }
}

extension TabHeader where Actions == EmptyView {
    init(tab: AppTab, amount: String? = nil) {
        self.init(tab: tab, amount: amount) { EmptyView() }
    }
}
