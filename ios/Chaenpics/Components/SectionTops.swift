import SwiftUI

/// 날짜마다 그리드 안에서의 위 끝. 칸 수와 머리글 높이로 계산해서, 그리지 않은 날짜도 높이를 어림하지 않는다.
/// 날짜 사이와 머리글 아래는 그리드 간격만큼 띄운다.
struct SectionTops {
    /// `tops[i]`는 i번째 날짜의 위 끝이고, 마지막 값은 전체 높이에 간격 하나를 더한 값이다.
    private var tops: [CGFloat] = []
    /// 날짜마다 첫 줄의 위 끝.
    private var rowTops: [CGFloat] = []
    private var indices: [PhotoGridSection.ID: Int] = [:]
    private var cellCounts: [Int] = []
    /// 한 줄의 칸 수.
    let columns: Int
    let cellSize: CGSize
    private let rowStride: CGFloat
    private static let spacing = Theme.Spacing.photoGrid

    init(sections: [PhotoGridSection], gridWidth: CGFloat, columns: Int, headerHeights: HeaderHeights) {
        self.columns = max(1, columns)
        cellSize = PhotoGrid.cellSize(gridWidth: gridWidth, columns: self.columns)
        rowStride = cellSize.height + Self.spacing
        cellCounts.reserveCapacity(sections.count)
        var y: CGFloat = 0
        for (index, section) in sections.enumerated() {
            indices[section.id] = index
            tops.append(y)
            if let header = section.header { y += headerHeights.height(of: header) + Self.spacing }
            rowTops.append(y)
            cellCounts.append(section.cells.count)
            let rowCount = rowCount(of: section)
            // 칸이 없어도 날짜 사이의 간격은 남는다.
            y += rowCount > 0 ? CGFloat(rowCount) * rowStride : Self.spacing
        }
        tops.append(y)
    }

    func top(of index: Int) -> CGFloat { tops[index] }

    /// 그리드 전체의 높이.
    var height: CGFloat { max(0, tops[tops.count - 1] - Self.spacing) }

    func top(of id: PhotoGridSection.ID) -> CGFloat? { indices[id].map { tops[$0] } }

    /// `shown` 아래로 남은 높이. 아무것도 그리지 않으면 `shown`의 시작부터 끝까지다.
    func height(below shown: Range<Int>) -> CGFloat {
        let end = tops[tops.count - 1]
        return shown.isEmpty ? max(0, end - Self.spacing - tops[shown.lowerBound]) : end - tops[shown.upperBound]
    }

    /// `range`에 조금이라도 걸치는 날짜.
    func indices(overlapping range: ClosedRange<CGFloat>) -> Range<Int> {
        let count = tops.count - 1
        // 날짜의 아래 끝은 다음 날짜의 위 끝에서 간격을 뺀 자리다.
        let first = partition(count) { tops[$0 + 1] - Self.spacing > range.lowerBound }
        let end = partition(count) { tops[$0] >= range.upperBound }
        return first..<max(first, end)
    }

    /// `section`에서 `range`에 걸치는 줄의 칸.
    func cells(of section: PhotoGridSection, overlapping range: ClosedRange<CGFloat>) -> Range<Int> {
        guard let index = indices[section.id], rowStride > 0 else { return 0..<0 }
        let rowCount = rowCount(of: section)
        // 범위나 자리가 무한대이거나 아주 커도 Int로 바꾸다 죽지 않게, 줄 수 안으로 먼저 줄인다.
        func row(_ y: CGFloat, _ rule: FloatingPointRoundingRule) -> Int {
            let row = ((y - rowTops[index]) / rowStride).rounded(rule)
            return row.isNaN ? 0 : Int(min(CGFloat(rowCount), max(0, row)))
        }
        let firstRow = row(range.lowerBound, .down)
        let endRow = max(firstRow, row(range.upperBound, .up))
        let first = firstRow * columns
        return first..<max(first, min(section.cells.count, endRow * columns))
    }

    /// `section`번째 날짜의 `cell`번째 칸이 그리드 안에서 놓이는 자리.
    func frame(ofCell cell: Int, inSection section: Int) -> CGRect {
        let (row, column) = cell.quotientAndRemainder(dividingBy: columns)
        return CGRect(
            origin: CGPoint(x: CGFloat(column) * (cellSize.width + Self.spacing), y: rowTops[section] + CGFloat(row) * rowStride),
            size: cellSize
        )
    }

    /// `point`에 있거나 가장 가까운 칸. 머리글이나 날짜 사이면 그 아래 날짜의 첫 칸, 줄 끝의 빈자리면 그 줄의 마지막 칸이다.
    func nearestCell(to point: CGPoint, in sections: [PhotoGridSection]) -> (section: Int, cell: Int)? {
        guard !sections.isEmpty, sections.count == cellCounts.count, rowStride > 0 else { return nil }
        // 위 끝이 point보다 위인 마지막 날짜. 칸이 없는 날짜는 건너뛰고 아래로 간다.
        let below = partition(sections.count) { tops[$0] > point.y }
        // 스크롤마다 불려서 날짜 수만큼 배열을 만들지 않는다.
        let start = max(0, below - 1)
        let hasCells = { (index: Int) in cellCounts[index] > 0 }
        guard let section = (start..<sections.count).first(where: hasCells) ?? (0..<start).reversed().first(where: hasCells)
        else { return nil }
        let count = cellCounts[section]
        let rawRow = ((point.y - rowTops[section]) / rowStride).rounded(.down)
        let row = rawRow.isNaN ? 0 : Int(min(CGFloat((count - 1) / columns), max(0, rawRow)))
        let rawColumn = (point.x / (cellSize.width + Self.spacing)).rounded(.down)
        let column = rawColumn.isNaN ? 0 : Int(min(CGFloat(columns - 1), max(0, rawColumn)))
        return (section, min(count - 1, row * columns + column))
    }

