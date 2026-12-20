import SwiftUI

extension View {
    /// 흰 바탕에 잉크 외곽선. 카드, 버튼, 입력창이 같이 쓴다. 시안처럼 선 두께만큼 안쪽 내용이 밀린다.
    func outlined(fill: Color = Theme.Colors.white, stroke: Color = Theme.Colors.ink) -> some View {
        padding(Theme.Shape.outline)
            // 상태 막대에 닿은 버튼의 바탕이 상태 막대까지 번지지 않게 한다.
            .background(fill, ignoresSafeAreaEdges: [])
            .overlay {
                Rectangle().strokeBorder(stroke, lineWidth: Theme.Shape.outline)
            }
    }

    /// 아직 없는 것을 새로 만드는 버튼의 점선 테두리.
    func dashedOutline() -> some View {
        padding(Theme.Shape.outline)
            .overlay {
                Rectangle().strokeBorder(
                    Theme.Colors.ink,
                    style: StrokeStyle(lineWidth: Theme.Shape.outline, dash: [4.5, 3])
                )
            }
    }
}

struct OutlineButtonStyle: ButtonStyle {
    enum Prominence: Equatable {
        case normal, primary
        /// 고른 칩.
        case selected
        /// 새로 만드는 버튼.
        case dashed
        /// 시트의 삭제 버튼.
        case destructive
        /// 잉크 바탕 위의 버튼. 글자와 외곽선의 색을 정한다.
        case onInk(Color)
        /// 잉크 바탕 위의 주요 버튼.
        case accentOnInk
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
        case .normal: innerText(label).outlined()
        case .selected: innerText(label).outlined(fill: Theme.Colors.accent)
        case .dashed: innerText(label).dashedOutline()
        case .destructive: innerText(label, color: Theme.Colors.white).outlined(fill: Theme.Colors.red)
        case .onInk(let color): innerText(label, color: color).outlined(fill: .clear, stroke: color)
        case .accentOnInk: innerText(label).outlined(fill: Theme.Colors.accent, stroke: Theme.Colors.white)
        case .primary:
            text(label)
                .foregroundStyle(Theme.Colors.white)
                .padding(.horizontal, horizontalPadding)
                .frame(minWidth: height, minHeight: height)
                .background(Theme.Colors.ink)
        }
    }

    private func innerText(_ label: some View, color: Color = Theme.Colors.ink) -> some View {
        let innerHeight = height - Theme.Shape.outline * 2
        return text(label)
            .foregroundStyle(color)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: innerHeight, minHeight: innerHeight)
    }

    @ViewBuilder
    private func text(_ label: some View) -> some View {
        switch typeface {
        case .body(let font): label.font(font).lineLimit(1)
        case .meta: label.centeredMetaFont().lineLimit(1)
        }
    }
}
