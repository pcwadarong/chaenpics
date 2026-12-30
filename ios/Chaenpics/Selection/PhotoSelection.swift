/// 그리드에서 고른 사진. 칸마다 고르지만 사진의 id로 기억해서, 접은 묶음은 안의 사진이 모두 들어간다.
struct PhotoSelection: Equatable, Sendable {
    /// 실제로 고른 것이 있는지. 고르기만 켜고 아무것도 안 골랐으면 거짓이다.
    static func hasPicked(_ selection: PhotoSelection?) -> Bool { selection.map { !$0.photoIds.isEmpty } ?? false }

    /// 고른 순서. 내보내기가 이 순서로 파일을 넘긴다.
    private(set) var photoIds: [Photo.ID] = []
    /// `photoIds`와 같은 사진. 끌어 고르는 동안 칸마다 골랐는지 묻는 일이 많아 따로 둔다.
    private var pickedIds: Set<Photo.ID> = []
    /// 끄는 중일 때만 있다.
    private var drag: Drag?

    /// 끌기를 시작하기 전에 고른 것. 손가락이 되돌아오면 지나간 칸을 이 값으로 되돌린다.
    private struct Drag: Equatable, Sendable {
        var photoIds: [Photo.ID]
        var pickedIds: Set<Photo.ID>
        /// 처음 알아들은 칸. 멀리 끌어 시작한 칸이 화면 밖으로 나가도 이 칸부터 고른다.
        var startId: PhotoGridCell.ID?
        /// 마지막으로 끌어 간 칸. 같은 칸 안에서 움직이면 다시 계산하지 않는다.
        var currentId: PhotoGridCell.ID?
    }

    init() {}

    /// 칸을 눌렀을 때. 고르는 중이 아니면 그 칸만 고른 채 시작하고, 고르는 중이면 그 칸을 고른다.
    /// 이미 고른 칸은 그대로 둔다. 꾹 누르기는 고르려는 손짓이라 빼지 않는다.
    static func selecting(_ cell: PhotoGridCell, in selection: PhotoSelection?) -> PhotoSelection {
        var selection = selection ?? PhotoSelection()
        selection.set([cell], isOn: true)
        return selection
    }

    /// 칸을 꾹 눌렀을 때. `selecting`처럼 고르고, 손가락을 떼지 않고 끌면 이어서 고를 수 있게 누르기 전을 기억한다.
    /// 그래서 이미 고른 칸에서 시작하면 끄는 동안 빼기가 된다.
    static func pressing(_ cell: PhotoGridCell, in selection: PhotoSelection?) -> PhotoSelection {
        var selection = selection ?? PhotoSelection()
        selection.drag = Drag(photoIds: selection.photoIds, pickedIds: selection.pickedIds, startId: cell.id)
        selection.set([cell], isOn: true)
        return selection
    }

    func contains(_ cell: PhotoGridCell) -> Bool { cell.photos.allSatisfy { pickedIds.contains($0.id) } }

    mutating func toggle(_ cell: PhotoGridCell) { set([cell], isOn: !contains(cell)) }

    mutating func selectAll(_ cells: [PhotoGridCell]) { set(cells, isOn: true) }

    /// 끌기를 처음 알아들은 칸. 끄는 중이 아니거나 거르기를 바꿔 그 칸이 `cells`에서 빠졌으면 nil이라, 부르는 쪽이 지금 손가락 밑 칸으로 대신한다.
    func dragStartId(in cells: [PhotoGridCell]) -> PhotoGridCell.ID? {
        guard let startId = drag?.startId, cells.contains(where: { $0.id == startId }) else { return nil }
        return startId
    }

    /// 지금 칸까지 이미 끌었는지. 같은 칸 안에서 움직일 때 고른 것을 다시 쓰지 않으려고 묻는다.
    func hasDragged(to currentId: PhotoGridCell.ID) -> Bool { drag?.currentId == currentId }

    /// 시작한 칸부터 지금 칸까지 시작한 칸과 반대로 고르거나 뺀다. `startId`는 처음 부를 때와 기억한 칸이 `cells`에서 빠졌을 때만 쓴다.
    mutating func drag(from startId: PhotoGridCell.ID, to currentId: PhotoGridCell.ID, in cells: [PhotoGridCell]) {
        var drag = drag ?? Drag(photoIds: photoIds, pickedIds: pickedIds)
        let startId = dragStartId(in: cells) ?? startId
        drag.startId = startId
        drag.currentId = currentId
        self.drag = drag
        photoIds = drag.photoIds
        pickedIds = drag.pickedIds
        guard let start = cells.firstIndex(where: { $0.id == startId }),
              let current = cells.firstIndex(where: { $0.id == currentId })
        else { return }
        let passed = Array(cells[min(start, current)...max(start, current)])
        set(start <= current ? passed : passed.reversed(), isOn: !contains(cells[start]))
    }

    mutating func endDrag() { drag = nil }

