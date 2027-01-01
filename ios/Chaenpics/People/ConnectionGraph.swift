import SwiftUI

/// 가운데 상자와 이웃 상자를 선으로 잇는다. 함께 나온 사진이 많을수록 선이 굵다.
struct ConnectionGraph: View {
    let connections: Connections
    let selected: Connection?
    let select: (Connection) -> Void
    let moveToCenter: (Connection) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// 줄 사이. 상자 높이(44pt)에 위아래 상자가 닿지 않을 틈을 더했다. 글자가 커져 상자가 높아지면 같이 벌어진다.
    @ScaledMetric(relativeTo: .footnote) private var rowStep: CGFloat = 58

    /// 이웃 자리. 줄은 가운데 줄이 0이고 위가 음수다. 바깥 자리는 화면 끝에 붙고, 안쪽 자리(맨 위와 맨 아래 줄)는 가운데 둘레에 놓여
    /// 선이 다른 상자 밑을 지나지 않는다. 많이 나온 이웃부터 이 순서로 채워, 이웃이 적어도 가운데를 두고 고르게 놓인다.
    private static let slots: [(row: Int, isLeading: Bool, isOuter: Bool)] = [
        (0, true, true), (0, false, true), (-2, true, false), (2, false, false), (-2, false, false),
        (2, true, false), (-1, true, true), (1, false, true), (-1, false, true), (1, true, true),
    ]
    private static let centerWidth: CGFloat = 96

    /// 그릴 이웃. 고른 이웃은 그 사진을 모두 지우는 동안 0장이 되어 목록에서 빠져도 남겨, 다시 눌러 풀 수 있다.
    private var neighbors: [Connection] {
        guard let selected, !connections.neighbors.contains(where: { $0.id == selected.id }) else { return connections.neighbors }
        return Array(connections.neighbors.prefix(Self.slots.count - 1)) + [selected]
    }

    var body: some View {
        let neighbors = neighbors
        if neighbors.isEmpty {
            centerBox.frame(maxWidth: .infinity, minHeight: 90)
        } else if dynamicTypeSize.isAccessibilitySize {
            // 글자가 크면 상자끼리 겹쳐서 한 줄씩 놓는다.
            VStack(alignment: .leading, spacing: 8) {
                centerBox
                ForEach(neighbors, content: neighborBox)
            }
        } else {
            let placed = Array(zip(neighbors, Self.slots))
            // 쓰는 줄만큼만 높다. 이웃이 둘이면 가운데 한 줄이다.
            let rows = placed.map(\.1.row) + [0]
            let top = rows.min() ?? 0
            GeometryReader { graph(placed, width: $0.size.width, middleY: CGFloat(-top) * rowStep + rowStep / 2) }
                .frame(height: CGFloat((rows.max() ?? 0) - top + 1) * rowStep)
        }
    }

    private func graph(
        _ placed: [(Connection, (row: Int, isLeading: Bool, isOuter: Bool))], width: CGFloat, middleY: CGFloat
    ) -> some View {
        let middle = CGPoint(x: width / 2, y: middleY)
        // 가운데 줄의 이웃이 가운데 상자에 닿지 않는 폭.
        let boxWidth = min(120, (width - Self.centerWidth) / 2 - 10)
        let point = { (slot: (row: Int, isLeading: Bool, isOuter: Bool)) -> CGPoint in
            let offset = slot.isOuter ? width / 2 - boxWidth / 2 : boxWidth / 2 + 6
            return CGPoint(x: middle.x + (slot.isLeading ? -offset : offset), y: middle.y + CGFloat(slot.row) * rowStep)
        }

        return ZStack {
            ForEach(placed, id: \.0.id) { neighbor, slot in
                Path {
                    $0.move(to: middle)
                    $0.addLine(to: point(slot))
                }
                .stroke(Theme.Colors.ink, lineWidth: connections.lineWidth(to: neighbor))
            }
            .accessibilityHidden(true)
            centerBox
                .frame(width: Self.centerWidth)
                .position(middle)
            ForEach(placed, id: \.0.id) { neighbor, slot in
                neighborBox(neighbor)
                    .frame(width: boxWidth, alignment: slot.isOuter ? (slot.isLeading ? .leading : .trailing) : .center)
                    .position(point(slot))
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
            neighbor: neighbor, isSelected: neighbor.id == selected?.id, select: { select(neighbor) },
            moveToCenter: { moveToCenter(neighbor) }
        )
    }
}

extension Connections {
    /// 시안의 1pt에서 3pt 사이. 가장 많이 함께 나온 이웃이 3pt다.
    /// 0장으로 남겨 둔 고른 이웃(`ConnectionGraph.neighbors`)은 가장 가는 1pt다.
    func lineWidth(to neighbor: Connection) -> CGFloat {
        let most = max(neighbors.map(\.photoCount).max() ?? 0, neighbor.photoCount)
        return most == 0 ? 1 : 1 + 2 * CGFloat(neighbor.photoCount) / CGFloat(most)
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

    private var box: some View {
        BoxLabel(
            name: neighbor.name, nameFont: Theme.Fonts.label.weight(.medium), count: neighbor.countLabel,
            countColor: isSelected ? Theme.Colors.ink : Theme.Colors.pencil, minWidth: 80
        )
        // 외곽선이 높이를 더하지 않게 안쪽으로 넣는다.
        .padding(-Theme.Shape.outline)
        .outlined(fill: isSelected ? Theme.Colors.accent : Theme.Colors.surface)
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
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .frame(minWidth: minWidth, minHeight: Theme.Spacing.minTouchTarget)
    }
}
