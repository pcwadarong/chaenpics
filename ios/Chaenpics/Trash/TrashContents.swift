import Foundation

/// 휴지통 화면에 보여줄 값. 최근에 버린 것이 먼저다.
/// 폴더 칸에 든 사진은 칸(`folders`)에만 두고 낱장 그리드(`sections`)에는 넣지 않는다. 장 수(`photos`)는 둘을 합쳐 한 번씩 센다.
struct TrashContents: Sendable, PhotoEditable {
    /// 휴지통 사진 전체. 칸에 든 사진도 한 번씩 들어 있다.
    private(set) var photos: [TrashedPhoto]
    private(set) var folders: [TrashFolderCell]
    /// 칸에 들지 않은 사진.
    private(set) var loosePhotos: [TrashedPhoto]
    private(set) var sections: [PhotoGridSection]
    /// 비우기를 마쳤는데 휴지통에서 빼지 못한 칸 수. 다시 읽으면 또 뺀다.
    let unclearedCount: Int
    let readAt: Date

    /// `folders`는 서버의 칸 목록이다. 사진이 가리키는 칸이 목록에 없으면 그 사진을 낱장으로 둔다. 사진을 숨기는 쪽보다 낫다.
    init(photos: [TrashedPhoto], folders: [TrashedFolder] = [], unclearedCount: Int = 0, readAt: Date) {
        self.photos = photos.sorted { ($0.deletedAt, $0.id) > ($1.deletedAt, $1.id) }
        self.unclearedCount = unclearedCount
        self.readAt = readAt
        let listed = folders.filter { !$0.isExpired(at: readAt) }
        let listedIds = Set(listed.map(\.id))
        let byFolder = Dictionary(grouping: self.photos.filter { $0.trashFolderId.map(listedIds.contains) == true }) { $0.trashFolderId! }
        self.folders = listed
            .sorted { ($0.deletedAt, $0.id) > ($1.deletedAt, $1.id) }
            .map { TrashFolderCell(folder: $0, photos: byFolder[$0.id] ?? []) }
        loosePhotos = self.photos.filter { $0.trashFolderId.map(listedIds.contains) != true }
        sections = Self.sections(of: loosePhotos, at: readAt)
    }

    var isEmpty: Bool { photos.isEmpty && folders.isEmpty }
    var totalBytes: Int { photos.reduce(0) { $0 + $1.photo.bytes } }

    /// "모두 선택"의 낱장. 지우는 중인 사진이 섞이면 복구가 전부 거절된다.
    var selectableCells: [PhotoGridCell] {
        loosePhotos.filter { !$0.isPurging }.map { PhotoGridCell(photo: $0.photo) }
    }

    /// "모두 선택"의 칸. 지우는 중인 사진이 든 칸은 복구가 거절된다.
    var selectableFolderIds: Set<Folder.ID> {
        Set(folders.filter(\.isRestorable).map(\.id))
    }

    func folder(_ id: Folder.ID) -> TrashFolderCell? { folders.first { $0.id == id } }

    /// 복구한 사진만 뺀다. 새로 들어온 사진은 비우기 상태를 모르므로 다시 읽어서 보여준다.
    mutating func apply(_ savedEdits: [SavedEdit]) {
        var restoredIds: Set<Photo.ID> = []
        for saved in savedEdits {
            switch saved {
            case .restored(let photos): restoredIds.formUnion(photos.map(\.id))
            case .trashed(let photoIds): restoredIds.subtract(photoIds)
            case .photo, .tags, .newTag, .removedTag, .memos, .links: break
            }
        }
        guard !restoredIds.isEmpty else { return }
        // 칸의 수는 서버가 센 값이라 꺼낸 사진만큼 줄여 둔다. 다음 읽기가 서버의 값으로 맞춘다.
        self = TrashContents(
            photos: photos.filter { !restoredIds.contains($0.id) },
            folders: folders.map { cell in cell.folder.removing(cell.photos.count { restoredIds.contains($0.id) }) },
            unclearedCount: unclearedCount, readAt: readAt
        )
    }

    /// 남은 날이 같은 사진끼리 묶는다. 폴더 칸 화면도 같이 쓴다.
    static func sections(of photos: [TrashedPhoto], at now: Date) -> [PhotoGridSection] {
        Dictionary(grouping: photos) { $0.status(at: now) }
            .sorted { $0.key.order < $1.key.order }
            .map { status, photos in
                PhotoGridSection(
                    id: status.title, header: .init(day: status.title, places: status.note),
                    cells: photos.map { PhotoGridCell(photo: $0.photo) }
                )
            }
    }
}

/// 휴지통의 폴더 칸 하나와 그 안의 사진.
struct TrashFolderCell: Identifiable, Hashable, Sendable {
    let folder: TrashedFolder
    let photos: [TrashedPhoto]

