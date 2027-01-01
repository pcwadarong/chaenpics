import SwiftUI

/// 편집 화면의 "조정" 도구. 사진 앱의 조정처럼 위에 고른 항목의 눈금자, 아래에 항목 아이콘 줄을 둔다.
/// 아이콘 둘레의 호가 그 항목의 값(시계 방향이 +)이고, 고른 항목에 값이 있으면 아이콘 대신 숫자가 보인다.
struct ColorTools: View {
    let session: PhotoEditSession
    @Binding var selected: PhotoColor.Item

    var body: some View {
        VStack(spacing: 8) {
            let value = session.colorValue(selected)
            EditRuler(
                value: Double(value), scale: .color, text: "\(selected.title) \(value)", label: selected.title
            ) { session.setColor(selected, Int($0)) }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            HStack(spacing: 0) {
                ForEach(PhotoColor.Item.allCases, id: \.self) { item in
                    ItemButton(item: item, value: session.colorValue(item), isSelected: item == selected) { selected = item }
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
    }

    private struct ItemButton: View {
        let item: PhotoColor.Item
        let value: Int
        let isSelected: Bool
        let select: () -> Void

        var body: some View {
            Button(action: select) {
                ZStack {
                    Circle()
                        .stroke(.white.opacity(isSelected ? 0.9 : 0.3), lineWidth: 1)
                    if value != 0 {
                        // 12시에서 시작해 +는 시계 방향, -는 반시계 방향으로 값만큼 돈다.
                        Circle()
                            .trim(from: 0, to: Double(abs(value)) / 100)
                            .stroke(Theme.Colors.Fixed.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .scaleEffect(x: value < 0 ? -1 : 1)
                    }
                    if isSelected, value != 0 {
                        Text("\(value)")
                            .font(Theme.Fonts.meta(.small))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: 17))
                    }
                }
                .foregroundStyle(isSelected ? .white : .white.opacity(0.7))
                .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title)
            .accessibilityValue("\(value)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}
