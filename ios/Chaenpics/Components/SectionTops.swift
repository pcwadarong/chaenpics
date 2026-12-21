import SwiftUI

/// 날짜마다 그리드 안에서의 위 끝. 칸 수와 머리글 높이로 계산해서, 그리지 않은 날짜도 높이를 어림하지 않는다.
/// 날짜 사이와 머리글 아래는 그리드 간격만큼 띄운다.
struct SectionTops {
    /// `tops[i]`는 i번째 날짜의 위 끝이고, 마지막 값은 전체 높이에 간격 하나를 더한 값이다.
    private var tops: [CGFloat] = []
    /// 날짜마다 첫 줄의 위 끝.
    private var rowTops: [CGFloat] = []
    private var indices: [PhotoGridSection.ID: Int] = [:]
    private let rowStride: CGFloat
    private static let spacing = Theme.Spacing.photoGrid

    init(sections: [PhotoGridSection], gridWidth: CGFloat, headerHeights: HeaderHeights) {
        rowStride = PhotoGrid.cellHeight(gridWidth: gridWidth) + Self.spacing
        var y: CGFloat = 0
        for (index, section) in sections.enumerated() {
            indices[section.id] = index
            tops.append(y)
            if let header = section.header { y += headerHeights.height(of: header) + Self.spacing }
            rowTops.append(y)
            let rowCount = Self.rowCount(of: section)
            // 칸이 없어도 날짜 사이의 간격은 남는다.
            y += rowCount > 0 ? CGFloat(rowCount) * rowStride : Self.spacing
        }
        tops.append(y)
    }

    func top(of index: Int) -> CGFloat { tops[index] }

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
        let rowCount = Self.rowCount(of: section)
        // 범위나 자리가 무한대이거나 아주 커도 Int로 바꾸다 죽지 않게, 줄 수 안으로 먼저 줄인다.
        func row(_ y: CGFloat, _ rule: FloatingPointRoundingRule) -> Int {
            let row = ((y - rowTops[index]) / rowStride).rounded(rule)
            return row.isNaN ? 0 : Int(min(CGFloat(rowCount), max(0, row)))
        }
        let firstRow = row(range.lowerBound, .down)
        let endRow = max(firstRow, row(range.upperBound, .up))
        let first = firstRow * PhotoGrid.columnCount
        return first..<max(first, min(section.cells.count, endRow * PhotoGrid.columnCount))
    }

    private static func rowCount(of section: PhotoGridSection) -> Int {
        (section.cells.count + PhotoGrid.columnCount - 1) / PhotoGrid.columnCount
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

/// 칸을 그려 둘 그리드 안의 높이 범위. 보이는 영역에서 위아래로 화면 하나씩 더 잡는다.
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

    /// 보이는 영역이 범위의 끝에서 화면 반 개 안쪽으로 들어오면 범위를 다시 잡는다.
    /// 스크롤할 때마다 바꾸면 그때마다 그리드를 다시 그린다.
    @MainActor
    init(keeping current: BuiltRange?, around viewport: VisibleSections.Viewport, in visible: VisibleSections) {
        let top = -viewport.gridTop
        let bottom = top + viewport.height
        if let current {
            let shift = current.anchor.flatMap { anchor in visible.shownFrame(of: anchor.id).map { $0.minY - anchor.top } } ?? 0
            let range = current.shifted(by: shift)
            if range.lowerBound <= top - viewport.height / 2, range.upperBound >= bottom + viewport.height / 2 {
                self = current
                if anchor == nil { anchor = visible.shownSection(near: top).map { Anchor(id: $0.id, top: $0.frame.minY) } }
                return
            }
        }
        range = (top - viewport.height)...(bottom + viewport.height)
        anchor = visible.shownSection(near: top).map { Anchor(id: $0.id, top: $0.frame.minY) }
    }

    /// 보이는 영역에서 새로 잡는다. 기준 날짜는 보이는 영역 맨 위의 날짜다.
    /// 날짜들이 방금 바뀌어 적어 둔 자리(`VisibleSections.frames`)는 아직 예전 것이라, 바뀐 `sections`로 계산한 위 끝을 쓴다.
    /// 기준 날짜가 없으면 스크롤하기 전에 온 편집에서 범위가 보던 날짜를 따라가지 못해 화면이 빈다.
    init(around viewport: VisibleSections.Viewport, sections: [PhotoGridSection], tops: SectionTops) {
        let top = -viewport.gridTop
        range = (top - viewport.height)...(top + 2 * viewport.height)
        anchor = tops.indices(overlapping: top...(top + viewport.height)).first.map {
            Anchor(id: sections[$0].id, top: tops.top(of: $0))
        }
    }

    private func shifted(by shift: CGFloat) -> ClosedRange<CGFloat> {
        (range.lowerBound + shift)...(range.upperBound + shift)
    }
}
