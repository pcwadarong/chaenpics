import SwiftUI

extension View {
    /// 흰 바탕에 잉크 외곽선. 카드, 버튼, 입력창이 같이 쓴다.
    func outlined(fill: Color = Theme.Colors.white) -> some View {
        background(fill)
            .overlay {
                Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline)
            }
    }
}

struct OutlineButtonStyle: ButtonStyle {
    enum Prominence {
        case normal, primary
    }

    /// 눈에 보이는 높이. 44pt보다 작아도 터치 영역은 44pt다.
    let height: CGFloat
    var prominence = Prominence.normal
    var font = Theme.Fonts.label.bold()

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(font)
            .lineLimit(1)
            .foregroundStyle(prominence == .primary ? Theme.Colors.white : Theme.Colors.ink)
            .padding(.horizontal, 12)
            .frame(minWidth: height, minHeight: height)
            .outlined(fill: prominence == .primary ? Theme.Colors.ink : Theme.Colors.white)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
    }
}
