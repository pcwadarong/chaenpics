import SwiftUI

/// 칸 오른쪽 위의 네모. 고르면 메인 색 바탕에 체크가 들어간다. 정리 화면은 고르기 전에도 빈 네모를 두고,
/// 사진 그리드는 고른 칸에만 둔다.
struct CheckBox: View {
    let isOn: Bool

    @ScaledMetric private var size: CGFloat

    /// `size`는 기본 글자 크기에서의 변 길이. 낮은 칸(날짜별 달력의 그날 사진, 44pt)은 사진을 덜 가리게 줄인다.
    init(isOn: Bool, size: CGFloat = 24) {
        self.isOn = isOn
        _size = ScaledMetric(wrappedValue: size, relativeTo: .caption)
    }

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.55, weight: .bold))
            .foregroundStyle(Theme.Colors.Fixed.ink)
            .opacity(isOn ? 1 : 0)
            .frame(width: size, height: size)
            .background(isOn ? Theme.Colors.Fixed.accent : Theme.Colors.Fixed.white.opacity(0.85))
            .overlay { Rectangle().strokeBorder(Theme.Colors.Fixed.ink, lineWidth: Theme.Shape.outline) }
    }
}

/// 고른 칸의 테두리. 밝은 사진에서도 보이게 메인 색 안쪽에 잉크 선을 더한다.
struct PickedCellRing: View {
    var body: some View {
        Rectangle()
            .strokeBorder(Theme.Colors.Fixed.accent, lineWidth: 3)
            .overlay { Rectangle().inset(by: 3).strokeBorder(Theme.Colors.Fixed.ink, lineWidth: Theme.Shape.outline) }
            .allowsHitTesting(false)
    }
}
