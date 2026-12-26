/// 그리드에서 고른 사진. 칸마다 고르지만 사진의 id로 기억해서, 접은 묶음은 안의 사진이 모두 들어간다.
struct PhotoSelection: Equatable, Sendable {
    /// 고른 순서.
    private(set) var photoIds: [Photo.ID] = []
    /// 드래그를 시작할 때 고른 사진. 손가락이 되돌아오면 지나간 칸을 이 값으로 되돌린다.
    private var idsBeforeDrag: [Photo.ID]?

    init() {}

    /// 칸을 꾹 눌렀을 때. 고르는 중이 아니면 그 칸만 고른 채 시작하고, 고르는 중이면 그 칸을 고른다.
    /// 이미 고른 칸은 그대로 둔다. 꾹 누르기는 고르려는 손짓이라 빼지 않는다.
    static func selecting(_ cell: PhotoGridCell, in selection: PhotoSelection?) -> PhotoSelection {
        var selection = selection ?? PhotoSelection()
        selection.set([cell], isOn: true)
        return selection
    }

    mutating func toggle(_ cell: PhotoGridCell) { set([cell], isOn: !contains(cell)) }

    mutating func selectAll(_ cells: [PhotoGridCell]) { set(cells, isOn: true) }

    /// 시작한 칸부터 지금 칸까지 시작한 칸과 같게 고르거나 뺀다.
    mutating func drag(from startId: PhotoGridCell.ID, to currentId: PhotoGridCell.ID, in cells: [PhotoGridCell]) {
        if let idsBeforeDrag { photoIds = idsBeforeDrag } else { idsBeforeDrag = photoIds }
        guard let start = cells.firstIndex(where: { $0.id == startId }),
              let current = cells.firstIndex(where: { $0.id == currentId })
        else { return }
        let passed = Array(cells[min(start, current)...max(start, current)])
        set(start <= current ? passed : passed.reversed(), isOn: !contains(cells[start]))
    }

    mutating func endDrag() { idsBeforeDrag = nil }

    /// 지금 보이는 칸 중에 고른 것. 거르거나 다시 읽어 안 보이게 된 사진은 빠진다.
    /// 안의 사진 일부만 고른 묶음도 빠진다. 한 칸으로 보이는데 일부에만 적용되면 확인할 수 없다.
    func selected(in cells: [PhotoGridCell]) -> SelectedCells { Self.selected(photoIds, in: cells) }

    private static func selected(_ photoIds: [Photo.ID], in cells: [PhotoGridCell]) -> SelectedCells {
        guard !photoIds.isEmpty else { return SelectedCells(cells: []) }
        let orders = Dictionary(uniqueKeysWithValues: photoIds.enumerated().map { ($1, $0) })
        return SelectedCells(cells: cells
            .compactMap { cell -> (order: Int, cell: PhotoGridCell)? in
                let cellOrders = cell.photos.compactMap { orders[$0.id] }
                guard cellOrders.count == cell.photos.count, let order = cellOrders.min() else { return nil }
                return (order, cell)
            }
            .sorted { $0.order < $1.order }
            .map(\.cell)
        )
    }

    /// `selected(in:)`에서 빠진 사진을 잊는다. 남겨 두면 거르기를 풀었을 때 고른 채로 다시 나온다.
    /// 드래그로 뺀 사진은 아직 보이므로 `idsBeforeDrag`에 남긴다. 지우면 다음 움직임이 빼기에서 고르기로 바뀐다.
    mutating func limit(to cells: [PhotoGridCell]) {
        photoIds = Self.shown(photoIds, in: cells)
        idsBeforeDrag = idsBeforeDrag.map { Self.shown($0, in: cells) }
    }

    private static func shown(_ photoIds: [Photo.ID], in cells: [PhotoGridCell]) -> [Photo.ID] {
        let shownIds = Set(selected(photoIds, in: cells).photos.map(\.id))
        return photoIds.filter(shownIds.contains)
    }

    private func contains(_ cell: PhotoGridCell) -> Bool { cell.photos.allSatisfy { photoIds.contains($0.id) } }

    private mutating func set(_ cells: [PhotoGridCell], isOn: Bool) {
        let changedIds = cells.flatMap { $0.photos.map(\.id) }
        let removed = Set(changedIds)
        if isOn {
            let known = Set(photoIds)
            photoIds += changedIds.filter { !known.contains($0) }
        } else {
            photoIds.removeAll { removed.contains($0) }
        }
    }
}

/// 고른 순서대로 놓인 칸.
struct SelectedCells {
    let cells: [PhotoGridCell]

    /// 묶음 안의 사진까지.
    var photos: [Photo] { cells.flatMap(\.photos) }

    /// 칸에 적는 번호. 묶음도 한 칸이라 하나로 센다.
    var numbers: [PhotoGridCell.ID: Int] {
        Dictionary(uniqueKeysWithValues: cells.enumerated().map { ($1.id, $0 + 1) })
    }

    /// "3장 선택 · 18.4MB"
    var summary: String {
        let photos = photos
        let countText = "\(photos.count.photoCountText) 선택"
        return photos.isEmpty ? countText : "\(countText) · \(photos.reduce(0) { $0 + $1.bytes }.byteText)"
    }
}

extension SelectedCells {
    /// 선택 막대의 묶음 버튼이 할 일. 접은 묶음 하나만 골랐으면 그 묶음을 풀고, 아니면 고른 사진을 새 묶음으로 묶는다.
    /// 묶을 사진이 두 장이 안 되면 nil이라 버튼이 꺼진다. 대표는 처음 고른 칸에 보이던 사진이다.
    /// RAW와 함께 찍은 칸은 표지 한 장만 넣는다. 자동 묶기(`SimilarLibrary.candidates`)와 같다.
    /// 다른 묶음에 있던 사진도 그대로 보낸다. 서버가 원래 묶음에서 빼고, 한 장만 남은 묶음은 없앤다.
    var similarEdit: SimilarEdit? {
        if cells.count == 1, case .collapsed(let id, _) = cells[0].stack { return .unstack(id) }
        var seen: Set<Photo.ID> = []
        let photoIds = cells
            .flatMap { cell in
                if case .collapsed(_, let photos) = cell.stack { photos.map(\.id) } else { [cell.photo.id] }
            }
            .filter { seen.insert($0).inserted }
        guard photoIds.count > 1, let cover = cells.first?.photo.id else { return nil }
        return .group(photoIds, cover: cover)
    }
}
