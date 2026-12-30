import Foundation

/// 정리 화면의 그리드에서 체크한 칸. 칸은 사진의 id로 기억한다. 한 장짜리 항목은 표지 한 칸, 비슷한 사진 묶음은 구성원마다 한 칸이다.
/// 고른 것은 지금 보이는 한 분류 안에서만 산다. 분류를 바꾸면 비운다(`CleanupHome`). 보이지 않는 분류에 고른 것이 남아 있으면
/// 아래 막대의 장 수와 화면의 체크가 어긋나 보이지 않는 사진이 지워질 수 있다.
struct CleanupSelection: Equatable, Sendable {
    private struct Pick: Equatable, Sendable {
        /// 고를 때의 남길 사진. 그사이에 남길 사진이 바뀌면 고른 칸이 남길 사진이 될 수 있어 그 묶음의 고른 것을 버린다.
        var keptPhotoId: Photo.ID?
        var cellIds: Set<Photo.ID>
    }

    private var picks: [CleanupItem.ID: Pick] = [:]
    /// 끌기를 시작할 때 고른 것. 손가락이 되돌아오면 지나간 칸을 이 값으로 되돌린다.
    private var picksBeforeDrag: [CleanupItem.ID: Pick]?
    /// 끌기를 처음 알아들은 칸. 멀리 끌어 시작한 칸이 화면 밖으로 나가도 이 칸부터 고른다.
    private(set) var dragStart: CleanupCell?
    /// 마지막으로 끌어 간 칸. 같은 칸 안에서 움직이면 다시 계산하지 않는다.
    private(set) var dragCurrent: CleanupCell?

    init() {}

    /// 한 번에 휴지통으로 보낼 수 있는 장 수. 서버가 한 요청에 받는 사진 수(api `MAX_PHOTOS`)다.
    /// 나눠 보내면 기록이 여럿이 되어 한 번에 되돌리지 못한다.
    static let maxTrashCount = 5_000

    var isEmpty: Bool { picks.isEmpty }

    func contains(_ cell: Photo.ID, of item: CleanupItem) -> Bool { picks[item.id]?.cellIds.contains(cell) == true }

    /// 칸 하나를 고르거나 뺀다. 같은 RAW와 JPEG 짝인 구성원 칸도 같이 바뀐다. 짝은 함께 지워져서, 한쪽만 체크된 채 둘 다 지워지면 안 된다.
    mutating func toggle(_ cell: Photo.ID, of item: CleanupItem) {
        set([cell], isOn: !contains(cell, of: item), of: item)
    }

    /// 묶음 전체를 고른다. 남길 사진은 빼고 고른다. 이미 그만큼 골랐으면 그 묶음의 체크를 모두 뺀다(남길 사진을 직접 고른 것도).
    mutating func toggleAll(of item: CleanupItem) {
        let wanted = Set(item.defaultCellIds)
        if let picked = picks[item.id]?.cellIds, wanted.isSubset(of: picked) {
            picks[item.id] = nil
        } else {
            set(Array(wanted), isOn: true, of: item)
        }
    }

    /// 묶음마다 남길 사진을 뺀 나머지를 모두 고른다. 남길 사진을 직접 고른 묶음은 그대로 둔다.
    mutating func selectAll(_ items: [CleanupItem]) {
        for item in items { set(item.defaultCellIds, isOn: true, of: item) }
    }

    /// 이 항목의 고를 수 있는 칸(남길 사진 빼고)을 모두 골랐는지.
    func picksAll(of item: CleanupItem) -> Bool {
        guard let picked = picks[item.id]?.cellIds else { return false }
        return Set(item.defaultCellIds).isSubset(of: picked)
    }

    /// 보이는 항목을 모두 골랐는지. "모두 고르기"와 "고르기 해제" 중 무엇을 보일지 정한다.
    func picksAll(of items: [CleanupItem]) -> Bool { !items.isEmpty && items.allSatisfy(picksAll) }

    mutating func clear() {
        picks = [:]
        endDrag()
    }

    /// 칸을 꾹 눌렀을 때. 그 칸을 고르고, 손가락을 떼지 않고 끌면 이어서 고를 수 있게 누르기 전을 기억한다.
    /// 그래서 이미 고른 칸에서 시작하면 끄는 동안 빼기가 된다. 꾹 누르기만 하고 떼면 고른 칸은 그대로다.
    mutating func press(_ cell: CleanupCell) {
        picksBeforeDrag = picks
        dragStart = cell
        dragCurrent = nil
        if !contains(cell.photoId, of: cell.item) { toggle(cell.photoId, of: cell.item) }
    }

