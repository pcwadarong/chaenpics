import SwiftUI

/// 고른 장 수와 할 수 있는 일. 고르는 동안 하단 탭 자리에 놓인다.
struct SelectionBar: View {
    let selected: SelectedCells
    var isDisabled = false
    let start: (BatchTarget) -> Void
    /// 옮길 폴더는 시트에서 고르기 때문에 아직 할 일이 정해지지 않았다.
    let move: ([Photo]) -> Void

    private static let spacing: CGFloat = 6

    var body: some View {
        let isEmpty = selected.cells.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            Text(selected.summary)
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.white)
            HStack(spacing: Self.spacing) {
                button("이동", spokenTitle: "고른 사진 이동", prominence: .accentOnInk) { move(selected.photos) }
                    .disabled(isEmpty || isDisabled)
                // 태그는 #6의 다음 작업, 내보내기는 #7에서 연결한다.
                button("태그") {}
                    .disabled(true)
                button("★", spokenTitle: "고른 사진 즐겨찾기", font: Theme.Fonts.body) { start(.favorites(of: selected.photos)) }
                    .disabled(isEmpty || isDisabled)
                button("내보내기") {}
                    .disabled(true)
                button("삭제", spokenTitle: "고른 사진 삭제", prominence: .onInk(Theme.Colors.redOnInk)) {
                    start(BatchTarget(action: .trash, photos: selected.photos))
                }
                .disabled(isEmpty || isDisabled)
            }
        }
        // 다섯 칸의 폭이 정해져 있어, 이보다 키우면 "내보내기"를 읽을 수 없을 만큼 줄여야 한다.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.ink, ignoresSafeAreaEdges: .bottom)
    }

    private func button(
        _ title: String, spokenTitle: String? = nil, font: Font = Theme.Fonts.label,
        prominence: OutlineButtonStyle.Prominence = .onInk(Theme.Colors.white), action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(spokenTitle ?? title)
        }
        .buttonStyle(OutlineButtonStyle(
            height: Theme.Spacing.minTouchTarget, horizontalPadding: 2, prominence: prominence, typeface: .body(font)
        ))
    }
}
