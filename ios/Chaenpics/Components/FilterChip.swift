import SwiftUI

/// 사진을 거르거나, 태그를 붙이고 떼거나, 여럿 중 하나를 고르는 칩. "전체"는 늘 잉크 바탕(`primary`), 고른 칩은 메인 색 바탕(`selected`)이다.
struct FilterChip: View {
    let title: String
    var spokenTitle: String?
    let prominence: OutlineButtonStyle.Prominence
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .accessibilityLabel(spokenTitle ?? title)
                // 한 글자 칩도 터치 영역과 눈에 보이는 폭이 같아야 칩 사이 간격이 고르다.
                .frame(minWidth: Theme.Spacing.minTouchTarget - (Self.horizontalPadding + outline) * 2)
        }
        .buttonStyle(OutlineButtonStyle(
            height: 32,
            horizontalPadding: Self.horizontalPadding,
            prominence: prominence,
            typeface: .body(Theme.Fonts.caption)
        ))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// `primary`에는 외곽선이 없다.
    private var outline: CGFloat { prominence == .primary ? 0 : Theme.Shape.outline }

    private static let horizontalPadding: CGFloat = 10
}
