import SwiftUI

/// 그리드에서 지금 보이는 칸의 자리. 사진의 날짜를 바꿔 위쪽 줄 수가 달라져도 보던 칸이 밀리지 않게 하는 데 쓴다.
/// 스크롤할 때마다 바뀌는 값이라, 화면을 다시 그리지 않도록 관찰하지 않는다.
@MainActor
final class VisibleCells {
    struct Viewport: Equatable {
        /// 보이는 영역의 위 끝에서 잰 그리드의 위 끝. 아래로 스크롤하면 음수다.
        var gridTop: CGFloat = 0
        var height: CGFloat = 0
    }

    struct Place: Equatable {
        let id: Photo.ID
        let anchor: UnitPoint
    }

    /// 그리드 안에서의 자리.
    var frames: [Photo.ID: CGRect] = [:]
    var viewport = Viewport()

    /// 다른 화면에 가려질 때도 칸이 사라졌다고 불리므로, 스크롤해서 나간 칸만 지운다.
    func removeIfOutside(_ id: Photo.ID) {
        guard let frame = frames[id] else { return }
        if top(of: frame) + frame.height <= 0 || top(of: frame) >= viewport.height { frames[id] = nil }
    }

    /// 바뀐 뒤에 어느 칸을 어디에 맞추면 보던 자리가 그대로인지. 맨 위에 온전히 보이던 칸부터 찾고,
    /// 같은 날짜의 같은 줄에 남아 있는 칸만 쓴다.
    func place(from before: [PhotoGridSection], to after: [PhotoGridSection]) -> Place? {
        guard before != after else { return nil }
        let rowsBefore = Self.rows(of: before)
        let rowsAfter = Self.rows(of: after)
        return frames
            .filter { id, frame in
                let top = top(of: frame)
                return top >= 0 && top + frame.height <= viewport.height
                    && rowsBefore[id] != nil && rowsBefore[id] == rowsAfter[id]
            }
            .min { (top(of: $0.value), $0.value.minX) < (top(of: $1.value), $1.value.minX) }
            .map { id, frame in
                // scrollTo는 칸과 화면에서 같은 비율의 자리를 맞춘다. 칸의 위 끝이 지금 자리에 오는 비율을 거꾸로 구한다.
                Place(id: id, anchor: UnitPoint(x: 0, y: top(of: frame) / max(viewport.height - frame.height, 1)))
            }
    }

    private func top(of frame: CGRect) -> CGFloat { viewport.gridTop + frame.minY }

    private struct Row: Equatable {
        let sectionId: PhotoGridSection.ID
        let index: Int
    }

    private static func rows(of sections: [PhotoGridSection]) -> [Photo.ID: Row] {
        var rows: [Photo.ID: Row] = [:]
        for section in sections {
            for (index, cell) in section.cells.enumerated() {
                rows[cell.id] = Row(sectionId: section.id, index: index / PhotoGrid.columnCount)
            }
        }
        return rows
    }
}