    private func rowCount(of section: PhotoGridSection) -> Int {
        (section.cells.count + columns - 1) / columns
    }

    /// `0..<count`에서 `isAfter`가 처음 참이 되는 자리. 앞쪽은 모두 거짓, 뒤쪽은 모두 참이어야 한다.
    private func partition(_ count: Int, _ isAfter: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if isAfter(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

/// 머리글의 높이. 아주 큰 글자에서는 장소를 다음 줄에 써서, 장소가 있는 머리글이 더 높다. 재기 전에는 nil이다.
struct HeaderHeights: Equatable {
    var day: CGFloat?
    var dayAndPlaces: CGFloat?

    var isMeasured: Bool { day != nil && dayAndPlaces != nil }

    /// 재기 전이거나 잰 값이 이상하면 0으로 센다.
    func height(of header: PhotoGridSection.Header) -> CGFloat {
        let height = (header.places.isEmpty ? day : dayAndPlaces) ?? 0
        return height.isFinite && height >= 0 ? height : 0
    }
}

/// 칸을 그려 둘 그리드 안의 높이 범위. 보이는 영역에서 위아래로 조금 더 잡는다.
struct BuiltRange: Equatable {
    struct Anchor: Equatable {
        let id: PhotoGridSection.ID
        let top: CGFloat
    }

    let range: ClosedRange<CGFloat>
    /// 범위를 잡을 때 보이던 날짜와 그 위 끝. 사진을 바꿔 위쪽 날짜의 줄 수가 달라지면 이 날짜를 따라 범위를 옮긴다.
    /// 그래야 보던 날짜가 그려진 채로 남아 `scrollTo`가 찾을 수 있다.
    private(set) var anchor: Anchor?

    func resolved(in tops: SectionTops) -> ClosedRange<CGFloat> {
        shifted(by: anchor.flatMap { anchor in tops.top(of: anchor.id).map { $0 - anchor.top } } ?? 0)
    }

    /// 보이는 영역 위아래로 화면 `margin`개만큼 그려 둔다(`GridColumns.buildMargin`). 남은 여유가 `margin - step`보다 줄면
    /// 그쪽으로 `step`만큼 늘리고 반대쪽의 `margin` 밖은 놓는다. 보이는 영역이 범위를 벗어났으면 그곳까지는 바로 늘린다.
    /// 스크롤할 때마다 바꾸면 그때마다 그리드를 다시 그리고, 한 번에 많이 늘리면 칸을 한꺼번에 만들며 끊긴다.
    /// 한 줄에 열 장이면 화면 하나에 칸이 200개가 넘어 조금씩 늘린다.
    @MainActor
    init(keeping current: BuiltRange?, around viewport: VisibleSections.Viewport, in visible: VisibleSections) {
        let top = -viewport.gridTop
        let bottom = top + viewport.height
        let (margin, step) = GridColumns.buildMargin(visible.columns).scaled(by: viewport.height)
        let near = visible.shownSection(near: top).map { Anchor(id: $0.id, top: $0.frame.minY) }
        guard let current else {
            range = (top - margin)...(bottom + margin)
            anchor = near
            return
        }
        let shift = current.anchor.flatMap { anchor in visible.shownFrame(of: anchor.id).map { $0.minY - anchor.top } } ?? 0
        let shifted = current.shifted(by: shift)
        let keepsAbove = shifted.lowerBound <= top - (margin - step)
        let keepsBelow = shifted.upperBound >= bottom + (margin - step)
        if keepsAbove, keepsBelow {
            self = current
            if anchor == nil { anchor = near }
            return
        }
        let lower = keepsAbove
            ? max(shifted.lowerBound, top - margin)
            : max(top - margin, min(shifted.lowerBound, top) - step)
        let upper = keepsBelow
            ? min(shifted.upperBound, bottom + margin)
            : min(bottom + margin, max(shifted.upperBound, bottom) + step)
        range = lower...max(lower, upper)
        anchor = near
    }

    /// 보이는 영역에서 새로 잡는다. 기준 날짜는 보이는 영역 맨 위의 날짜다.
    /// 날짜들이 방금 바뀌어 적어 둔 자리(`VisibleSections.frames`)는 아직 예전 것이라, 바뀐 `sections`로 계산한 위 끝을 쓴다.
    /// 기준 날짜가 없으면 스크롤하기 전에 온 편집에서 범위가 보던 날짜를 따라가지 못해 화면이 빈다.
    /// 칸이 많은 작은 단계는 보이는 곳 근처만 잡고, 나머지는 스크롤하며 조금씩 늘린다.
    init(around viewport: VisibleSections.Viewport, sections: [PhotoGridSection], tops: SectionTops) {
        let top = -viewport.gridTop
        let (margin, step) = GridColumns.buildMargin(tops.columns).scaled(by: viewport.height)
        let extra = GridColumns.isCompact(tops.columns) ? step : margin
        range = (top - extra)...(top + viewport.height + extra)
        anchor = tops.indices(overlapping: top...(top + viewport.height)).first.map {
            Anchor(id: sections[$0].id, top: tops.top(of: $0))
        }
    }

    private func shifted(by shift: CGFloat) -> ClosedRange<CGFloat> {
        (range.lowerBound + shift)...(range.upperBound + shift)
    }
}
