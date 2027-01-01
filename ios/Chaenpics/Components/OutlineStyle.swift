import SwiftUI

extension View {
    /// 잉크 외곽선. 메인 색 버튼과 고른 칩, 연결 그림의 상자처럼 진한 테두리가 뜻을 가진 곳에만 쓴다(docs/DESIGN.md "테두리").
    /// 시안처럼 선 두께만큼 안쪽 내용이 밀린다.
    func outlined(fill: Color = Theme.Colors.surface, stroke: Color = Theme.Colors.ink) -> some View {
        padding(Theme.Shape.outline)
            // 상태 막대에 닿은 버튼의 바탕이 상태 막대까지 번지지 않게 한다.
            .background(fill, ignoresSafeAreaEdges: [])
            .overlay {
                Rectangle().strokeBorder(stroke, lineWidth: Theme.Shape.outline)
            }
    }

    /// 정보를 묶는 카드와 박스, 입력창. 바탕에 연한 테두리를 둘러 종이 위에서 묶음의 끝이 보이게 한다.
    /// 테두리는 안쪽에 겹쳐 그려 크기를 바꾸지 않는다.
    func card(fill: Color = Theme.Colors.surface) -> some View {
        background(fill, ignoresSafeAreaEdges: [])
            .overlay {
                Rectangle()
                    .strokeBorder(Theme.Colors.softEdge, lineWidth: Theme.Shape.softEdge)
                    .allowsHitTesting(false)
            }
    }

    /// 테두리 없는 카드 안에서 칸을 꽉 채운 글자 버튼의 바탕. 보조 버튼(`.normal`)과 같은 옅은 잉크라
    /// 카드의 값 줄과 다르게 눌리는 것으로 읽힌다.
    func buttonCellFill(_ fill: Color = Theme.Colors.ink.opacity(OutlineButtonStyle.tint)) -> some View {
        background(fill)
    }

    /// 아직 없는 것을 새로 만드는 버튼의 점선 테두리. 연결 보기의 필름 롤 상자는 다른 상자처럼 ink로 그린다.
    func dashedOutline(_ stroke: Color = Theme.Colors.rule) -> some View {
        padding(Theme.Shape.outline)
            .overlay {
                Rectangle().strokeBorder(
                    stroke,
                    style: StrokeStyle(lineWidth: Theme.Shape.outline, dash: [4.5, 3])
                )
            }
    }
}

struct OutlineButtonStyle: ButtonStyle {
    enum Prominence: Equatable {
        /// 보조 버튼. 테두리 없이 옅은 잉크 바탕이다.
        case normal
        /// 잉크 바탕의 주요 버튼.
        case primary
        /// 메인 색 바탕의 확인 버튼과 고른 칩. 메인 색은 종이 위에서 경계가 흐려 테두리를 둔다.
        case selected
        /// 새로 만드는 버튼.
        case dashed
        /// 삭제 버튼. 시트와 선택 바 모두 red 바탕에 `onInk` 글자다.
        case destructive
        /// 막대(`Theme.Colors.bar`) 위의 버튼. 글자색을 정하고, 바탕은 그 색을 옅게 깐다.
        case onBar(Color)
        /// 막대 위의 주요 버튼.
        case accentOnBar
        /// 바탕도 테두리도 없는 글자 버튼. 시트의 닫기와 뒤로.
        case plain

        /// 테두리를 그리는지. 그리면 그 두께만큼 안쪽 내용이 줄어든다.
        var hasOutline: Bool {
            switch self {
            case .selected, .dashed: true
            default: false
            }
        }
    }

    enum Typeface {
        case body(Font)
        case meta
    }

    /// 눈에 보이는 높이. 44pt보다 작아도 터치 영역은 44pt다.
    let height: CGFloat
    /// 안쪽의 좌우 여백.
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
        case .normal: filled(label, fill: Theme.Colors.ink.opacity(Self.tint))
        case .primary: filled(label, fill: Theme.Colors.ink, color: Theme.Colors.onInk)
        case .selected: innerText(label).outlined(fill: Theme.Colors.accent)
        case .dashed: innerText(label).dashedOutline()
        case .destructive: filled(label, fill: Theme.Colors.red, color: Theme.Colors.onInk)
        case .onBar(let color): filled(label, fill: color.opacity(Self.onBarTint), color: color)
        case .accentOnBar: filled(label, fill: Theme.Colors.barAccent, color: Theme.Colors.onBarAccent)
        case .plain: filled(label, fill: .clear)
        }
    }

    private func filled(_ label: some View, fill: Color, color: Color = Theme.Colors.ink) -> some View {
        text(label)
            .foregroundStyle(color)
            .padding(.horizontal, horizontalPadding)
            .frame(minWidth: height, minHeight: height)
            .background(fill, ignoresSafeAreaEdges: [])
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

    /// 보조 버튼의 바탕. 종이와 흰 박스 위 어디서나 버튼 자리가 보이는 가장 옅은 값이다.
    static let tint = 0.07
    /// 막대 위 버튼의 바탕.
    static let onBarTint = 0.16
}
