import SwiftUI

/// 외곽선 박스 안의 설정 한 줄. 왼쪽에 이름, 오른쪽에 값. 높이 44pt.
struct OptionRow<Value: View>: View {
    let title: String
    @ViewBuilder let value: Value

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.Fonts.body)
            Spacer(minLength: 0)
            value
        }
        .foregroundStyle(Theme.Colors.ink)
        .padding(.horizontal, 14)
        .frame(minHeight: Theme.Spacing.minTouchTarget)
        .contentShape(.rect)
    }
}

/// 켜고 끄는 설정 줄. 오른쪽은 iOS 스위치다(소유자 결정, 2026-12-25).
struct OnOffRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).font(Theme.Fonts.body)
        }
        .tint(Theme.Colors.accent)
        .foregroundStyle(Theme.Colors.ink)
        .padding(.horizontal, 14)
        .frame(minHeight: Theme.Spacing.minTouchTarget)
    }
}
