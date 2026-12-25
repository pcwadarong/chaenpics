import SwiftUI

/// 가운데 상자와 이웃 상자를 선으로 잇는다. 함께 나온 사진이 많을수록 선이 굵다.
struct ConnectionGraph: View {
    let connections: Connections
    let selected: Connection?
    let select: (Connection) -> Void
    let moveToCenter: (Connection) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// 시안의 이웃 자리 여섯 개. 가로는 가까운 쪽 화면 끝에서 잰 거리다. 많이 나온 이웃부터 놓는다.
    private static let slots: [(inset: CGFloat, isLeading: Bool, y: CGFloat)] = [
        (62, true, 42), (60, false, 42), (48, true, 145), (48, false, 145), (80, true, 248), (70, false, 248),
    ]
    private static let height: CGFloat = 290
    private static let middleY: CGFloat = 145
    private static let centerWidth: CGFloat = 96

    var body: some View {
        if connections.neighbors.isEmpty {
            centerBox.frame(maxWidth: .infinity, minHeight: 90)
        } else if dynamicTypeSize.isAccessibilitySize {
            // 글자가 크면 상자끼리 겹쳐서 한 줄씩 놓는다.
            VStack(alignment: .leading, spacing: 8) {
                centerBox
                ForEach(connections.neighbors, content: neighborBox)
            }
        } else {
            GeometryReader { graph(width: $0.size.width) }
                .frame(height: Self.height)
        }
    }

    private func graph(width: CGFloat) -> some View {
        let middle = CGPoint(x: width / 2, y: Self.middleY)
        // 가운데 줄의 이웃이 가운데 상자에 닿지 않는 폭.
        let maxWidth = min(120, (width - Self.centerWidth) / 2 - 10)
        let placed = Array(zip(connections.neighbors, Self.slots))

        return ZStack {
            ForEach(placed, id: \.0.id) { neighbor, slot in
                Path {
                    $0.move(to: middle)
                    $0.addLine(to: CGPoint(x: slot.isLeading ? slot.inset : width - slot.inset, y: slot.y))
                }
                .stroke(Theme.Colors.ink, lineWidth: connections.lineWidth(to: neighbor))
            }
            .accessibilityHidden(true)
            centerBox
                .frame(width: Self.centerWidth)
                .position(middle)
            ForEach(placed, id: \.0.id) { neighbor, slot in
                let isMiddleRow = slot.y == Self.middleY
                let inset = isMiddleRow ? maxWidth / 2 : max(slot.inset, maxWidth / 2)
                neighborBox(neighbor)
                    .frame(width: maxWidth, alignment: isMiddleRow ? (slot.isLeading ? .leading : .trailing) : .center)
                    .position(x: slot.isLeading ? inset : width - inset, y: slot.y)
            }
        }
    }

    private var centerBox: some View {
        BoxLabel(
            name: connections.center.name, nameFont: Theme.Fonts.body.weight(.bold),
            count: connections.center.photoCount.countText, countColor: Theme.Colors.ink, minWidth: Self.centerWidth
        )
        .background(Theme.Colors.accent)
        .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: 2) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("가운데 \(connections.center.name), \(connections.center.photoCount.photoCountText)")
    }

    private func neighborBox(_ neighbor: Connection) -> some View {
        NeighborBox(
            neighbor: neighbor, isSelected: neighbor == selected, select: { select(neighbor) },
            moveToCenter: { moveToCenter(neighbor) }
        )
    }
}

extension Connections {
    /// 시안의 1pt에서 3pt 사이. 가장 많이 함께 나온 이웃이 3pt다.
    func lineWidth(to neighbor: Connection) -> CGFloat {
        1 + 2 * CGFloat(neighbor.photoCount) / CGFloat(neighbors.map(\.photoCount).max() ?? neighbor.photoCount)
    }
}

/// 누르면 고르고, 길게 누르면 가운데로 옮긴다. `Button`은 길게 눌렀다 떼도 누른 것으로 쳐서 쓰지 않는다.
private struct NeighborBox: View {
    let neighbor: Connection
    let isSelected: Bool
    let select: () -> Void
    let moveToCenter: () -> Void

    @State private var isPressed = false

    var body: some View {
        box
            .opacity(isPressed ? 0.6 : 1)
            .contentShape(.rect)
            .onTapGesture(perform: select)
            .onLongPressGesture(perform: moveToCenter) { isPressed = $0 }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(neighbor.spokenSummary)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, select)
            .accessibilityAction(named: "가운데로 옮기기", moveToCenter)
    }

    @ViewBuilder
    private var box: some View {
        let fill = isSelected ? Theme.Colors.accent : Theme.Colors.white
        let label = BoxLabel(
            name: neighbor.name, nameFont: Theme.Fonts.label.weight(.medium), count: neighbor.countLabel,
            countColor: isSelected ? Theme.Colors.ink : Theme.Colors.pencil, minWidth: 80
        )
        // 외곽선이 높이를 더하지 않게 안쪽으로 넣는다.
        .padding(-Theme.Shape.outline)
        // 필름 롤은 폴더처럼 자리가 있는 것이 아니라 사진 정보라서 시안이 점선으로 구분한다.
        if case .roll = neighbor.node {
            label.dashedOutline(Theme.Colors.ink).background(fill)
        } else {
            label.outlined(fill: fill)
        }
    }
}

private struct BoxLabel: View {
    let name: String
    let nameFont: Font
    let count: String
    let countColor: Color
    let minWidth: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            Text(name)
                .font(nameFont)
                .foregroundStyle(Theme.Colors.ink)
                .shrinksToMinimum(from: .footnote)
            Text(count)
                .font(Theme.Fonts.meta(.small))
                .foregroundStyle(countColor)
        }
        .lineLimit(1)
        // "2026.10 제주 / 1일차"와 "2일차"는 뒤를 자르면 같은 글이 된다.
        .truncationMode(.head)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(minWidth: minWidth, minHeight: Theme.Spacing.minTouchTarget)
    }
}
