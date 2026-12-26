import SwiftUI

/// 그리드에서 지금 보이는 날짜의 자리. 사진의 날짜를 바꿔 위쪽 줄 수가 달라져도 보던 줄이 밀리지 않게 하는 데 쓴다.
/// 스크롤할 때마다 바뀌는 값이라, 화면을 다시 그리지 않도록 관찰하지 않는다.
/// 칸마다 자리를 적으면 20,000장에서 거르기를 풀 때 화면이 0.2초 넘게 멈춰, 날짜의 자리만 적고 줄은 계산한다.
@MainActor
final class VisibleSections {
    struct Viewport: Equatable {
        /// 보이는 영역의 위 끝에서 잰 그리드의 위 끝. 아래로 스크롤하면 음수다.
        var gridTop: CGFloat = 0
        var height: CGFloat = 0
    }

    struct Place: Equatable {
        let id: PhotoGridSection.ID
        let anchor: UnitPoint
    }

    /// 그리드 안에서 날짜 하나가 머리글까지 차지하는 자리.
    var frames: [PhotoGridSection.ID: CGRect] = [:]
    var viewport = Viewport()
    /// 지금 그리드 한 줄의 칸 수.
    var columns = GridColumns.standard
    /// 스크롤해서 나간 날짜의 마지막 자리. 돌아온 자리가 그대로면 `onGeometryChange`가 다시 불리지 않아 여기서 되살린다.
    private var scrolledOutFrames: [PhotoGridSection.ID: CGRect] = [:]
    private var shownIds: Set<PhotoGridSection.ID> = []

    func appeared(_ id: PhotoGridSection.ID) {
        shownIds.insert(id)
        // 자리가 달라졌으면 새 자리가 먼저 와 있을 수 있다.
        if let frame = scrolledOutFrames.removeValue(forKey: id), frames[id] == nil { frames[id] = frame }
    }

    /// 다른 화면에 가려질 때도 사라졌다고 불리므로, 스크롤해서 나간 날짜의 자리만 치운다.
    func disappeared(_ id: PhotoGridSection.ID) {
        shownIds.remove(id)
        guard let frame = frames[id], top(of: frame) + frame.height <= 0 || top(of: frame) >= viewport.height else { return }
        scrolledOutFrames[id] = frames.removeValue(forKey: id)
    }

    /// 지금 떠 있는 날짜의 자리.
    func shownFrame(of id: PhotoGridSection.ID) -> CGRect? {
        shownIds.contains(id) ? frames[id] : nil
    }

    /// 지금 떠 있는 날짜 가운데 그리드 안의 높이 `y`에 가장 가까운 날짜.
    func shownSection(near y: CGFloat) -> (id: PhotoGridSection.ID, frame: CGRect)? {
        shownIds.compactMap { id in frames[id].map { (id: id, frame: $0) } }
            .min { distance($0.frame, y) < distance($1.frame, y) }
    }

    private func distance(_ frame: CGRect, _ y: CGFloat) -> CGFloat {
        frame.minY > y ? frame.minY - y : max(0, y - frame.maxY)
    }

    /// 바뀐 뒤에 어느 날짜를 어디에 맞추면 보던 자리가 그대로인지. 온전히 보이던 맨 위의 줄이 있는 날짜를 쓴다.
    /// 그 날짜의 자리가 그대로면 `nil`이다. 맞출 것이 없는데 스크롤하면 사진이 많은 폴더에서 화면이 멈춘다.
    func place(from before: [PhotoGridSection], to after: [PhotoGridSection]) -> Place? {
        let slotsBefore = slots(in: before)
        let slotsAfter = slots(in: after)
        let visible = slotsBefore.compactMap { id, slot -> (id: PhotoGridSection.ID, rowTop: CGFloat)? in
            guard let frame = frames[id], let slotAfter = slotsAfter[id],
                  let row = firstVisibleRow(in: frame, rowCount: slot.rowCount), row.index < slotAfter.rowCount
            else { return nil }
            return (id, row.top)
        }
        guard let id = visible.min(by: { $0.rowTop < $1.rowTop })?.id,
              let slotBefore = slotsBefore[id], let slotAfter = slotsAfter[id], let frame = frames[id],
              slotBefore.above != slotAfter.above
        else { return nil }

        let addedRows = CGFloat(slotAfter.rowCount - slotBefore.rowCount)
        let height = frame.height + addedRows * rowStride(in: frame)
        // scrollTo는 날짜와 화면에서 같은 비율의 자리를 맞춘다. 날짜의 위 끝이 지금 자리에 오는 비율을 거꾸로 구한다.
        let room = viewport.height - height
        return Place(id: id, anchor: UnitPoint(x: 0, y: top(of: frame) / (abs(room) < 1 ? 1 : room)))
    }