    var id: Folder.ID { folder.id }
    /// 복구할 때 확인받는 수. 화면에 보인 사진 수를 보내, 그사이 달라졌으면 서버가 아무것도 바꾸지 않는다.
    var counts: FolderCounts { FolderCounts(photoCount: photos.count, folderCount: folder.folderCount) }
    var subfolderCount: Int { folder.folderCount - 1 }
    /// 지우는 중인 사진이 있으면 복구가 거절된다.
    var isRestorable: Bool { !photos.contains(where: \.isPurging) }

    /// 사진의 남은 날과 같은 말로 보인다. 칸은 폴더를 버린 때로 30일을 세고, 비우기를 기다리거나 지우는 중인 사진이 있으면 그것을 먼저 알린다.
    func status(at now: Date) -> TrashedPhoto.Status {
        let statuses = photos.map { $0.status(at: now) }
        if statuses.contains(.purging) { return .purging }
        let waiting = statuses.compactMap { status -> Int? in if case .purgeWaiting(let hours) = status { hours } else { nil } }
        if let soonest = waiting.min() { return .purgeWaiting(hours: soonest) }
        if statuses.contains(.purgeRequested) { return .purgeRequested }
        return TrashedPhoto.daysStatus(deletedAt: folder.deletedAt, at: now)
    }

    /// 대표 사진은 최근에 찍은 것부터 세 장이다. 폴더 홈의 카드와 같다.
    var card: FolderCard {
        FolderCard(
            folder: Folder(
                id: folder.id, parentId: folder.parentId, name: folder.name, sortOrder: 0, coverPhotoId: nil,
                offlinePinned: false, updatedAt: folder.deletedAt
            ),
            subfolderCount: subfolderCount, updatedAt: folder.deletedAt, photos: photos.map(\.photo)
        )
    }
}

extension TrashedFolder {
    /// 사진을 꺼낸 만큼 줄인 칸.
    func removing(_ count: Int) -> TrashedFolder {
        TrashedFolder(
            id: id, name: name, parentId: parentId, deletedAt: deletedAt, changeId: changeId, folderCount: folderCount,
            photoCount: max(0, photoCount - count)
        )
    }
}

extension TrashedPhoto {
    enum Status: Hashable {
        case daysLeft(Int)
        /// 30일이 지났고 서버가 아직 지우지 않았다.
        case overdue
        case originalMissing
        /// "비우기"를 눌렀고 아직 24시간이 지나지 않았다. 남은 시간(올림)이다.
        case purgeWaiting(hours: Int)
        /// "비우기"를 누른 지 24시간이 지났는데 남아 있다.
        case purgeRequested
        case purging
    }

    func status(at now: Date) -> Status {
        if isPurging { return .purging }
        if purgeError == .originalMissing { return .originalMissing }
        if let purgeAfter, purgeAfter > now {
            return .purgeWaiting(hours: max(1, Int((purgeAfter.timeIntervalSince(now) / 3600).rounded(.up))))
        }
        if purgeRequestedAt != nil { return .purgeRequested }
        return Self.daysStatus(deletedAt: deletedAt, at: now)
    }

    /// 버린 때부터 센 남은 날. 폴더 칸도 같이 쓴다.
    static func daysStatus(deletedAt: Date, at now: Date) -> Status {
        let day: TimeInterval = 24 * 60 * 60
        let daysLeft = Int((keepDays - now.timeIntervalSince(deletedAt) / day).rounded(.up))
        return daysLeft > 0 ? .daysLeft(min(daysLeft, Int(keepDays))) : .overdue
    }
}

extension TrashedPhoto.Status {
    /// 오래 남은 사진부터, 그냥 두면 되는 사진은 아래에 둔다.
    var order: Double {
        switch self {
        case .daysLeft(let days): Double(-days)
        case .overdue: 1
        case .originalMissing: 2
        // 곧 지워질 사진이 위에 온다. 남은 시간은 24를 넘지 않는다.
        case .purgeWaiting(let hours): 3 + Double(min(hours, 24)) / 100
        case .purgeRequested: 4
        case .purging: 5
        }
    }

    var title: String {
        switch self {
        case .daysLeft(let days): "\(days)일 남음"
        case .overdue: "30일이 지남"
        case .originalMissing: "원본을 찾지 못함"
        case .purgeWaiting(let hours): "\(hours)시간 뒤 완전히 지워짐"
        case .purgeRequested: "비우기를 기다리는 중"
        case .purging: "완전히 지우는 중"
        }
    }

    var note: String {
        switch self {
        case .daysLeft: ""
        case .overdue: "곧 완전히 지워져요"
        case .originalMissing: "복구해도 사진 정보만 돌아와요"
        case .purgeWaiting, .purgeRequested: "복구하면 취소돼요"
        case .purging: "복구할 수 없어요"
        }
    }
}
