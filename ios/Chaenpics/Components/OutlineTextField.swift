import SwiftUI

struct OutlineTextField: View {
    let label: String
    @Binding var text: String
    /// 정하면 여러 줄을 쓴다. 이 줄 수보다 길어지면 안에서 스크롤한다.
    var lines: ClosedRange<Int>?

    var body: some View {
        TextField(
            label, text: $text, prompt: Text(label).foregroundStyle(Theme.Colors.pencil),
            axis: lines == nil ? .horizontal : .vertical
        )
            .lineLimit(lines ?? 1...1)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
            .tint(Theme.Colors.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, lines == nil ? 0 : 10)
            .frame(minHeight: Theme.Spacing.minTouchTarget - Theme.Shape.outline * 2)
            .outlined()
    }
}
