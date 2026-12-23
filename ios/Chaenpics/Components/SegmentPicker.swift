import SwiftUI

/// 외곽선 박스를 똑같이 나눠 여럿 중 하나를 고른다.
struct SegmentPicker<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                if option != options.first {
                    Theme.Colors.ink.frame(width: Theme.Shape.outline)
                }
                segment(option)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .outlined()
    }

    private func segment(_ option: Option) -> some View {
        let isSelected = option == selection

        return Button {
            selection = option
        } label: {
            Text(title(option))
                .font(Theme.Fonts.label.weight(isSelected ? .bold : .regular))
                .foregroundStyle(isSelected ? Theme.Colors.white : Theme.Colors.ink)
                .lineLimit(1)
                .shrinksToMinimum(from: .footnote)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                .background(isSelected ? Theme.Colors.ink : Theme.Colors.white)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
