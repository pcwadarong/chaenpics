import SwiftUI

extension View {
    /// 흰 바탕에 잉크 외곽선. 카드, 버튼, 입력창이 같이 쓴다. 시안처럼 선 두께만큼 안쪽 내용이 밀린다.
    func outlined(fill: Color = Theme.Colors.white) -> some View {
        padding(Theme.Shape.outline)
            .background(fill)
            .overlay {
                Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline)
            }
    }
}

struct OutlineButtonStyle: ButtonStyle {
    enum Prominence {
        case normal, primary
        /// 고른 칩.
        case selected
    }

    enum Typeface {
        case body(Font)
        case meta
    }

    /// 눈에 보이는 높이. 44pt보다 작아도 터치 영역은 44pt다.
    let height: CGFloat
    /// 외곽선 안쪽의 좌우 여백.
    var horizontalPadding: CGFloat = 12
    var prominence = Prominence.normal
    var typeface = Typeface.body(Theme.Fonts.label.weight(.bold))

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        box(configuration.label)
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
            .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
    }

    @ViewBuilder
    private func box(_ label: some View) -> some View {
        switch prominence {
        case .normal, .selected:
            let innerHeight = height - Theme.Shape.outline * 2
            text(label)
                .foregroundStyle(Theme.Colors.ink)
                .padding(.horizontal, horizontalPadding)
                .frame(minWidth: innerHeight, minHeight: innerHeight)
                .outlined(fill: prominence == .selected ? Theme.Colors.accent : Theme.Colors.white)
        case .primary:
            text(label)
                .foregroundStyle(Theme.Colors.white)
                .padding(.horizontal, horizontalPadding)
                .frame(minWidth: height, minHeight: height)
                .background(Theme.Colors.ink)
        }
    }

    @ViewBuilder
    private func text(_ label: some View) -> some View {
        switch typeface {
        case .body(let font): label.font(font).lineLimit(1)
        case .meta: label.centeredMetaFont().lineLimit(1)
        }
    }
}