    /// `point`에 놓인 칸. 그리드의 왼쪽 위가 원점이다. 머리글이나 빈자리면 nil이다.
    /// 거르기로 사라진 날짜는 예전 자리가 남아 있어, 지금 떠 있는 날짜만 본다.
    func cell(at point: CGPoint, in sections: [PhotoGridSection]) -> PhotoGridCell? {
        for section in sections {
            guard shownIds.contains(section.id), let frame = frames[section.id], frame.contains(point) else { continue }
            let y = point.y - firstRowTop(in: frame, rowCount: rowCount(of: section))
            guard y >= 0 else { return nil }
            let column = Int((point.x - frame.minX) / frame.width * CGFloat(columns))
            let index = Int(y / rowStride(in: frame)) * columns + min(column, columns - 1)
            return section.cells.indices.contains(index) ? section.cells[index] : nil
        }
        return nil
    }

    private func rowCount(of section: PhotoGridSection) -> Int {
        (section.cells.count + columns - 1) / columns
    }

    /// 머리글의 높이는 글자 크기에 따라 달라 아래 끝에서부터 센다.
    private func firstRowTop(in frame: CGRect, rowCount: Int) -> CGFloat {
        frame.maxY + Theme.Spacing.photoGrid - CGFloat(rowCount) * rowStride(in: frame)
    }

    private func top(of frame: CGRect) -> CGFloat { viewport.gridTop + frame.minY }

    private func rowStride(in frame: CGRect) -> CGFloat {
        PhotoGrid.cellSize(gridWidth: frame.width, columns: columns).height + Theme.Spacing.photoGrid
    }

    /// 온전히 보이는 맨 위의 줄.
    private func firstVisibleRow(in frame: CGRect, rowCount: Int) -> (index: Int, top: CGFloat)? {
        let stride = rowStride(in: frame)
        let firstRowTop = viewport.gridTop + firstRowTop(in: frame, rowCount: rowCount)
        // 자리를 소수로 재어 맨 위에 딱 맞은 줄이 조금 모자라게 나올 수 있다.
        let index = max(0, Int(((-firstRowTop - 0.5) / stride).rounded(.up)))
        let top = firstRowTop + CGFloat(index) * stride
        guard index < rowCount, top + stride - Theme.Spacing.photoGrid <= viewport.height + 0.5 else { return nil }
        return (index, top)
    }

    private struct Slot {
        let rowCount: Int
        let above: Above
    }

    /// 앞 날짜들이 차지하는 높이를 정하는 값. 큰 글자에서는 장소가 있는 머리글이 한 줄 더 길다.
    private struct Above: Equatable {
        var rowCount = 0
        var headerCount = 0
        var placeHeaderCount = 0
    }

    private func slots(in sections: [PhotoGridSection]) -> [PhotoGridSection.ID: Slot] {
        var slots: [PhotoGridSection.ID: Slot] = [:]
        var above = Above()
        for section in sections {
            let rowCount = rowCount(of: section)
            if frames[section.id] != nil { slots[section.id] = Slot(rowCount: rowCount, above: above) }
            above.rowCount += rowCount
            if let header = section.header {
                above.headerCount += 1
                if !header.places.isEmpty { above.placeHeaderCount += 1 }
            }
        }
        return slots
    }
}