    /// 시작한 칸부터 지금 칸까지, 시작한 칸과 반대로 고르거나 뺀다. `cells`는 화면에 놓인 순서다. `start`는 처음 부를 때만 쓴다.
    mutating func drag(from start: CleanupCell, to current: CleanupCell, in cells: [CleanupCell]) {
        if let picksBeforeDrag { picks = picksBeforeDrag } else { picksBeforeDrag = picks }
        let start = dragStart ?? start
        dragStart = start
        dragCurrent = current
        guard let first = cells.firstIndex(of: start), let last = cells.firstIndex(of: current) else { return }
        let isOn = !contains(start.photoId, of: start.item)
        for cell in cells[min(first, last)...max(first, last)] { set([cell.photoId], isOn: isOn, of: cell.item) }
    }

    mutating func endDrag() {
        picksBeforeDrag = nil
        dragStart = nil
        dragCurrent = nil
    }

    /// 다시 읽거나 저장 중인 칸을 뺀 목록에 맞춘다. 없어진 항목과 칸을 잊고, 남길 사진이 바뀐 묶음은 고른 것을 버린다.
    mutating func limit(to items: [CleanupItem]) {
        picks = Self.limited(picks, to: items)
        picksBeforeDrag = picksBeforeDrag.map { Self.limited($0, to: items) }
    }

    private static func limited(_ picks: [CleanupItem.ID: Pick], to items: [CleanupItem]) -> [CleanupItem.ID: Pick] {
        let itemsById = Dictionary(items.map { ($0.id, $0) }) { first, _ in first }
        return picks.reduce(into: [:]) { result, entry in
            guard let item = itemsById[entry.key], item.keptPhoto?.id == entry.value.keptPhotoId else { return }
            let cellIds = entry.value.cellIds.intersection(item.cells.map(\.id))
            if !cellIds.isEmpty { result[entry.key] = Pick(keptPhotoId: entry.value.keptPhotoId, cellIds: cellIds) }
        }
    }

    /// 고른 항목과 그 칸. `items`의 순서다.
    func picked(in items: [CleanupItem]) -> [(item: CleanupItem, cellIds: Set<Photo.ID>)] {
        items.compactMap { item in
            guard let pick = picks[item.id], item.keptPhoto?.id == pick.keptPhotoId else { return nil }
            let cellIds = pick.cellIds.intersection(item.cells.map(\.id))
            return cellIds.isEmpty ? nil : (item, cellIds)
        }
    }

    /// 휴지통으로 갈 사진. 화면 아래 막대의 장 수와 용량, 확인 시트가 같은 값을 쓴다.
    /// 한 RAW 묶음의 JPEG와 RAW가 서로 다른 사본 묶음에 들면 묶음마다 다른 쪽을 짝으로 함께 내서, 같은 사진이 두 번 나온다. 한 번만 둔다.
    func removablePhotos(in items: [CleanupItem]) -> [Photo] {
        picked(in: items).flatMap { $0.item.removablePhotos(picking: $0.cellIds) }.uniqueIds
    }

    /// "삭제"를 눌렀을 때의 대상. 고른 것이 없으면 nil이다.
    /// 비슷한 사진 묶음은 묶음마다 남길 사진을 함께 적는다. 남길 사진까지 골랐으면 그 묶음은 남길 사진 없이(`nil`) 지운다.
    func trashTarget(in items: [CleanupItem]) -> BatchTarget? {
        let picked = picked(in: items)
        let photos = picked.flatMap { $0.item.removablePhotos(picking: $0.cellIds) }.uniqueIds
        guard !photos.isEmpty else { return nil }
        let groups = picked.compactMap { $0.item.keptGroup(picking: $0.cellIds) }
        // 사본 묶음은 서버가 묶음을 모르고 지키지도 않아 `keptGroups`로 보내지 않는다. 확인 창이 남는 사진이 없다고만 알린다.
        let copies = picked.filter(\.item.isCopyGroup)
        let emptied = copies.count { pick in pick.item.cells.allSatisfy { pick.cellIds.contains($0.id) } }
        return BatchTarget(
            action: .trash, photos: photos, keptGroups: groups, copyGroupCount: copies.count, emptiedCopyGroupCount: emptied
        )
    }

    /// "다시 추천 안 함"으로 보낼 항목. 묶음은 한 칸만 골라도 묶음 하나로 보낸다. 다시 추천 안 함은 묶음 단위로만 저장된다.
    func itemIds(in items: [CleanupItem]) -> [CleanupItem.ID] { picked(in: items).map(\.item.id) }

    /// "날짜 맞추기"의 대상. 고른 항목의 사진마다 그 항목에서 고른 추천의 날을 넣는다. RAW와 JPEG 묶음은 두 장 모두 같은 날로 간다.
    /// 시각은 사진마다 그대로다(`Photo.takenAtMoved`). 고른 것이 없으면 nil이다.
    func dateTarget(in items: [CleanupItem], choices: [CleanupItem.ID: Photo.ID]) -> BatchTarget? {
        let picked = picked(in: items).map(\.item).filter { !$0.dateSuggestions.isEmpty }
        guard !picked.isEmpty else { return nil }
        var days: [Photo.ID: Date] = [:]
        for item in picked {
            let day = item.chosenDateSuggestion(choices[item.id]).evidence.localClock
            for photo in item.photos { days[photo.id] = day }
        }
        return BatchTarget(action: .days(days), photos: picked.flatMap(\.photos))
    }