    /// 지금 보이는 칸 중에 고른 것. 거르거나 다시 읽어 안 보이게 된 사진은 빠진다.
    /// 안의 사진 일부만 고른 묶음도 빠진다. 한 칸으로 보이는데 일부에만 적용되면 확인할 수 없다.
    func selected(in cells: [PhotoGridCell]) -> SelectedCells { Self.selected(photoIds, in: cells) }

    private static func selected(_ photoIds: [Photo.ID], in cells: [PhotoGridCell]) -> SelectedCells {
        guard !photoIds.isEmpty else { return SelectedCells(cells: []) }
        let orders = Dictionary(uniqueKeysWithValues: photoIds.enumerated().map { ($1, $0) })
        // 그리드 순서로 먼저 걸러 둔다. 맨 앞 칸은 고른 순서로 다시 놓기 전에 정한다.
        let picked = cells.compactMap { cell -> (order: Int, cell: PhotoGridCell)? in
            let cellOrders = cell.photos.compactMap { orders[$0.id] }
            guard cellOrders.count == cell.photos.count, let order = cellOrders.min() else { return nil }
            return (order, cell)
        }
        return SelectedCells(cells: picked.sorted { $0.order < $1.order }.map(\.cell), firstInGrid: picked.first?.cell)
    }

    /// `selected(in:)`에서 빠진 사진을 잊는다. 남겨 두면 거르기를 풀었을 때 고른 채로 다시 나온다.
    /// 드래그로 뺀 사진은 아직 보이므로 끌기 전 기록에 남긴다. 지우면 다음 움직임이 빼기에서 고르기로 바뀐다.
    mutating func limit(to cells: [PhotoGridCell]) {
        photoIds = Self.shown(photoIds, in: cells)
        pickedIds = Set(photoIds)
        if var drag {
            drag.photoIds = Self.shown(drag.photoIds, in: cells)
            drag.pickedIds = Set(drag.photoIds)
            self.drag = drag
        }
    }

    private static func shown(_ photoIds: [Photo.ID], in cells: [PhotoGridCell]) -> [Photo.ID] {
        let shownIds = Set(selected(photoIds, in: cells).photos.map(\.id))
        return photoIds.filter(shownIds.contains)
    }

    private mutating func set(_ cells: [PhotoGridCell], isOn: Bool) {
        let changedIds = cells.flatMap { $0.photos.map(\.id) }
        if isOn {
            for id in changedIds where pickedIds.insert(id).inserted { photoIds.append(id) }
        } else {
            let removed = Set(changedIds).intersection(pickedIds)
            guard !removed.isEmpty else { return }
            pickedIds.subtract(removed)
            photoIds.removeAll { removed.contains($0) }
        }
    }
}

/// 고른 순서대로 놓인 칸.
struct SelectedCells {
    let cells: [PhotoGridCell]
    /// 고른 칸 중 그리드에서 맨 앞 칸. "날짜별에서 보기"가 이 칸을 보여 준다.
    var firstInGrid: PhotoGridCell?

    /// 묶음 안의 사진까지.
    var photos: [Photo] { cells.flatMap(\.photos) }

    /// "3장 선택 · 18.4MB"
    var summary: String {
        let photos = photos
        let countText = "\(photos.count.photoCountText) 선택"
        return photos.isEmpty ? countText : "\(countText) · \(photos.reduce(0) { $0 + $1.bytes }.byteText)"
    }
}

extension SelectedCells {
    /// 선택 막대의 묶음 버튼이 할 일. 접은 묶음 하나만 골랐으면 그 묶음을 풀고, 아니면 고른 사진을 새 묶음으로 묶는다.
    /// 묶을 사진이 두 장이 안 되면 nil이라 버튼이 꺼진다. 대표는 가장 최근에 찍은 사진이고, 찍은 때가 같으면 폴더 그리드에서 위에 있는 것이다.
    /// 그래서 고른 순서를 칸에 보여 주지 않아도 된다(소유자 결정, 2026-12-29). 대표를 맨 앞에 두어 보낸다.
    /// RAW와 함께 찍은 칸은 표지 한 장만 넣는다. 자동 묶기(`SimilarLibrary.candidates`)와 같다.
    /// 다른 묶음에 있던 사진도 그대로 보낸다. 서버가 원래 묶음에서 빼고, 한 장만 남은 묶음은 없앤다.
    var similarEdit: SimilarEdit? {
        if cells.count == 1, case .collapsed(let id, _) = cells[0].stack { return .unstack(id) }
        var seen: Set<Photo.ID> = []
        let photos = cells
            .flatMap { cell in
                if case .collapsed(_, let photos) = cell.stack { photos } else { [cell.photo] }
            }
            .filter { seen.insert($0.id).inserted }
        guard photos.count > 1 else { return nil }
        // 폴더 그리드와 같은 (찍은 때, id) 순서라, 같은 때면 목록에서 위에 있는 사진이다. 끈 방향과 상관없다.
        let cover = photos.max { ($0.takenAt, $0.id) < ($1.takenAt, $1.id) } ?? photos[0]
        return .group([cover.id] + photos.map(\.id).filter { $0 != cover.id }, cover: cover.id)
    }
}
