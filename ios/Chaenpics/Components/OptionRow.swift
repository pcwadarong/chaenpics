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

/// 켜고 끄는 설정 줄. 켜면 ink 바탕의 ON이다.
struct OnOffRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            OptionRow(title: title) {
                Text(isOn ? "ON" : "OFF")
                    .centeredMetaFont()
                    .foregroundStyle(isOn ? Theme.Colors.white : Theme.Colors.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .outlined(fill: isOn ? Theme.Colors.ink : Theme.Colors.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "켜짐" : "꺼짐")
        .accessibilityAddTraits(.isToggle)
    }
}
