import SwiftUI

/// 사진 위에 얹는 잉크 바탕의 작은 글. 동영상 길이, 묶음의 장 수.
struct MetaBadge: View {
    let text: String

    var body: some View {
        Text(text)
            .centeredMetaFont(.small)
            .foregroundStyle(Theme.Colors.Fixed.white)
            .lineLimit(1)
            // 좁은 칸에서 "1:02:03"이 별과 나란히 놓이면 글자를 크게 했을 때 자리가 모자란다. 길이를 자르지 않고 조금 줄인다.
            .shrinksToMinimum(from: .small)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.Colors.Fixed.ink)
    }
}