    /// "이동"으로 옮길 사진. 묶음은 한 칸만 골라도 남길 사진과 짝까지 묶음 전체다(`CleanupItem.movablePhotos`).
    /// 사본 묶음은 그리드에서 접지 않아 고른 칸(과 그 RAW 짝)만 옮긴다.
    func movablePhotos(in items: [CleanupItem]) -> [Photo] {
        picked(in: items).flatMap { $0.item.isCopyGroup ? $0.item.removablePhotos(picking: $0.cellIds) : $0.item.movablePhotos }.uniqueIds
    }

    private mutating func set(_ cells: [Photo.ID], isOn: Bool, of item: CleanupItem) {
        let changing = Set(cells.flatMap(item.siblingCellIds))
        var pick = picks[item.id].flatMap { $0.keptPhotoId == item.keptPhoto?.id ? $0 : nil }
            ?? Pick(keptPhotoId: item.keptPhoto?.id, cellIds: [])
        if isOn { pick.cellIds.formUnion(changing) } else { pick.cellIds.subtract(changing) }
        picks[item.id] = pick.cellIds.isEmpty ? nil : pick
    }
}

/// 그리드의 칸 하나. 끌어서 고를 때 화면에 놓인 순서대로 센다.
struct CleanupCell: Hashable, Sendable {
    let item: CleanupItem
    let photoId: Photo.ID

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.item.id == rhs.item.id && lhs.photoId == rhs.photoId }
    func hash(into hasher: inout Hasher) {
        hasher.combine(item.id)
        hasher.combine(photoId)
    }
}

extension CleanupItem {
    /// 그리드의 칸. 한 장짜리 항목은 표지 한 칸이고(RAW 짝은 같은 칸), 묶음은 구성원마다 한 칸이다(묶음 밖의 짝은 구성원 칸에 붙는다).
    var cells: [Photo] { isGroup ? photos : Array(photos.prefix(1)) }

    /// 묶음 전체를 고를 때의 칸. 남는 사진(남길 사진과 그 짝)은 뺀다.
    var defaultCellIds: [Photo.ID] { cells.filter { !isKept($0) }.map(\.id) }

    var cellsInOrder: [CleanupCell] { cells.map { CleanupCell(item: self, photoId: $0.id) } }

    /// 이 칸과 함께 체크되는 칸. 같은 RAW와 JPEG 짝인 구성원이다. 남는 칸은 남는 칸끼리만 묶인다.
    fileprivate func siblingCellIds(_ cell: Photo.ID) -> [Photo.ID] {
        guard isGroup, let photo = cells.first(where: { $0.id == cell }), let bundleId = photo.bundleId else { return [cell] }
        return cells.filter { $0.bundleId == bundleId && isKept($0) == isKept(photo) }.map(\.id)
    }

    /// 고른 칸 중에 남는 사진이 있는지. 있으면 그 묶음을 남김없이 지운다.
    func picksKept(_ cellIds: Set<Photo.ID>) -> Bool { cells.contains { cellIds.contains($0.id) && isKept($0) } }

    /// 고른 칸에서 휴지통으로 갈 사진. 한 장짜리 항목은 RAW 짝까지 함께다.
    /// 비슷한 사진 묶음은 고른 구성원과 그 짝이고, 남길 사진까지 골랐으면 짝까지 묶음 전체다.
    func removablePhotos(picking cellIds: Set<Photo.ID>) -> [Photo] {
        guard isGroup else { return cells.contains { cellIds.contains($0.id) } ? photos : [] }
        let all = photos + pairedPhotos
        if picksKept(cellIds) { return all }
        let bundles = Set(cells.filter { cellIds.contains($0.id) }.compactMap(\.bundleId))
        return all.filter { photo in
            !isKept(photo) && (cellIds.contains(photo.id) || photo.bundleId.map(bundles.contains) == true)
        }
    }

    /// 서버가 쓰는 순간에 지킬 이 묶음의 남길 사진. 비슷한 사진 묶음이 아니면 nil이다.
    func keptGroup(picking cellIds: Set<Photo.ID>) -> KeptGroup? {
        guard let keptPhoto else { return nil }
        let photos = removablePhotos(picking: cellIds)
        guard !photos.isEmpty else { return nil }
        return KeptGroup(
            groupId: id.targetId, keptPhotoId: picksKept(cellIds) ? nil : keptPhoto.id, photoIds: photos.map(\.id),
            shownCount: cells.bundleGroups.count
        )
    }
}
