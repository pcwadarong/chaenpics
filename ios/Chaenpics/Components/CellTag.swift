import SwiftUI

/// 사진 칸 왼쪽 위의 mint 이름표. 정리의 "남김", 날짜 맞추기의 "기준"처럼 그 칸이 맡은 자리를 말한다.
/// 오른쪽 위의 고른 체크와 갈리게 글자로 쓰고, 밝은 사진 위에서도 보이게 진한 외곽선을 둔다(`docs/DESIGN.md` "테두리").
struct CellTag: View {
    let text: String

    /// 칸의 크기는 그대로라 표시도 그만큼만 커진다.
    private static let typeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        Text(text)
            .font(Theme.Fonts.caption.weight(.bold))
            .foregroundStyle(Theme.Colors.Fixed.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.Colors.Fixed.accent)
            .overlay { Rectangle().strokeBorder(Theme.Colors.Fixed.ink, lineWidth: Theme.Shape.outline) }
            .padding(6)
            .dynamicTypeSize(Self.typeSizes)
            .allowsHitTesting(false)
    }
}
