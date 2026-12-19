import SwiftUI

struct OutlineTextField: View {
    let label: String
    @Binding var text: String

    var body: some View {
        TextField(label, text: $text, prompt: Text(label).foregroundStyle(Theme.Colors.pencil))
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
            .tint(Theme.Colors.ink)
            .padding(.horizontal, 12)
            .frame(minHeight: Theme.Spacing.minTouchTarget - Theme.Shape.outline * 2)
            .outlined()
    }
}
