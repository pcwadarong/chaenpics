import UIKit

/// 서버 없이 화면을 만들 때 쓰는 저장소. 사진은 파일로 두지 않고 부를 때 단색으로 그린다.
/// 만든 폴더와 바꾼 사진은 앱이 켜져 있는 동안만 남는다.
actor MockPhotoRepository: PhotoRepository {
    /// 느리거나 실패하는 서버를 흉내 낸다. 시뮬레이터에서 기다리는 화면과 실패 화면을 볼 때 쓴다.
    struct Trouble: Sendable {
        var delay = Duration.zero
        /// 실패하기 전에 성공할 사진 목록 읽기. 안쪽 화면에서만 실패하게 할 때 쓴다.
        var readsBeforeFailure = 0
        var failedReadCount = 0
        var failedEditCount = 0
        /// 비우기만 닿지 못하게 한다. 휴지통으로 보내는 것은 `failedEditCount`와 함께 세어 따로 둔다.
        var failedPurgeCount = 0
        var failedLargeThumbnailCount = 0
        var largeThumbnailDelay = Duration.zero
        /// 편집을 저장하기 직전에 다른 기기가 그 사진을 먼저 고친 것처럼 만들 횟수. 저장은 409가 된다.
        var conflictingEditCount = 0
        /// 서버가 완전히 지우는 중이라고 답할 사진.
        var purgingPhotoIds: Set<Photo.ID> = []
        /// 원본을 받지 못하는 사진.
        var missingOriginalIds: Set<Photo.ID> = []
        /// 아직 `GET /copy-groups`가 없는 서버(404)처럼 사본 묶음을 주지 않는다.
        var hasNoCopyGroups = false
        /// `GET /copy-groups`가 500으로 답하는 서버처럼 사본 묶음 읽기만 실패한다.
        var failsCopyGroups = false
    }

    /// 사진 한 장에서 바꾼 값. 사진의 값, 태그, 메모, 링크를 같은 기록에 남겨 같은 방법으로 되돌린다.
    private struct Values: Hashable {
        var photo = PhotoEdits()
        /// 바꾸지 않으면 nil, 휴지통에서 나왔으면 `.some(nil)`이다.
        var deletedAt: Date??
        var tags: [Tag.ID: Bool] = [:]
        /// 없는 것은 nil이다.
        var memos: [Memo.ID: Memo?] = [:]
        var links: [PhotoLink.ID: PhotoLink?] = [:]
        /// 하루의 메모를 바꾼 기록. 사진 id 대신 날짜로 남기고 사진은 건드리지 않는다.
        var isDay = false
    }

    private struct ChangeRecord {
        let before: [Photo.ID: Values]
        let after: [Photo.ID: Values]
        var isRestore = false
        var isUndone = false
        var person: PersonRequest?
        /// 이 변경으로 없앤 태그. 되돌리면 다시 만든다.
        var deletedTags: [Tag] = []
    }

    /// 폴더를 지운 요청과 바꾸기 전과 뒤의 폴더. 목데이터는 지운 폴더 줄을 남기지 않고 빼 두었다가 되돌릴 때 넣는다.
    private struct FolderRecord {
        let request: FolderRequest
        var result: FolderDeletion
        /// 지우거나 옮긴 폴더의 바꾸기 전 값.
        let before: [Folder]
        /// 옮긴 하위 폴더의 바꾼 뒤 값. 되돌리기 전에 그사이 바뀌었는지 본다.
        let moved: [Folder]
    }

    /// 블로그 글 주소를 바꾼 요청과 그 앞뒤 주소. 되돌리기 전에 그사이 또 바뀌었는지 본다.
    private struct BlogRecord {
        let url: String?
        let result: FolderBlogChange
        let before: String?
        var isUndone = false
    }

    /// 한 번의 "안의 것까지 휴지통으로"가 버린 폴더들. `folders[0]`이 맨 위다.
    private struct TrashGroup {
        var folders: [Folder]
        var deletedAt: Date
        /// 이 변경이 휴지통에 넣은 사진. 그 뒤 하나씩 꺼낸 사진은 폴더가 바뀌어 칸에서 빠진다.
        var photoIds: Set<Photo.ID>
    }

    private struct RestoreRecord {
        let request: FolderRequest
        let trashChangeId: PhotoChange.ID
        let group: TrashGroup
        /// 되살린 뒤의 폴더. 되돌리기 전에 그사이 바뀌었는지 본다.
        let revived: [Folder]
        var result: TrashedFolderRestore
    }

    private struct FolderRequest: Hashable {
        let folderId: Folder.ID
        let mode: FolderDeleteMode
        let confirmed: FolderCounts
    }

    /// 묶음을 바꾼 요청과, 다룬 묶음의 바꾸기 전과 뒤.
    private struct SimilarRecord {
        let edit: SimilarEdit
        var result: SimilarChange
        let groupIds: Set<SimilarGroup.ID>
        let before: (groups: [SimilarGroup], members: [SimilarMember])
        let after: (groups: [SimilarGroup], members: [SimilarMember])
    }

    /// 저장한 요청. 같은 id로 다시 오면 또 바꾸지 않는다.
    private struct FinishedRequest {
        let content: AnyHashable
        let photoIds: Set<Photo.ID>
        let changedCount: Int
    }

    private struct PurgeState {
        let requestedAt: Date
        var error: PurgeResult.Reason?
    }

    /// 사진의 값이나 태그를 바꾸거나 휴지통에 넣고 꺼낸 요청의 내용. 장 수까지 같아야 같은 요청이다.
    private enum PhotoRequest: Hashable {
        case edit([Photo.ID: PhotoEdits], confirmedCount: Int?)
        case trash(Set<Photo.ID>, confirmedCount: Int?)
        case restore(Set<Photo.ID>, confirmedCount: Int?)
        case tags([Tag.ID: Bool], Set<Photo.ID>, confirmedCount: Int?)
        case liveVideo(Bool, Set<Photo.ID>, confirmedCount: Int?)
    }

    /// 얼굴에 이름을 붙이거나 떼거나 두 사람을 합친 요청과 결과.
    private struct PersonRequest {
        enum Edit: Hashable {
            case name(Set<Face.ID>, PersonName, confirmedCount: Int)
            case unname(Set<Face.ID>, Tag.ID, confirmedCount: Int)
            case merge(Tag.ID, into: Tag.ID, confirmedCount: Int)
        }

        let edit: Edit
        let result: PersonChange
        /// 없어진 사람을 숨긴 기록. 되돌리면 다시 숨긴다.
        var hidden: [DismissedSuggestion] = []
    }

    private var library: MockLibrary
    private var trouble: Trouble
    private var changes: [PhotoChange.ID: ChangeRecord] = [:]
    private var finishedRequests: [PhotoChange.ID: FinishedRequest] = [:]
    /// "비우기"를 눌렀는데 아직 남아 있는 사진.
    private var purgeStates: [Photo.ID: PurgeState] = [:]
    /// 지우는 중이라는 표시를 남긴 시각. 서버의 `purge_attempted_at`처럼 1시간이 지나면 다음 비우기가 이어받는다.
    private var purgeAttemptedAt: [Photo.ID: Date]
    private var dismissedCleanupAt: [DismissedCleanupItem.ID: Date] = [:]
    private var tagDeletions: [PhotoChange.ID: TagDeletion] = [:]
    /// 사용자가 묶음을 바꾼 요청. 사진의 기록(`changes`)과 따로 두고 같은 `undoChange`로 되돌린다.
    private var similarEdits: [PhotoChange.ID: SimilarRecord] = [:]
    /// 폴더를 지운 요청. 옮기거나 휴지통에 넣은 사진은 `changes`에 같은 id로 남는다.
    private var folderDeletions: [PhotoChange.ID: FolderRecord] = [:]
    private var blogChanges: [PhotoChange.ID: BlogRecord] = [:]
    /// 휴지통의 폴더 칸. 버린 변경의 id로 찾는다. 서버의 `trash_change_id`처럼 빼면(`clearTrashedFolder`) 없어진다.
    private var trashGroups: [PhotoChange.ID: TrashGroup] = [:]
    /// 지운 폴더 줄. 서버처럼 사진 한 장을 복구할 때 살아 있는 가장 가까운 위 폴더를 이 줄을 따라 찾는다.
    private var deletedFolders: [Folder.ID: Folder] = [:]
    /// 폴더 칸을 복구한 요청. 꺼낸 사진은 `changes`에 같은 id로 남는다.
    private var folderRestores: [PhotoChange.ID: RestoreRecord] = [:]
    private var presets: [ExportPreset] = []
    /// 라이브를 끈 사진의 영상 키. 서버처럼 끈 사진은 키 없이 보이고, 다시 켜면 이 키로 돌아온다.
    private var offVideoKeys: [Photo.ID: String] = [:]
    /// 끈 지 30일이 넘어 영상을 지운 사진.
    private var erasedVideoIds: Set<Photo.ID> = []
    private let originals = MockOriginals()
    private let now: @Sendable () -> Date
    /// "비우기"를 요청한 뒤 지우기까지 기다리는 시간. 서버처럼 24시간이고, 정확히 그 시간이면 아직이다. 0이면 기다리지 않는다.
    private let purgeWait: TimeInterval
    /// 사진을 비워도 남은 사진의 색이 바뀌지 않게 처음 순서로 정해 둔다.
    private let colorIndexes: [Photo.ID: Int]

    /// 서버의 `PURGE_WAIT_SECONDS`(api/src/photo.ts)와 같다.
    static let serverPurgeWait: TimeInterval = 24 * 60 * 60

    init(
        library: MockLibrary, trouble: Trouble = Trouble(), purgeWait: TimeInterval = serverPurgeWait,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.library = library
        self.trouble = trouble
        self.purgeWait = purgeWait
        self.now = now
        let startedAt = now()
        purgeAttemptedAt = Dictionary(uniqueKeysWithValues: trouble.purgingPhotoIds.map { ($0, startedAt) })
        var colorIndexes = Dictionary(uniqueKeysWithValues: library.photos.enumerated().map { ($1.id, $0) })
        // 사본 짝은 같은 색으로 그려 화면에서도 똑같아 보이게 한다. 이어진 짝은 앞 짝의 색을 따른다.
        for pair in library.copyPairs { colorIndexes[pair.photoB] = colorIndexes[pair.photoA] }
        self.colorIndexes = colorIndexes
    }

    /// 바꾼 뒤에 휴지통을 비우기 시작한 상황을 흉내 낸다.
    func startPurging(_ photoIds: Set<Photo.ID>) {
        trouble.purgingPhotoIds.formUnion(photoIds)
        let startedAt = now()
        for id in photoIds { purgeAttemptedAt[id] = startedAt }
    }

    /// 끈 라이브의 영상을 휴지통 비우기가 지운 상황을 흉내 낸다. 서버처럼 끈 시각도 보이지 않게 된다.
    func eraseLiveVideos(_ photoIds: Set<Photo.ID>) {
        for id in photoIds {
            guard let index = library.photos.firstIndex(where: { $0.id == id }), library.photos[index].liveVideoOffAt != nil else { continue }
            library.photos[index].apply(PhotoEdits(liveVideo: .erased))
            offVideoKeys[id] = nil
            erasedVideoIds.insert(id)
        }
    }

    func folders() async throws -> [Folder] {
        library.folders
    }

    func inboxFolderId() async throws -> Folder.ID {
        "folder-inbox"
    }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        if let parentId, !library.folders.contains(where: { $0.id == parentId }) {
            throw PhotoRepositoryError.folderNotFound(parentId)
        }
        try await Task.sleep(for: trouble.delay)
        let siblings = library.folders.filter { $0.parentId == parentId }
        let name = Folder.normalizedName(name)
        if name.isEmpty { throw PhotoRepositoryError.folderNameEmpty }
        if siblings.contains(where: { Folder.normalizedName($0.name) == name }) {
            throw PhotoRepositoryError.folderNameTaken
        }
        let folder = Folder(
            id: "folder-\(UUID().uuidString.lowercased())",
            parentId: parentId,
            name: name,
            sortOrder: (siblings.map(\.sortOrder).max() ?? -1) + 1,
            coverPhotoId: nil,
            offlinePinned: false,
            updatedAt: .now
        )
        library.folders.append(folder)
        return folder
    }

    func renameFolder(_ id: Folder.ID, to name: String) async throws -> Folder {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else {
            throw PhotoRepositoryError.folderNotFound(id)
        }
        try await waitForEdit()
        let name = Folder.normalizedName(name)
        if name.isEmpty { throw PhotoRepositoryError.folderNameEmpty }
        if id == (try await inboxFolderId()) { throw PhotoRepositoryError.invalidRequest }
        let folder = library.folders[index]
        guard folder.name != name else { return folder }
        if library.folders.contains(where: { $0.id != id && $0.parentId == folder.parentId && Folder.normalizedName($0.name) == name }) {
            throw PhotoRepositoryError.folderNameTaken
        }
        var renamed = folder.renamed(to: name)
        renamed.updatedAt = max(folder.updatedAt, .now)
        library.folders[index] = renamed
        return renamed
    }

    /// 서버처럼 수를 다시 세고, 같은 변경 id면 처음 답을 준다. 올라간 하위 폴더의 이름이 겹치면 번호를 붙인다.
    func deleteFolder(
        _ id: Folder.ID, mode: FolderDeleteMode, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> FolderDeletion {
        try await waitForEdit()
        let request = FolderRequest(folderId: id, mode: mode, confirmed: confirmed)
        if let finished = folderDeletions[changeId] {
            guard finished.request == request else { throw PhotoRepositoryError.changeIdReused }
            return finished.result
        }
        let inboxId = try await inboxFolderId()
        if id == inboxId { throw PhotoRepositoryError.folderNotRemovable }
        guard let folder = library.folders.first(where: { $0.id == id }) else { throw PhotoRepositoryError.folderNotFound(id) }
        let live = library.photos.filter { $0.deletedAt == nil }
        let plan = FolderDeletePlan(folder: folder, folders: library.folders, photos: live)
        let counts = plan.counts(for: mode)
        guard counts == confirmed else { throw PhotoRepositoryError.folderCountsChanged(counts) }

        let tree = FolderTree(folders: library.folders, photos: live)
        var before = [folder]
        var moved: [Folder] = []
        let edits: [Photo.ID: Values]
        switch mode {
        case .remove:
            let photoFolderId = folder.parentId ?? inboxId
            edits = Dictionary(uniqueKeysWithValues: live.filter { $0.folderId == id }.map {
                ($0.id, Values(photo: PhotoEdits(folderId: photoFolderId)))
            })
            var siblings = library.folders.filter { $0.parentId == folder.parentId && $0.id != id }
            for child in tree.children(of: id).sorted(by: { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }) {
                let lifted = Self.folder(
                    child, parentId: folder.parentId, name: Self.freeName(child.name, among: siblings),
                    sortOrder: (siblings.map(\.sortOrder).max() ?? -1) + 1
                )
                before.append(child)
                moved.append(lifted)
                siblings.append(lifted)
            }
        case .trash:
            let subtree = tree.allPhotos(in: folder)
            try checkNotPurging(subtree.map(\.id))
            edits = Dictionary(uniqueKeysWithValues: subtree.map { ($0.id, Values(deletedAt: .some(now()))) })
            before += tree.descendants(of: folder)
        }
        if !edits.isEmpty {
            changes[changeId] = ChangeRecord(before: try currentValues(of: edits), after: edits)
            _ = try write(edits)
        }
        let removedIds = Set(before.map(\.id)).subtracting(moved.map(\.id))
        for removed in before where removedIds.contains(removed.id) { deletedFolders[removed.id] = removed }
        if mode == .trash { trashGroups[changeId] = TrashGroup(folders: before, deletedAt: now(), photoIds: Set(edits.keys)) }
        library.folders.removeAll { removedIds.contains($0.id) }
        for lifted in moved {
            if let index = library.folders.firstIndex(where: { $0.id == lifted.id }) { library.folders[index] = lifted }
        }
        let result = FolderDeletion(id: changeId, folderId: id, mode: mode, photoCount: edits.count)
        folderDeletions[changeId] = FolderRecord(request: request, result: result, before: before, moved: moved)
        return result
    }

    /// 서버처럼 붙이기와 바꾸기는 여행 폴더에서만, 빼기는 어디서나 된다. 같은 변경 id면 처음 답을 준다.
    func setFolderBlogUrl(_ id: Folder.ID, to url: String?, changeId: PhotoChange.ID) async throws -> FolderBlogChange {
        try await waitForEdit()
        if let finished = blogChanges[changeId] {
            guard finished.url == url, finished.result.folderId == id else { throw PhotoRepositoryError.changeIdReused }
            return finished.result
        }
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else { throw PhotoRepositoryError.folderNotFound(id) }
        let folder = library.folders[index]
        var saved: String?
        if let url {
            guard FolderBlogAddress(url).problem == nil, let parsed = URL(string: url) else { throw PhotoRepositoryError.blogURLInvalid }
            guard FolderTree(folders: library.folders, photos: []).isTrip(folder) else { throw PhotoRepositoryError.folderNotTrip }
            saved = parsed.absoluteString
        }
        library.folders[index] = folder.linkingBlog(saved)
        let result = FolderBlogChange(id: changeId, folderId: id, blogUrl: saved)
        blogChanges[changeId] = BlogRecord(url: url, result: result, before: folder.blogUrl)
        return result
    }

    /// 서버처럼 그 뒤에 주소가 또 바뀌었거나 폴더가 없어졌으면 막는다.
    private func undoBlogChange(_ id: PhotoChange.ID, _ record: BlogRecord) throws -> PhotoChange {
        if record.isUndone { throw PhotoRepositoryError.alreadyUndone }
        let folderId = record.result.folderId
        guard let index = library.folders.firstIndex(where: { $0.id == folderId }),
              library.folders[index].blogUrl == record.result.blogUrl
        else { throw PhotoRepositoryError.folderChangedLater([folderId]) }
        library.folders[index] = library.folders[index].linkingBlog(record.before)
        blogChanges[id]?.isUndone = true
        return PhotoChange(id: id, photos: [])
    }

    /// 서버처럼 그사이 올라간 하위 폴더가 바뀌었거나 위 폴더가 없어졌으면 막고, 되살릴 자리에 같은 이름이 생겼으면 번호를 붙인다.
    private func undoFolderDeletion(_ id: PhotoChange.ID, _ record: FolderRecord, confirmedCount: Int?) throws -> PhotoChange {
        if record.result.isUndone { throw PhotoRepositoryError.alreadyUndone }
        let changedFolders = record.moved.filter { lifted in !library.folders.contains(lifted) }.map(\.id)
        let top = record.before[0]
        let parentGone = top.parentId.map { parentId in !library.folders.contains { $0.id == parentId } } ?? false
        let blocked = (changedFolders + (parentGone ? [top.parentId!] : [])).sorted()
        if !blocked.isEmpty { throw PhotoRepositoryError.folderChangedLater(blocked) }
        let photos = changes[id] == nil ? [] : try undoRecorded(id, confirmedCount: confirmedCount).photos
        let siblings = library.folders.filter { $0.parentId == top.parentId }
        for folder in record.before {
            let revived = folder.id == top.id
                ? Self.folder(folder, parentId: folder.parentId, name: Self.freeName(folder.name, among: siblings), sortOrder: folder.sortOrder)
                : folder
            if let index = library.folders.firstIndex(where: { $0.id == folder.id }) {
                library.folders[index] = revived
            } else {
                library.folders.append(revived)
            }
        }
        trashGroups[id] = nil
        for folder in record.before { deletedFolders[folder.id] = nil }
        folderDeletions[id]?.result.isUndone = true
        return PhotoChange(id: id, photos: photos)
    }

    private static func folder(_ folder: Folder, parentId: Folder.ID?, name: String, sortOrder: Int) -> Folder {
        Folder(
            id: folder.id, parentId: parentId, name: name, sortOrder: sortOrder, coverPhotoId: folder.coverPhotoId,
            offlinePinned: folder.offlinePinned, updatedAt: folder.updatedAt, blogUrl: folder.blogUrl
        )
    }

    /// 서버처럼 겹치면 비는 가장 작은 번호를 붙인다("1일차 (2)").
    private static func freeName(_ name: String, among siblings: [Folder]) -> String {
        let taken = Set(siblings.map { Folder.normalizedName($0.name) })
        guard taken.contains(name) else { return name }
        return (2...).lazy.map { "\(name) (\($0))" }.first { !taken.contains($0) }!
    }

    /// 서버의 `IN_TRASHED_FOLDER`처럼, 칸이 버린 사진이 아직 휴지통에 있고 칸의 폴더에 들어 있으면 칸의 사진이다.
    private static func holds(_ group: TrashGroup, _ photo: Photo) -> Bool {
        photo.deletedAt != nil && group.photoIds.contains(photo.id) && group.folders.contains { $0.id == photo.folderId }
    }

    private func photos(in group: TrashGroup) -> [Photo] { library.photos.filter { Self.holds(group, $0) } }

    private func isLive(_ folderId: Folder.ID) -> Bool { library.folders.contains { $0.id == folderId } }

    /// 지운 폴더 줄을 따라 올라가 처음 만나는 살아 있는 폴더.
    private func liveAncestor(of folderId: Folder.ID) -> Folder.ID? {
        var next = deletedFolders[folderId]?.parentId
        while let id = next {
            if isLive(id) { return id }
            next = deletedFolders[id]?.parentId
        }
        return nil
    }

    func trashedFolders() async throws -> [TrashedFolder] {
        try await Task.sleep(for: trouble.delay)
        let now = now()
        return trashGroups.map { changeId, group in
            let top = group.folders[0]
            return TrashedFolder(
                id: top.id, name: top.name, parentId: top.parentId, deletedAt: group.deletedAt, changeId: changeId,
                folderCount: group.folders.count, photoCount: photos(in: group).count
            )
        }
        .filter { !$0.isExpired(at: now) }
        .sorted { ($0.deletedAt, $0.id) > ($1.deletedAt, $1.id) }
    }

    func restoreTrashedFolder(
        _ id: Folder.ID, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> TrashedFolderRestore {
        try await waitForEdit()
        let request = FolderRequest(folderId: id, mode: .trash, confirmed: confirmed)
        if let finished = folderRestores[changeId] {
            guard finished.request == request else { throw PhotoRepositoryError.changeIdReused }
            return finished.result
        }
        guard let entry = trashGroups.first(where: { $0.value.folders[0].id == id }) else {
            throw PhotoRepositoryError.folderNotFound(id)
        }
        let (trashChangeId, group) = (entry.key, entry.value)
        let photos = photos(in: group)
        try checkNotPurging(photos.map(\.id))
        let counts = FolderCounts(photoCount: photos.count, folderCount: group.folders.count)
        guard counts == confirmed else { throw PhotoRepositoryError.folderCountsChanged(counts) }

        let top = group.folders[0]
        let parentId = top.parentId.flatMap { isLive($0) ? $0 : liveAncestor(of: $0) }
        let siblings = library.folders.filter { $0.parentId == parentId }
        let revivedTop = Self.folder(
            top, parentId: parentId, name: Self.freeName(top.name, among: siblings),
            sortOrder: parentId == top.parentId ? top.sortOrder : (siblings.map(\.sortOrder).max() ?? -1) + 1
        )
        let revived = [revivedTop] + group.folders.dropFirst()
        let edits = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Values(deletedAt: .some(nil))) })
        if !edits.isEmpty {
            changes[changeId] = ChangeRecord(before: try currentValues(of: edits), after: edits, isRestore: true)
        }
        library.folders += revived
        for folder in revived { deletedFolders[folder.id] = nil }
        _ = try write(edits)
        trashGroups[trashChangeId] = nil
        let result = TrashedFolderRestore(
            id: changeId, folderId: id, photoCount: edits.count, folderCount: revived.count, parentId: parentId, name: revivedTop.name,
            purgedCount: group.photoIds.count { photoId in !library.photos.contains { $0.id == photoId } }
        )
        folderRestores[changeId] = RestoreRecord(
            request: request, trashChangeId: trashChangeId, group: group, revived: revived, result: result
        )
        return result
    }

    /// 서버처럼 그사이 되살린 폴더의 이름이나 자리가 바뀌었거나 그 안에 폴더나 사진이 새로 들어왔으면 막는다.
    /// 되돌리면 다시 같은 칸으로 휴지통에 들고 30일은 지금부터 센다.
    private func undoFolderRestore(_ id: PhotoChange.ID, _ record: RestoreRecord, confirmedCount: Int?) throws -> PhotoChange {
        if record.result.isUndone { throw PhotoRepositoryError.alreadyUndone }
        let groupIds = Set(record.revived.map(\.id))
        // 서버처럼 이름과 자리만 본다. 안에 폴더를 만들면 바뀌는 수정 시각은 보지 않는다.
        let changedFolders = record.revived.filter { revived in
            !library.folders.contains { $0.id == revived.id && $0.name == revived.name && $0.parentId == revived.parentId }
        }.map(\.id)
        let newFolders = library.folders.filter { $0.parentId.map(groupIds.contains) == true && !groupIds.contains($0.id) }.map(\.id)
        let restoredIds = Set(changes[id]?.after.keys.map { $0 } ?? [])
        let newPhotos = library.photos.filter { $0.deletedAt == nil && groupIds.contains($0.folderId) && !restoredIds.contains($0.id) }
        let blocked = (changedFolders + newFolders + newPhotos.map(\.folderId)).sorted()
        if !blocked.isEmpty { throw PhotoRepositoryError.folderChangedLater(Array(Set(blocked)).sorted()) }
        let photos = changes[id] == nil ? [] : try undoRecorded(id, confirmedCount: confirmedCount).photos
        let now = now()
        // 복구한 뒤 다른 폴더로 옮긴 사진은 옮긴 폴더에서 낱장으로 휴지통에 들어 칸에 들지 않는다(`holds`가 폴더를 본다).
        for index in library.photos.indices where restoredIds.contains(library.photos[index].id) && library.photos[index].deletedAt != nil {
            library.photos[index].deletedAt = now
        }
        library.folders.removeAll { groupIds.contains($0.id) }
        for folder in record.group.folders { deletedFolders[folder.id] = folder }
        trashGroups[record.trashChangeId] = TrashGroup(folders: record.group.folders, deletedAt: now, photoIds: record.group.photoIds)
        folderRestores[id]?.result.isUndone = true
        return PhotoChange(id: id, photos: photos)
    }

    func clearTrashedFolder(_ id: Folder.ID) async throws {
        try await waitForEdit()
        guard let entry = trashGroups.first(where: { $0.value.folders[0].id == id }) else {
            throw PhotoRepositoryError.folderNotFound(id)
        }
        let (changeId, group) = (entry.key, entry.value)
        let left = photos(in: group).count
        if left > 0 { throw PhotoRepositoryError.trashFolderNotEmpty(photoCount: left) }
        trashGroups[changeId] = nil
    }

    func allPhotos() async throws -> [Photo] {
        try await Task.sleep(for: trouble.delay)
        if trouble.readsBeforeFailure > 0 {
            trouble.readsBeforeFailure -= 1
        } else if trouble.failedReadCount > 0 {
            trouble.failedReadCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        return library.photos.filter { $0.deletedAt == nil }
    }

    func photos(in folderId: Folder.ID) async throws -> [Photo] {
        guard library.folders.contains(where: { $0.id == folderId }) else {
            throw PhotoRepositoryError.folderNotFound(folderId)
        }
        return library.photos.filter { $0.folderId == folderId && $0.deletedAt == nil }
    }

    func photo(id: Photo.ID) async throws -> Photo {
        library.photos[try index(of: id)]
    }

    func memos() async throws -> [Memo] {
        library.memos
    }

    func tags() async throws -> [Tag] {
        library.tags
    }

    func photoTags() async throws -> [PhotoTag] {
        library.photoTags
    }

    func links() async throws -> [PhotoLink] {
        library.links
    }

    func similarGroups() async throws -> [SimilarGroup] {
        library.similarGroups
    }

    func similarMembers() async throws -> [SimilarMember] {
        library.similarMembers
    }

    /// 서버의 `GET /copy-groups`처럼 휴지통 사진, 다시 추천 안 함으로 한 짝, RAW와 JPEG 묶음, 같은 비슷한 사진 묶음에 든 짝을 뺀다.
    func copyGroups() async throws -> CopyGroups? {
        guard !trouble.hasNoCopyGroups else { return nil }
        if trouble.failsCopyGroups { throw APIError.server(status: 500, code: "internal") }
        let shown = Dictionary(uniqueKeysWithValues: library.photos.filter { $0.deletedAt == nil }.map { ($0.id, $0) })
        let groupIds = Dictionary(grouping: library.similarMembers, by: \.photoId).mapValues { Set($0.map(\.groupId)) }
        let pairs = library.copyPairs.filter { pair in
            guard let a = shown[pair.photoA], let b = shown[pair.photoB] else { return false }
            if a.bundleId != nil, a.bundleId == b.bundleId { return false }
            if dismissedCleanupAt[.init(kind: .copyPair, targetId: pair.targetId)] != nil { return false }
            return (groupIds[a.id] ?? []).isDisjoint(with: groupIds[b.id] ?? [])
        }
        return CopyGroups(pairs: pairs, truncated: false)
    }

    func faces() async throws -> [Face] {
        library.faces
    }

    func dismissedSuggestions() async throws -> [DismissedSuggestion] {
        library.dismissedSuggestions
    }

    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        // 서버처럼 편집은 본 값과 함께 `saveEdit`으로만 받는다.
        if edits.values.contains(where: { $0.editJson != nil }) { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        return try writeEdits(edits, confirmedCount: confirmedCount, changeId: changeId)
    }

    /// 서버처럼 정규화해서 저장하고, 본 값이 지금 값과 다르면 아무것도 바꾸지 않는다(docs/PHOTO_EDIT.md 1-5).
    /// 같은 `change_id`로 다시 오면 본 값을 보지 않고 저장한 결과를 준다. 자기 편집 때문에 409를 받지 않는다.
    func saveEdit(_ editJson: String?, of photoId: Photo.ID, seen: String?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        let normalized: String?
        switch PhotoEdit.read(editJson) {
        case .original: normalized = nil
        case .edited(let edit): normalized = edit.normalizedJSON
        case .unreadable: throw PhotoRepositoryError.editInvalid
        }
        try await waitForEdit()
        if finishedRequests[changeId] == nil, trouble.conflictingEditCount > 0 {
            trouble.conflictingEditCount -= 1
            library.photos[try index(of: photoId)].editJson = #"{"v":1,"flip":true}"#
        }
        if finishedRequests[changeId] == nil {
            let photo = library.photos[try index(of: photoId)]
            if photo.editJson != seen { throw PhotoRepositoryError.editConflict(photoId, current: photo.editJson) }
            // 서버처럼 DB의 길이로 본다(docs/PHOTO_EDIT.md 1-5).
            if case .edited(let edit) = PhotoEdit.read(normalized), let trim = edit.trim,
               photo.durationMs.map({ trim.endMs > $0 }) ?? true {
                throw PhotoRepositoryError.trimOutOfRange(photoId, durationMs: photo.durationMs)
            }
        }
        let edits = [photoId: PhotoEdits(editJson: normalized.map { .set($0) } ?? .clear)]
        return try writeEdits(edits, confirmedCount: nil, changeId: changeId)
    }

    private func writeEdits(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID) throws -> PhotoChange {
        let request = PhotoRequest.edit(edits, confirmedCount: confirmedCount)
        let photoIds = Set(edits.keys)
        if try finishedRequest(changeId, content: request) != nil {
            return PhotoChange(
                id: changeId, photos: library.photos.filter { photoIds.contains($0.id) },
                isUndone: changes[changeId]?.isUndone ?? false
            )
        }
        let folderIds = Set(library.folders.map(\.id))
        if let missing = edits.values.compactMap(\.folderId).first(where: { !folderIds.contains($0) }) {
            throw PhotoRepositoryError.folderNotFound(missing)
        }
        let after = edits.mapValues { Values(photo: $0) }
        let before = try currentValues(of: after)
        try Self.confirm(confirmedCount, targetCount: edits.count)
        try checkNotPurging(photoIds)
        record(changeId, before: before, after: after)
        finishedRequests[changeId] = FinishedRequest(content: request, photoIds: photoIds, changedCount: after.count)
        return PhotoChange(id: changeId, photos: try write(after))
    }

    /// 남길 사진은 보지 않는다. 화면이 보내기 직전에 읽어 확인한다(`PhotoEditor.check`).
    func trashPhotos(
        _ photoIds: Set<Photo.ID>, keeping _: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        try await setDeletedAt(
            now(), of: photoIds, confirmedCount: confirmedCount, changeId: changeId,
            request: .trash(photoIds, confirmedCount: confirmedCount)
        )
    }

    func restorePhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await setDeletedAt(
            nil, of: photoIds, confirmedCount: confirmedCount, changeId: changeId,
            request: .restore(photoIds, confirmedCount: confirmedCount)
        )
    }

    /// 이미 그 상태인 사진은 건너뛴다.
    private func setDeletedAt(
        _ deletedAt: Date?, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID, request: PhotoRequest
    ) async throws -> TrashChange {
        guard !photoIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        if let finished = try finishedRequest(changeId, content: request) {
            return TrashChange(
                id: finished.changedCount > 0 ? changeId : nil, changedCount: finished.changedCount,
                photos: library.photos.filter { photoIds.contains($0.id) }, isUndone: changes[changeId]?.isUndone ?? false
            )
        }
        var requested = Dictionary(uniqueKeysWithValues: photoIds.map { ($0, Values(deletedAt: .some(deletedAt))) })
        if deletedAt == nil {
            // 서버처럼 폴더가 지워졌으면 살아 있는 가장 가까운 위 폴더로, 없으면 받은 편지함으로 꺼낸다.
            let inboxId = try await inboxFolderId()
            for photoId in photoIds {
                let photo = library.photos[try index(of: photoId)]
                guard photo.deletedAt != nil, !isLive(photo.folderId) else { continue }
                requested[photoId]?.photo.folderId = liveAncestor(of: photo.folderId) ?? inboxId
            }
        }
        let current = try currentValues(of: requested)
        try Self.confirm(confirmedCount, targetCount: photoIds.count)
        try checkNotPurging(photoIds)
        let isRestore = deletedAt == nil
        let before = current.filter { ($0.value.deletedAt == .some(nil)) != isRestore }
        let after = requested.filter { before[$0.key] != nil }
        if !after.isEmpty { changes[changeId] = ChangeRecord(before: before, after: after, isRestore: isRestore) }
        finishedRequests[changeId] = FinishedRequest(content: request, photoIds: photoIds, changedCount: after.count)
        _ = try write(after)
        return TrashChange(
            id: after.isEmpty ? nil : changeId, changedCount: after.count,
            photos: library.photos.filter { photoIds.contains($0.id) }
        )
    }

    /// 라이브가 아니거나 이미 그 상태인 사진은 건너뛴다. 영상을 지운 사진을 켜려고 하면 아무것도 바꾸지 않는다.
    func setLiveVideo(
        _ isOn: Bool, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        guard !photoIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        let request = PhotoRequest.liveVideo(isOn, photoIds, confirmedCount: confirmedCount)
        if let finished = try finishedRequest(changeId, content: request) {
            return TrashChange(
                id: finished.changedCount > 0 ? changeId : nil, changedCount: finished.changedCount,
                photos: library.photos.filter { photoIds.contains($0.id) }, isUndone: changes[changeId]?.isUndone ?? false
            )
        }
        let photos = try photoIds.map { library.photos[try index(of: $0)] }
        try Self.confirm(confirmedCount, targetCount: photoIds.count)
        try checkNotPurging(photoIds)
        if isOn {
            let erased = erasedVideoIds.intersection(photoIds).sorted()
            if !erased.isEmpty { throw PhotoRepositoryError.liveVideoErased(erased) }
        }
        let after: [Photo.ID: Values] = Dictionary(uniqueKeysWithValues: photos.compactMap { photo in
            if isOn {
                guard photo.canTurnLiveVideoOn, let key = offVideoKeys[photo.id] else { return nil }
                return (photo.id, Values(photo: PhotoEdits(liveVideo: Photo.LiveVideo(kind: .live, key: key, offAt: nil))))
            }
            guard photo.hasLiveVideo, let key = photo.liveVideoKey else { return nil }
            offVideoKeys[photo.id] = key
            return (photo.id, Values(photo: PhotoEdits(liveVideo: Photo.LiveVideo(kind: .photo, key: nil, offAt: now()))))
        })
        let before = try currentValues(of: after)
        if !after.isEmpty { record(changeId, before: before, after: after) }
        finishedRequests[changeId] = FinishedRequest(content: request, photoIds: photoIds, changedCount: after.count)
        _ = try write(after)
        return TrashChange(
            id: after.isEmpty ? nil : changeId, changedCount: after.count,
            photos: library.photos.filter { photoIds.contains($0.id) }
        )
    }

    func trashedPhotos() async throws -> [TrashedPhoto] {
        try await Task.sleep(for: trouble.delay)
        return library.photos.compactMap { photo in
            photo.deletedAt.map { deletedAt in
                let state = purgeStates[photo.id]
                return TrashedPhoto(
                    photo: photo, deletedAt: deletedAt, purgeRequestedAt: state?.requestedAt,
                    purgeAfter: state.map { $0.requestedAt.addingTimeInterval(purgeWait) },
                    isPurging: trouble.purgingPhotoIds.contains(photo.id), purgeError: state?.error,
                    trashFolderId: trashGroups.values.first { Self.holds($0, photo) }?.folders[0].id
                )
            }
        }
    }

    /// 앱 안의 목데이터 목록에서만 뺀다. 파일을 지우는 일은 서버의 `purgeTrash`만 한다.
    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult {
        guard (1...Self.maxPhotosPerRequest).contains(deletedAtById.count) else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        if trouble.failedPurgeCount > 0 {
            trouble.failedPurgeCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        let ids = deletedAtById.keys.sorted()
        let photosById = Dictionary(uniqueKeysWithValues: try ids.map { ($0, library.photos[try index(of: $0)]) })
        let outside = ids.filter { photosById[$0]?.deletedAt == nil }
        if !outside.isEmpty { throw PhotoRepositoryError.notInTrash(outside) }
        let again = ids.filter { photosById[$0]?.deletedAt?.wholeSeconds != deletedAtById[$0]?.wholeSeconds }
        if !again.isEmpty { throw PhotoRepositoryError.trashedAgain(again) }
        guard confirmedCount == ids.count else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: ids.count)
        }

        let now = now()
        for id in ids where purgeStates[id] == nil { purgeStates[id] = PurgeState(requestedAt: now) }
        // 요청한 지 24시간이 지난 사진만 지운다. 방금 요청한 사진은 요청만 남는다.
        let due = ids.filter { id in
            purgeWait <= 0 || purgeStates[id].map { now.timeIntervalSince($0.requestedAt) > purgeWait } == true
        }
        // 전에 지우지 못한 사진은 뒤로 보낸다. 잠긴 사진이 많아도 나머지가 밀리지 않는다.
        // 지우는 중인 사진은 거절하지 않고 건너뛴다. 표시한 지 1시간이 넘었으면 멈춘 실행으로 보고 이어받는다.
        let claimed = due.filter { id in purgeAttemptedAt[id].map { now.timeIntervalSince($0) > Self.takeoverWait } ?? true }
            .sorted { (purgeStates[$0]?.error == nil ? 0 : 1, $0) < (purgeStates[$1]?.error == nil ? 0 : 1, $1) }
            .prefix(Self.photosPerPurge)

        var result = PurgeResult(notAttemptedCount: due.count - claimed.count, waitingCount: ids.count - due.count)
        for id in claimed {
            trouble.purgingPhotoIds.remove(id)
            purgeAttemptedAt[id] = nil
            if let photo = photosById[id], now.timeIntervalSince(photo.importedAt) < Self.lockDuration {
                purgeStates[id]?.error = .originalRemains
                result.failed[id] = .originalRemains
            } else {
                result.purgedIds.insert(id)
            }
        }
        library.photos.removeAll { result.purgedIds.contains($0.id) }
        library.photoTags.removeAll { result.purgedIds.contains($0.photoId) }
        // 하루 메모는 그날 사진을 모두 지워도 남는다.
        let purgedOwners = Set(result.purgedIds.map(AttachmentOwner.photo))
        library.memos.removeAll { purgedOwners.contains($0.owner) }
        library.links.removeAll { result.purgedIds.contains($0.photoId) }
        let purgedFaceIds = Set(library.faces.filter { result.purgedIds.contains($0.photoId) }.map(\.id))
        library.faces.removeAll { purgedFaceIds.contains($0.id) }
        library.dismissedSuggestions.removeAll { $0.kind == .hiddenFace && purgedFaceIds.contains($0.targetId) }
        dismissedCleanupAt = dismissedCleanupAt.filter { !result.purgedIds.contains($0.key.targetId) }
        for id in result.purgedIds { purgeStates[id] = nil }
        return result
    }

    private static let photosPerPurge = 25
    /// 서버의 `MAX_PHOTOS`(api/src/validate.ts)와 같다. 넘으면 서버처럼 요청 전체를 거절한다.
    private static let maxPhotosPerRequest = 5_000
    /// 서버의 `TAKEOVER_SECONDS`(api/src/jobs/purgeTrash.ts)와 같다.
    private static let takeoverWait: TimeInterval = 60 * 60
    /// 버킷 잠금. 목데이터에는 올린 시각이 따로 없어 가져온 시각부터 센다.
    private static let lockDuration: TimeInterval = 30 * 24 * 60 * 60

    private func waitForEdit() async throws {
        try await Task.sleep(for: trouble.delay)
        if trouble.failedEditCount > 0 {
            trouble.failedEditCount -= 1
            throw URLError(.notConnectedToInternet)
        }
    }

    private func finishedRequest(_ changeId: PhotoChange.ID, content: some Hashable & Sendable) throws -> FinishedRequest? {
        guard let finished = finishedRequests[changeId] else { return nil }
        guard finished.content == AnyHashable(content) else { throw PhotoRepositoryError.changeIdReused }
        return finished
    }

    func createTag(name: String, kind: Tag.Kind) async throws -> Tag {
        guard Tag.Kind.creatable.contains(kind) else { throw PhotoRepositoryError.invalidRequest }
        try await Task.sleep(for: trouble.delay)
        let name = Folder.normalizedName(name)
        if name.isEmpty { throw PhotoRepositoryError.tagNameEmpty }
        if name.unicodeScalars.count > 100 { throw PhotoRepositoryError.tagNameTooLong }
        if let taken = library.tags.taken(name: name) { throw PhotoRepositoryError.tagNameTaken(taken) }
        let tag = Tag(id: UUID().uuidString.lowercased(), kind: kind, name: name, status: .temporary, createdAt: now())
        library.tags.append(tag)
        return tag
    }

    func editTags(
        _ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TagChange {
        guard !photoIds.isEmpty, (1...maxTagsPerEdit).contains(choices.count) else {
            throw PhotoRepositoryError.invalidRequest
        }
        try await waitForEdit()
        let request = PhotoRequest.tags(choices, photoIds, confirmedCount: confirmedCount)
        if let finished = try finishedRequest(changeId, content: request) {
            return TagChange(
                id: finished.changedCount > 0 ? changeId : nil, changedCount: finished.changedCount,
                photoTags: tags(of: photoIds), isUndone: changes[changeId]?.isUndone ?? false
            )
        }
        let missing = Set(choices.keys).subtracting(library.tags.map(\.id)).sorted()
        if !missing.isEmpty { throw PhotoRepositoryError.tagNotFound(missing) }
        let requested = Dictionary(uniqueKeysWithValues: photoIds.map { ($0, Values(tags: choices)) })
        let current = try currentValues(of: requested)
        try Self.confirm(confirmedCount, targetCount: photoIds.count)
        try checkNotPurging(photoIds)

        // 원래 붙어 있던 태그까지 기록하면, 되돌릴 때 그 태그도 떨어진다.
        let after = current.compactMapValues { current -> Values? in
            let changed = choices.filter { current.tags[$0.key] != $0.value }
            return changed.isEmpty ? nil : Values(tags: changed)
        }
        finishedRequests[changeId] = FinishedRequest(content: request, photoIds: photoIds, changedCount: after.count)
        guard !after.isEmpty else { return TagChange(id: nil, changedCount: 0, photoTags: tags(of: photoIds)) }
        record(changeId, before: try currentValues(of: after), after: after)
        _ = try write(after)
        return TagChange(id: changeId, changedCount: after.count, photoTags: tags(of: photoIds))
    }

    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion {
        let tagIds = Set(confirmed.map(\.id))
        guard !confirmed.isEmpty, tagIds.count == confirmed.count,
              confirmed.allSatisfy({ $0.tag.status == .temporary && Tag.Kind.creatable.contains($0.tag.kind) })
        else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        if try finishedRequest(changeId, content: confirmed) != nil, var deletion = tagDeletions[changeId] {
            deletion.isUndone = changes[changeId]?.isUndone ?? false
            return deletion
        }
        let missing = tagIds.subtracting(library.tags.map(\.id)).sorted()
        if !missing.isEmpty { throw PhotoRepositoryError.tagNotFound(missing) }
        // 이름이 바뀌었거나 남기기로 했거나 다른 사진에 붙은 태그를 지우면, 사용자가 본 것과 다른 것이 사라진다.
        let changed = confirmed.filter { use in
            library.tags.first { $0.id == use.id } != use.tag
                || Set(library.photoTags.filter { $0.tagId == use.id }.map(\.photoId)) != use.photoIds
        }
        if !changed.isEmpty { throw PhotoRepositoryError.tagsChanged(changed.map(\.id).sorted()) }
        // 화면이 거른 조건을 저장소도 본다. 30일이 안 됐거나 5장 이상 쓴 태그는 지울지 물을 대상이 아니다.
        guard confirmed.allSatisfy({ $0.tag.needsCleanup(photoCount: $0.photoIds.count, at: now()) }) else {
            throw PhotoRepositoryError.invalidRequest
        }
        let deletion = TagDeletion(id: changeId, uses: confirmed)
        try checkNotPurging(deletion.photoIds)

        let after = Dictionary(uniqueKeysWithValues: deletion.photoIds.map { photoId in
            (photoId, Values(tags: Dictionary(uniqueKeysWithValues: confirmed.filter { $0.photoIds.contains(photoId) }.map { ($0.id, false) })))
        })
        changes[changeId] = ChangeRecord(before: try currentValues(of: after), after: after, deletedTags: confirmed.map(\.tag))
        _ = try write(after)
        library.tags.removeAll { tagIds.contains($0.id) }
        finishedRequests[changeId] = FinishedRequest(content: confirmed, photoIds: deletion.photoIds, changedCount: after.count)
        tagDeletions[changeId] = deletion
        return deletion
    }

    func keepTags(_ tagIds: Set<Tag.ID>) async throws -> [Tag] {
        guard !tagIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        let indices = library.tags.indices.filter { tagIds.contains(library.tags[$0].id) }
        let missing = tagIds.subtracting(indices.map { library.tags[$0].id }).sorted()
        if !missing.isEmpty { throw PhotoRepositoryError.tagNotFound(missing) }
        guard indices.allSatisfy({ Tag.Kind.creatable.contains(library.tags[$0].kind) }) else {
            throw PhotoRepositoryError.invalidRequest
        }
        for index in indices { library.tags[index].status = .fixed }
        return indices.map { library.tags[$0] }
    }

    func renamePerson(id: Tag.ID, name: String) async throws -> Tag {
        try await waitForEdit()
        guard let index = library.tags.firstIndex(where: { $0.id == id && $0.kind.isPerson }) else {
            throw PhotoRepositoryError.tagNotFound([id])
        }
        library.tags[index].name = try personName(name, kind: library.tags[index].kind, excluding: id)
        return library.tags[index]
    }

    func createPet(name: String) async throws -> Tag {
        try await waitForEdit()
        let pet = try newPerson(name, kind: .pet)
        library.tags.append(pet)
        return pet
    }

    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws {
        try await waitForEdit()
        switch kind {
        case .hiddenPerson:
            let missing = targetIds.subtracting(library.tags.filter(\.kind.isPerson).map(\.id)).sorted()
            if !missing.isEmpty { throw PhotoRepositoryError.tagNotFound(missing) }
        case .hiddenFace:
            let unnamedIds = Set(library.faces.filter { $0.tagId == nil }.map(\.id))
            guard targetIds.isSubset(of: unnamedIds) else { throw PhotoRepositoryError.facesChanged }
        }
        library.dismissedSuggestions.removeAll { $0.kind == kind && targetIds.contains($0.targetId) }
        if isHidden {
            library.dismissedSuggestions += targetIds.map { DismissedSuggestion(kind: kind, targetId: $0, dismissedAt: .now) }
        }
    }

    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] {
        dismissedCleanupAt.map { DismissedCleanupItem(id: $0, dismissedAt: $1) }
    }

    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws {
        try await waitForEdit()
        switch id.kind {
        case .similarGroup:
            if !library.similarGroups.contains(where: { $0.id == id.targetId }) { throw PhotoRepositoryError.invalidRequest }
        case .copyPair:
            // 서버처럼 없는 짝이면 `copy_pair_not_found`(404)다.
            if !library.copyPairs.contains(where: { $0.targetId == id.targetId }) { throw PhotoRepositoryError.invalidRequest }
        case .largeVideo, .screenshot, .blogWaiting, .blurry:
            _ = try index(of: id.targetId)
        case .dateSuggestion:
            // 서버처럼 모르는 분류는 400이다. 앱은 이 분류를 폰에만 둔다(`DateSuggestionDismissals`).
            throw PhotoRepositoryError.invalidRequest
        }
        dismissedCleanupAt[id] = isDismissed ? now() : nil
    }

    /// 서버처럼 이미 있는 id는 덮어쓰지 않는다. 기록을 남기지 않아 되돌리지 않는다.
    func addFaces(_ faces: [DetectedFace], changeId: PhotoChange.ID) async throws -> AddedFaces {
        try await waitForEdit()
        guard !faces.isEmpty, Set(faces.map(\.id)).count == faces.count else { throw PhotoRepositoryError.invalidRequest }
        for photoId in Set(faces.map(\.photoId)).sorted() { _ = try index(of: photoId) }
        try checkNotPurging(faces.map(\.photoId))
        var answer = AddedFaces(added: [], skipped: [])
        for face in faces {
            if let index = library.faces.firstIndex(where: { $0.id == face.id }) {
                let existing = library.faces[index]
                // 서버와 같다. 같은 사진에 벡터 없이 있던 얼굴만, 위치가 충분히 겹칠 때 벡터를 채운다.
                if existing.photoId != face.photoId {
                    answer.skipped.append(face.id)
                } else if existing.embedding?.isEmpty != false, !face.embedding.isEmpty {
                    if let box = existing.bbox, Self.isSamePlace(box, face.bbox) {
                        let filled = Face(
                            id: existing.id, photoId: existing.photoId, tagId: existing.tagId, embedding: face.embedding, bbox: box
                        )
                        library.faces[index] = filled
                        answer.filled.append(filled)
                    } else {
                        answer.mismatched.append(face.id)
                    }
                }
                continue
            }
            let new = Face(id: face.id, photoId: face.photoId, tagId: nil, embedding: face.embedding, bbox: face.bbox)
            library.faces.append(new)
            answer.added.append(new)
        }
        return answer
    }

    /// 서버(`POST /similar-groups`)와 같은 규칙으로 바꾼다. 기록을 남기지 않아 되돌리지 않는다.
    func saveSimilarGroups(_ upload: SimilarUpload, changeId: PhotoChange.ID) async throws -> SavedSimilarGroups {
        try await waitForEdit()
        let sent = Set(upload.photoIds)
        let grouped = upload.groups.flatMap { $0.members.map(\.photoId) }
        guard !sent.isEmpty, sent.count == upload.photoIds.count, Set(grouped).count == grouped.count, Set(grouped).isSubset(of: sent),
              upload.groups.allSatisfy({ $0.members.count > 1 && $0.members.count(where: \.keep) == 1 && $0.members.allSatisfy { $0.distance >= 0 } })
        else { throw PhotoRepositoryError.invalidRequest }
        for photoId in upload.photoIds.sorted() { _ = try index(of: photoId) }
        try checkNotPurging(upload.photoIds)

        // 사용자가 정한 묶음(직접 묶거나 손댐, 다시 추천 안 함)과 휴지통 사진은 그대로 둔다.
        // 다시 추천 안 함 묶음도 새 묶음 하나에 휴지통 밖 구성원이 모두 들었고, 그 뒤에 가져온 휴지통 밖의 사진이 함께 있으면 바꾼다(서버의 `RESURFACED`).
        // 그 사진이 직접 묶은 묶음이나 다른 다시 추천 안 함 묶음에 있으면 새 묶음에 들어가지 못해 세지 않는다.
        let dismissed = Dictionary(dismissedCleanupAt.filter { $0.key.kind == .similarGroup }.map { ($0.key.targetId, $0.value) }) { first, _ in first }
        let photoById = Dictionary(library.photos.map { ($0.id, $0) }) { first, _ in first }
        let groupOf = Dictionary(library.similarMembers.map { ($0.photoId, $0.groupId) }) { first, _ in first }
        let staying = Set(library.similarGroups.filter { $0.origin == .manual || dismissed[$0.id] != nil }.map(\.id))
        let resurfaced = Set(upload.groups.flatMap { group in
            let ids = Set(group.members.map(\.photoId))
            return Set(group.members.compactMap { groupOf[$0.photoId] }).filter { id in
                guard let since = dismissed[id] else { return false }
                let whole = library.similarMembers.allSatisfy { member in
                    member.groupId != id || photoById[member.photoId]?.deletedAt != nil || ids.contains(member.photoId)
                }
                return whole && group.members.contains { member in
                    guard let photo = photoById[member.photoId], photo.deletedAt == nil, photo.importedAt > since else { return false }
                    return groupOf[member.photoId].map { !staying.contains($0) } ?? true
                }
            }
        })
        let keptGroups = Set(library.similarGroups.filter {
            $0.origin == .manual || (dismissed[$0.id] != nil && !resurfaced.contains($0.id))
        }.map(\.id))
        let keptPhotos = Set(library.similarMembers.filter { keptGroups.contains($0.groupId) }.map(\.photoId))
        let trashed = Set(library.photos.filter { $0.deletedAt != nil }.map(\.id))
        let left = keptPhotos.union(trashed)
        // 보낸 사진이 한 장이라도 든 자동 묶음은 보내지 않은 구성원까지 통째로 지운다.
        let replaced = Set(library.similarMembers.filter { sent.contains($0.photoId) && !keptGroups.contains($0.groupId) }.map(\.groupId))
        library.similarGroups.removeAll { replaced.contains($0.id) }
        library.similarMembers.removeAll { replaced.contains($0.groupId) }

        var skipped = upload.photoIds.filter { left.contains($0) && !grouped.contains($0) }
        var groups: [SimilarGroup] = []
        var members: [SimilarMember] = []
        for group in upload.groups {
            var placed = group.members.filter { !left.contains($0.photoId) }
            skipped += group.members.filter { left.contains($0.photoId) }.map(\.photoId)
            guard placed.count > 1 else {
                skipped += placed.map(\.photoId)
                continue
            }
            // 남길 사진을 넣지 못했으면 남은 것 중 가장 비슷한 것을 남긴다(서버와 같은 순서).
            if !placed.contains(where: \.keep), let closest = placed.indices.min(by: { (placed[$0].distance, placed[$0].photoId) < (placed[$1].distance, placed[$1].photoId) }) {
                placed[closest] = SimilarUpload.Member(photoId: placed[closest].photoId, distance: placed[closest].distance, keep: true)
            }
            let id = UUID().uuidString.lowercased()
            let keep = placed.first(where: \.keep)!.photoId
            groups.append(SimilarGroup(id: id, stacked: true, coverPhotoId: keep, origin: .auto))
            members += placed.map { SimilarMember(groupId: id, photoId: $0.photoId, distance: $0.distance, keep: $0.keep) }
        }
        library.similarGroups += groups
        library.similarMembers += members
        return SavedSimilarGroups(
            similarGroups: groups, similarMembers: members, removedGroupIds: replaced.sorted(), skippedPhotoIds: skipped
        )
    }

    /// 서버(`/similar-groups/manual`, `PATCH /similar-groups/:id`, `/members/remove`)와 같은 규칙으로 바꾼다.
    func editSimilar(_ edit: SimilarEdit, changeId: PhotoChange.ID) async throws -> SimilarChange {
        try await waitForEdit()
        if let done = similarEdits[changeId] {
            guard done.edit == edit else { throw PhotoRepositoryError.changeIdReused }
            return done.result
        }
        let groupOf = Dictionary(library.similarMembers.map { ($0.photoId, $0.groupId) }) { first, _ in first }
        func requireGroup(_ id: SimilarGroup.ID) throws {
            guard library.similarGroups.contains(where: { $0.id == id }) else { throw PhotoRepositoryError.invalidRequest }
        }
        func refuseTrashed(_ photoIds: [Photo.ID]) throws {
            let trashed = photoIds.filter { id in library.photos.contains { $0.id == id && $0.deletedAt != nil } }.sorted()
            if !trashed.isEmpty { throw PhotoRepositoryError.photoTrashed(trashed) }
        }
        let touched: Set<SimilarGroup.ID>
        var newGroupId: SimilarGroup.ID?
        switch edit {
        case .group(let photoIds, let cover):
            guard Set(photoIds).count == photoIds.count, photoIds.count > 1, photoIds.contains(cover) else {
                throw PhotoRepositoryError.invalidRequest
            }
            for photoId in photoIds { _ = try index(of: photoId) }
            try refuseTrashed(photoIds)
            let id = UUID().uuidString.lowercased()
            newGroupId = id
            touched = Set(photoIds.compactMap { groupOf[$0] }).union([id])
        case .unstack(let groupId):
            try requireGroup(groupId)
            touched = [groupId]
        case .cover(let groupId, let photoId):
            try requireGroup(groupId)
            guard groupOf[photoId] == groupId else { throw PhotoRepositoryError.notInGroup([photoId]) }
            try refuseTrashed([photoId])
            touched = [groupId]
        case .remove(let groupId, let photoId):
            try requireGroup(groupId)
            guard groupOf[photoId] == groupId else { throw PhotoRepositoryError.notInGroup([photoId]) }
            touched = [groupId]
        }
        let before = similarRows(of: touched)

        switch edit {
        case .group(let photoIds, let cover):
            library.similarMembers.removeAll { photoIds.contains($0.photoId) }
            library.similarGroups.append(SimilarGroup(id: newGroupId!, stacked: true, coverPhotoId: cover, origin: .manual))
            library.similarMembers += photoIds.map { SimilarMember(groupId: newGroupId!, photoId: $0, distance: 0, keep: $0 == cover) }
        case .unstack(let groupId):
            updateGroup(groupId) { SimilarGroup(id: $0.id, stacked: false, coverPhotoId: $0.coverPhotoId, origin: $0.stacked ? .manual : $0.origin) }
        case .cover(let groupId, let photoId):
            updateGroup(groupId) {
                SimilarGroup(id: $0.id, stacked: $0.stacked, coverPhotoId: photoId, origin: $0.coverPhotoId == photoId ? $0.origin : .manual)
            }
        case .remove(let groupId, let photoId):
            library.similarMembers.removeAll { $0.groupId == groupId && $0.photoId == photoId }
            updateGroup(groupId) { SimilarGroup(id: $0.id, stacked: $0.stacked, coverPhotoId: $0.coverPhotoId, origin: .manual) }
        }
        let removed = settleSimilarGroups(touched)
        let after = similarRows(of: touched)
        let result = SimilarChange(
            id: changeId, edit: edit, groupId: newGroupId, groups: after.groups, members: after.members, removedGroupIds: removed
        )
        similarEdits[changeId] = SimilarRecord(edit: edit, result: result, groupIds: touched, before: before, after: after)
        return result
    }

    private func similarRows(of groupIds: Set<SimilarGroup.ID>) -> (groups: [SimilarGroup], members: [SimilarMember]) {
        (library.similarGroups.filter { groupIds.contains($0.id) }, library.similarMembers.filter { groupIds.contains($0.groupId) })
    }

    private func updateGroup(_ id: SimilarGroup.ID, _ change: (SimilarGroup) -> SimilarGroup) {
        guard let index = library.similarGroups.firstIndex(where: { $0.id == id }) else { return }
        library.similarGroups[index] = change(library.similarGroups[index])
    }

    /// 구성원이 빠진 묶음을 서버(`FIX_GROUPS`)처럼 고친다. 한 장 이하면 없앤다. 대표가 빠졌으면 휴지통에 없는 것,
    /// 남기기로 한 것, 가장 비슷한 것 순으로 다시 고르고, 그다음 남길 사진이 없으면 대표를 남길 사진으로 한다. 없앤 묶음을 준다.
    private func settleSimilarGroups(_ groupIds: Set<SimilarGroup.ID>) -> [SimilarGroup.ID] {
        var removed: [SimilarGroup.ID] = []
        for id in groupIds.sorted() {
            let members = library.similarMembers.filter { $0.groupId == id }
            guard members.count > 1 else {
                library.similarGroups.removeAll { $0.id == id }
                library.similarMembers.removeAll { $0.groupId == id }
                removed.append(id)
                continue
            }
            let trashed = Set(library.photos.filter { $0.deletedAt != nil }.map(\.id))
            let ranked = members.sorted {
                (trashed.contains($0.photoId) ? 1 : 0, $0.keep ? 0 : 1, $0.distance, $0.photoId)
                    < (trashed.contains($1.photoId) ? 1 : 0, $1.keep ? 0 : 1, $1.distance, $1.photoId)
            }
            updateGroup(id) { group in
                guard !members.contains(where: { $0.photoId == group.coverPhotoId }) else { return group }
                return SimilarGroup(id: group.id, stacked: group.stacked, coverPhotoId: ranked[0].photoId, origin: group.origin)
            }
            if !members.contains(where: \.keep), let cover = library.similarGroups.first(where: { $0.id == id })?.coverPhotoId {
                library.similarMembers = library.similarMembers.map {
                    $0.groupId == id && $0.photoId == cover ? SimilarMember(groupId: id, photoId: cover, distance: $0.distance, keep: true) : $0
                }
            }
        }
        return removed
    }

    /// 묶음을 바꾼 것을 되돌린다. 그 뒤에 다룬 묶음이 또 바뀌었으면 되돌리지 않고 그 묶음의 사진으로 `changedLater`를 던진다.
    private func undoSimilar(_ id: PhotoChange.ID, _ record: SimilarRecord) throws -> PhotoChange {
        if record.result.isUndone { throw PhotoRepositoryError.alreadyUndone }
        let now = similarRows(of: record.groupIds)
        let movedIds = Set(record.before.members.map(\.photoId))
        let elsewhere = library.similarMembers.filter { movedIds.contains($0.photoId) && !record.groupIds.contains($0.groupId) }
        guard Set(now.groups) == Set(record.after.groups), Set(now.members) == Set(record.after.members), elsewhere.isEmpty else {
            throw PhotoRepositoryError.changedLater(Set((now.members + record.after.members + elsewhere).map(\.photoId)).sorted())
        }
        library.similarGroups.removeAll { record.groupIds.contains($0.id) }
        library.similarMembers.removeAll { record.groupIds.contains($0.groupId) }
        library.similarGroups += record.before.groups
        library.similarMembers += record.before.members
        similarEdits[id]?.result.isUndone = true
        return PhotoChange(id: id, photos: [])
    }

    /// 서버(`POST /photos/blur`)와 같은 규칙으로 쓴다. 기록을 남기지 않아 되돌리지 않는다.
    func saveBlurScores(_ scores: [BlurScore]) async throws -> [BlurScore] {
        try await waitForEdit()
        guard !scores.isEmpty, scores.count <= 5_000, Set(scores.map(\.id)).count == scores.count,
              scores.allSatisfy({ $0.blurScore.isFinite && $0.blurScore >= 0 })
        else { throw PhotoRepositoryError.invalidRequest }
        let indices = try scores.map { try index(of: $0.id) }
        for (index, score) in zip(indices, scores) { library.photos[index].blurScore = score.blurScore }
        return scores
    }

    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await waitForEdit()
        let edit = PersonRequest.Edit.name(faceIds, name, confirmedCount: confirmedCount)
        if try finishedRequest(changeId, content: edit) != nil, let person = changes[changeId]?.person { return person.result }
        let faces = library.faces.filter { faceIds.contains($0.id) && $0.tagId == nil }
        guard !faces.isEmpty, faces.count == faceIds.count else { throw PhotoRepositoryError.facesChanged }
        let photoIds = Set(faces.map(\.photoId))
        guard confirmedCount == photoIds.count else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: photoIds.count)
        }
        try checkNotPurging(photoIds)
        let tag = switch name {
        case .new(let name): try newPerson(name, kind: .person)
        case .existing(let id): try person(id)
        }
        guard tag.kind == .person else { throw PhotoRepositoryError.invalidRequest }

        // 이미 이 사람의 태그가 있던 사진까지 기록하면, 되돌릴 때 그 태그도 떨어진다.
        let untagged = photoIds.filter { !library.photoTags.contains(PhotoTag(photoId: $0, tagId: tag.id)) }
        let result = PersonChange(id: changeId, tag: tag, faceIds: faceIds, photoIds: untagged)
        try record(
            PersonRequest(edit: edit, result: result),
            after: Dictionary(uniqueKeysWithValues: untagged.map { ($0, Values(tags: [tag.id: true])) })
        )
        if case .new = name { library.tags.append(tag) }
        return result
    }

    /// 서버(`POST /faces/unname`)와 같은 규칙이다. 태그는 그 사람의 얼굴이 하나도 남지 않는 사진에서만 뗀다.
    func unnameFaces(
        _ faceIds: Set<Face.ID>, from tagId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await waitForEdit()
        let edit = PersonRequest.Edit.unname(faceIds, tagId, confirmedCount: confirmedCount)
        if try finishedRequest(changeId, content: edit) != nil, let person = changes[changeId]?.person { return person.result }
        guard !faceIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let tag = try person(tagId)
        let faces = library.faces.filter { faceIds.contains($0.id) && $0.tagId == tagId }
        guard faces.count == faceIds.count else { throw PhotoRepositoryError.facesChanged }
        let photoIds = Set(faces.map(\.photoId))
        guard confirmedCount == photoIds.count else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: photoIds.count)
        }
        try checkNotPurging(photoIds)
        let stillShown = Set(library.faces.filter { $0.tagId == tagId && !faceIds.contains($0.id) }.map(\.photoId))
        let untagged = photoIds.filter {
            !stillShown.contains($0) && library.photoTags.contains(PhotoTag(photoId: $0, tagId: tagId))
        }
        let result = PersonChange(id: changeId, tag: tag, faceIds: faceIds, photoIds: untagged, isUnname: true)
        try record(
            PersonRequest(edit: edit, result: result),
            after: Dictionary(uniqueKeysWithValues: untagged.map { ($0, Values(tags: [tagId: false])) })
        )
        return result
    }

    func mergePerson(
        id: Tag.ID, into otherId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        try await waitForEdit()
        let edit = PersonRequest.Edit.merge(id, into: otherId, confirmedCount: confirmedCount)
        if try finishedRequest(changeId, content: edit) != nil, let person = changes[changeId]?.person { return person.result }
        let merged = try person(id)
        let tag = try person(otherId)
        guard id != otherId, merged.kind == tag.kind else { throw PhotoRepositoryError.invalidRequest }
        let photoIds = Set(library.photoTags.filter { $0.tagId == id }.map(\.photoId))
        guard confirmedCount == photoIds.count else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: photoIds.count)
        }
        try checkNotPurging(photoIds)

        let hidden = library.dismissedSuggestions.filter { $0.kind == .hiddenPerson && $0.targetId == id }
        let result = PersonChange(
            id: changeId, tag: tag, faceIds: Set(library.faces.filter { $0.tagId == id }.map(\.id)),
            photoIds: photoIds, merged: merged, wasMergedHidden: !hidden.isEmpty
        )
        // 두 사람이 함께 나온 사진은 바꾸기 전 값에 둘 다 남아서, 되돌리면 둘 다 다시 붙는다.
        try record(
            PersonRequest(edit: edit, result: result, hidden: hidden),
            after: Dictionary(uniqueKeysWithValues: photoIds.map { ($0, Values(tags: [id: false, otherId: true])) })
        )
        library.tags.removeAll { $0.id == id }
        library.dismissedSuggestions.removeAll { $0.kind == .hiddenPerson && $0.targetId == id }
        return result
    }

    private func record(_ request: PersonRequest, after: [Photo.ID: Values]) throws {
        let before = try currentValues(of: after)
        _ = try write(after)
        setTag(request.result.isUnname ? nil : request.result.tag.id, of: request.result.faceIds)
        let id = request.result.id
        changes[id] = ChangeRecord(before: before, after: after, person: request)
        finishedRequests[id] = FinishedRequest(content: request.edit, photoIds: Set(after.keys), changedCount: after.count)
    }

    /// 되돌리면 다른 사람의 얼굴을 가져오거나 같은 이름이 둘이 되는지 먼저 본다.
    /// 이름을 뗀 것은 그 뒤에 그 얼굴에 다른 이름을 붙였거나, 그 사람이 합치기로 없어졌으면 되돌리지 않는다.
    private func checkUndo(of change: PersonChange) throws {
        let faces = library.faces.filter { change.faceIds.contains($0.id) }
        let moved = change.isUnname
            ? (library.tags.contains { $0.id == change.tag.id } ? faces.filter { $0.tagId != nil } : faces)
            : faces.filter { $0.tagId != change.tag.id }
        if !moved.isEmpty { throw PhotoRepositoryError.changedLater(Set(moved.map(\.photoId)).sorted()) }
        guard let merged = change.merged else { return }
        if let taken = library.tags.takenPerson(name: merged.name, kind: merged.kind) {
            throw PhotoRepositoryError.tagNameTaken(taken)
        }
    }

    private func undo(_ request: PersonRequest) {
        let change = request.result
        setTag(change.isUnname ? change.tag.id : change.merged?.id, of: change.faceIds)
        if let merged = change.merged {
            library.tags.append(merged)
            library.dismissedSuggestions += request.hidden
        }
        // 그 뒤에 다른 사진이나 얼굴에도 쓴 이름이면 남긴다. 지우면 그 사진의 태그까지 사라진다.
        guard case .name(_, .new, _) = request.edit, !library.photoTags.contains(where: { $0.tagId == change.tag.id }),
              !library.faces.contains(where: { $0.tagId == change.tag.id })
        else { return }
        library.tags.removeAll { $0.id == change.tag.id }
        library.dismissedSuggestions.removeAll { $0.kind == .hiddenPerson && $0.targetId == change.tag.id }
    }

    private func person(_ id: Tag.ID) throws -> Tag {
        guard let person = library.tags.first(where: { $0.id == id && $0.kind.isPerson }) else {
            throw PhotoRepositoryError.tagNotFound([id])
        }
        return person
    }

    private func setTag(_ tagId: Tag.ID?, of faceIds: Set<Face.ID>) {
        for index in library.faces.indices where faceIds.contains(library.faces[index].id) {
            library.faces[index].tagId = tagId
        }
    }

    private func newPerson(_ name: String, kind: Tag.Kind) throws -> Tag {
        Tag(id: UUID().uuidString.lowercased(), kind: kind, name: try personName(name, kind: kind), status: .fixed)
    }

    private func personName(_ name: String, kind: Tag.Kind, excluding id: Tag.ID? = nil) throws -> String {
        let name = Folder.normalizedName(name)
        if name.isEmpty { throw PhotoRepositoryError.tagNameEmpty }
        if name.unicodeScalars.count > 100 { throw PhotoRepositoryError.tagNameTooLong }
        if let taken = library.tags.takenPerson(name: name, kind: kind, excluding: id) { throw PhotoRepositoryError.tagNameTaken(taken) }
        return name
    }

    func editMemo(
        _ edit: AttachmentEdit<Memo>, unchangedFrom seen: Memo?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<Memo> {
        try checkUnchanged(edit, from: seen, in: library.memos)
        return try await editAttachment(
            edit, changeId: changeId, in: \.memos, notFound: PhotoRepositoryError.memoNotFound,
            values: { Values(memos: $0) },
            make: { id, owner, body in
                if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw PhotoRepositoryError.memoEmpty }
                if body.utf16.count > Memo.maxLength { throw PhotoRepositoryError.memoTooLong }
                switch owner {
                case .photo(let photoId):
                    return Memo(id: id, targetKind: .photo, targetId: photoId, body: body, updatedAt: .now)
                case .day(let day):
                    guard DayText.date(of: day)?.gmtDay == day else { throw PhotoRepositoryError.invalidRequest }
                    return Memo(id: id, targetKind: .day, targetId: day, body: body, updatedAt: .now)
                }
            }
        )
    }

    func editLink(
        _ edit: AttachmentEdit<PhotoLink>, unchangedFrom seen: PhotoLink?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<PhotoLink> {
        try checkUnchanged(edit, from: seen, in: library.links)
        return try await editAttachment(
            edit, changeId: changeId, in: \.links, notFound: PhotoRepositoryError.linkNotFound,
            values: { Values(links: $0) },
            make: { id, owner, content in
                guard case .photo(let photoId) = owner else { throw PhotoRepositoryError.invalidRequest }
                guard let url = URL(webAddress: content.address) else { throw PhotoRepositoryError.linkURLInvalid }
                let names = [content.label, content.app].compactMap(\.self)
                guard names.allSatisfy({
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= PhotoLink.maxLabelLength
                }) else { throw PhotoRepositoryError.invalidRequest }
                return PhotoLink(id: id, photoId: photoId, url: url, label: content.label, app: content.app)
            }
        )
    }

    private func checkUnchanged<Item: PhotoAttachment>(_ edit: AttachmentEdit<Item>, from seen: Item?, in items: [Item]) throws {
        guard case .update(let id, _) = edit, let seen, let now = items.first(where: { $0.id == id }), now != seen else { return }
        throw AttachmentChangedElsewhere()
    }

    private func editAttachment<Item: PhotoAttachment>(
        _ edit: AttachmentEdit<Item>, changeId: PhotoChange.ID, in list: WritableKeyPath<MockLibrary, [Item]>,
        notFound: (Item.ID) -> PhotoRepositoryError, values: ([Item.ID: Item?]) -> Values,
        make: (Item.ID, AttachmentOwner, Item.Content) throws -> Item
    ) async throws -> AttachmentChange<Item> {
        try await waitForEdit()
        let items = { (key: String) in self.attached(self.library[keyPath: list], to: [key]) }
        if let finished = try finishedRequest(changeId, content: edit) {
            return AttachmentChange(
                id: finished.changedCount > 0 ? changeId : nil, items: finished.photoIds.flatMap(items),
                isUndone: changes[changeId]?.isUndone ?? false
            )
        }

        func currentOwner(of id: Item.ID) throws -> AttachmentOwner {
            guard let item = library[keyPath: list].first(where: { $0.id == id }) else { throw notFound(id) }
            return item.owner
        }
        let owner: AttachmentOwner
        var after: Values
        switch edit {
        case .add(let target, let content):
            owner = target
            let id = UUID().uuidString.lowercased()
            after = values([id: try make(id, target, content)])
        case .update(let id, let content):
            owner = try currentOwner(of: id)
            after = values([id: try make(id, owner, content)])
        case .remove(let id):
            owner = try currentOwner(of: id)
            after = values([id: nil])
        }
        if case .day = owner { after.isDay = true }
        let key = owner.recordKey
        let before = try currentValues(of: [key: after])
        try checkNotPurging([key])
        let didChange = before != [key: after]
        if didChange {
            record(changeId, before: before, after: [key: after])
            _ = try write([key: after])
        }
        finishedRequests[changeId] = FinishedRequest(content: edit, photoIds: [key], changedCount: didChange ? 1 : 0)
        return AttachmentChange(id: didChange ? changeId : nil, items: items(key))
    }

    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange {
        if let similar = similarEdits[id] { return try undoSimilar(id, similar) }
        if let folders = folderDeletions[id] { return try undoFolderDeletion(id, folders, confirmedCount: confirmedCount) }
        if let blog = blogChanges[id] { return try undoBlogChange(id, blog) }
        if let restore = folderRestores[id] { return try undoFolderRestore(id, restore, confirmedCount: confirmedCount) }
        return try undoRecorded(id, confirmedCount: confirmedCount)
    }

    /// 사진의 기록(`changes`)으로 되돌린다.
    private func undoRecorded(_ id: PhotoChange.ID, confirmedCount: Int?) throws -> PhotoChange {
        guard let change = changes[id] else { throw PhotoRepositoryError.changeNotFound(id) }
        if change.isUndone { throw PhotoRepositoryError.alreadyUndone }
        // 완전히 지운 사진도 나중에 바뀐 것으로 알린다.
        let remaining = change.after.filter { id, values in values.isDay || library.photos.contains { $0.id == id } }
        let current = try currentValues(of: remaining)
        // 그사이에 없어진 사람을 다시 붙이면 이름 없는 태그가 사진에 남는다.
        let tagIds = Set(library.tags.map(\.id))
            .union([change.person?.result.merged?.id].compactMap(\.self))
            .union(change.deletedTags.map(\.id))
        let erased = change.before.filter { $0.value.photo.liveVideo?.key != nil && erasedVideoIds.contains($0.key) }.keys.sorted()
        let changedLater = change.after.keys.filter { photoId in
            var now = current[photoId]
            // 영상을 지우면 끈 시각이 보이지 않지만, 서버는 이걸 나중에 바뀐 것으로 세지 않고 영상이 지워졌다고 답한다.
            if erased.contains(photoId) { now?.photo.liveVideo = change.after[photoId]?.photo.liveVideo }
            return now != change.after[photoId]
                || change.before[photoId]?.tags.contains { $0.value && !tagIds.contains($0.key) } == true
        }.sorted()
        // 서버와 같은 순서로 확인한다.
        if !changedLater.isEmpty { throw PhotoRepositoryError.changedLater(changedLater) }
        try checkNotPurging(change.after.keys)
        if !erased.isEmpty { throw PhotoRepositoryError.liveVideoErased(erased) }
        try Self.confirm(confirmedCount, targetCount: change.after.count)
        if let person = change.person { try checkUndo(of: person.result) }
        // 없앤 뒤에 같은 이름으로 새 태그를 만들었으면, 되살리면 같은 이름이 둘이 된다.
        for tag in change.deletedTags {
            if let taken = library.tags.taken(name: tag.name) { throw PhotoRepositoryError.tagNameTaken(taken) }
        }

        changes[id]?.isUndone = true
        library.tags += change.deletedTags
        // 예전 시각을 그대로 쓰면 30일이 이미 지나 바로 지워질 수 있다.
        let deletedAt = now()
        // 다시 켜기를 되돌리면 다시 끈 것이라, 서버처럼 예전 시각이 아니라 지금부터 30일을 센다.
        let before = change.isRestore ? change.before.mapValues { _ in Values(deletedAt: deletedAt) } : change.before.mapValues { values in
            guard var live = values.photo.liveVideo, live.offAt != nil else { return values }
            live.offAt = deletedAt
            var values = values
            values.photo.liveVideo = live
            return values
        }
        for (id, values) in change.before {
            if values.photo.liveVideo?.offAt != nil, let key = change.after[id]?.photo.liveVideo?.key { offVideoKeys[id] = key }
        }
        let photos = try write(before)
        if let person = change.person { undo(person) }
        let photoIds = Set(change.before.keys)
        let values = change.before.values
        return PhotoChange(
            id: id, photos: photos,
            photoTags: values.contains { !$0.tags.isEmpty } ? tags(of: photoIds) : nil,
            memos: values.contains { !$0.memos.isEmpty } ? attached(library.memos, to: photoIds) : nil,
            links: values.contains { !$0.links.isEmpty } ? attached(library.links, to: photoIds) : nil
        )
    }

    private func record(_ id: PhotoChange.ID, before: [Photo.ID: Values], after: [Photo.ID: Values]) {
        changes[id] = ChangeRecord(before: before, after: after)
    }

    private func tags(of photoIds: Set<Photo.ID>) -> [PhotoTag] {
        library.photoTags.filter { photoIds.contains($0.photoId) }
    }

    private func attached<Item: PhotoAttachment>(_ items: [Item], to photoIds: Set<Photo.ID>) -> [Item] {
        items.filter { photoIds.contains($0.owner.recordKey) }
    }

    /// 서버(`POST /faces`)가 같은 얼굴로 보는 위치. 겹친 넓이를 합친 넓이로 나눈 값(IoU)이 0.5 이상이다.
    private static func isSamePlace(_ a: FaceBox, _ b: FaceBox) -> Bool {
        let width = max(0, min(a.x + a.width, b.x + b.width) - max(a.x, b.x))
        let height = max(0, min(a.y + a.height, b.y + b.height) - max(a.y, b.y))
        let overlap = width * height
        let union = a.width * a.height + b.width * b.height - overlap
        return union > 0 && overlap / union >= 0.5
    }

    private static func confirm(_ confirmedCount: Int?, targetCount: Int) throws {
        guard targetCount <= 1 || confirmedCount == targetCount else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: targetCount)
        }
    }

    private func checkNotPurging(_ photoIds: some Sequence<Photo.ID>) throws {
        let purging = trouble.purgingPhotoIds.intersection(photoIds).sorted()
        if !purging.isEmpty { throw PhotoRepositoryError.photoPurging(purging) }
    }

    private func currentValues(of edits: [Photo.ID: Values]) throws -> [Photo.ID: Values] {
        try edits.reduce(into: [:]) { values, edit in
            let (photoId, edited) = edit
            if edited.isDay {
                values[photoId] = Values(memos: Self.current(edited.memos, in: library.memos), isDay: true)
                return
            }
            let photo = library.photos[try index(of: photoId)]
            values[photoId] = Values(
                photo: photo.currentValues(of: edited.photo),
                deletedAt: edited.deletedAt.map { _ in photo.deletedAt },
                tags: Dictionary(uniqueKeysWithValues: edited.tags.keys.map { tagId in
                    (tagId, library.photoTags.contains(PhotoTag(photoId: photoId, tagId: tagId)))
                }),
                memos: Self.current(edited.memos, in: library.memos),
                links: Self.current(edited.links, in: library.links)
            )
        }
    }

    private func write(_ edits: [Photo.ID: Values]) throws -> [Photo] {
        try edits.compactMap { id, values in
            if values.isDay {
                Self.write(values.memos, to: &library.memos)
                return nil
            }
            let index = try index(of: id)
            let folderBefore = Self.shownFolderId(of: library.photos[index])
            library.photos[index].apply(values.photo)
            if let deletedAt = values.deletedAt {
                library.photos[index].deletedAt = deletedAt
                if deletedAt == nil { purgeStates[id] = nil }
            }
            let folderAfter = Self.shownFolderId(of: library.photos[index])
            if folderBefore != folderAfter { [folderBefore, folderAfter].compactMap(\.self).forEach(touchFolder) }
            library.photoTags.removeAll { $0.photoId == id && values.tags[$0.tagId] != nil }
            Self.write(values.memos, to: &library.memos)
            Self.write(values.links, to: &library.links)
            library.photoTags += values.tags.filter(\.value).map { PhotoTag(photoId: id, tagId: $0.key) }
            return library.photos[index]
        }
    }

    /// 휴지통에 있는 사진은 어느 폴더에도 없는 것으로 본다. 들어가고 나온 것도 폴더에서 사진이 나가고 들어온 것이다.
    private static func shownFolderId(of photo: Photo) -> Folder.ID? { photo.deletedAt == nil ? photo.folderId : nil }

    private func touchFolder(_ id: Folder.ID) {
        guard let index = library.folders.firstIndex(where: { $0.id == id }) else { return }
        library.folders[index].updatedAt = .now
    }

    private static func current<Item: PhotoAttachment>(_ edited: [Item.ID: Item?], in items: [Item]) -> [Item.ID: Item?] {
        Dictionary(uniqueKeysWithValues: edited.keys.map { id in (id, items.first { $0.id == id }) })
    }

    /// 있던 것은 제자리에서 고친다. 되살린 것은 서버처럼 맨 뒤에 붙는다.
    private static func write<Item: PhotoAttachment>(_ edited: [Item.ID: Item?], to items: inout [Item]) {
        for (id, item) in edited {
            let index = items.firstIndex { $0.id == id }
            switch (index, item) {
            case (let index?, let item?): items[index] = item
            case (let index?, nil): items.remove(at: index)
            case (nil, let item?): items.append(item)
            case (nil, nil): break
            }
        }
    }

    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        try await Task.sleep(for: trouble.delay)
        var photos: [Photo] = []
        for photo in library.photos where photoIds.contains(photo.id) && photo.deletedAt == nil {
            let color = color(of: photo.id)
            photos.append(photo.matching(
                try await originals.data(of: photo, color: color), liveVideo: try await originals.liveVideo(of: photo, color: color)
            ))
        }
        return photos
    }

    func copyOriginal(of photo: Photo, to url: URL) async throws {
        if trouble.missingOriginalIds.contains(photo.id) { throw URLError(.notConnectedToInternet) }
        try await originals.data(of: photo, color: color(of: photo.id)).write(to: url)
    }

    func copyLiveVideo(of photo: Photo, to url: URL) async throws {
        if trouble.missingOriginalIds.contains(photo.id) { throw URLError(.notConnectedToInternet) }
        guard let data = try await originals.liveVideo(of: photo, color: color(of: photo.id)) else {
            throw URLError(.fileDoesNotExist)
        }
        try data.write(to: url)
    }

    func exportPresets() async throws -> [ExportPreset] {
        try await Task.sleep(for: trouble.delay)
        return presets
    }

    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset {
        try await waitForEdit()
        return try presets.save(preset, replacing: replacing)
    }

    private func color(of photoId: Photo.ID) -> UIColor { Self.palette[(colorIndexes[photoId] ?? 0) % Self.palette.count] }

    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        if size == .large, trouble.failedLargeThumbnailCount > 0 {
            trouble.failedLargeThumbnailCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        if size == .large { try await Task.sleep(for: trouble.largeThumbnailDelay) }
        let photo = library.photos[try index(of: photoId)]
        let scale = Double(size.maxEdge) / Double(max(photo.width, photo.height))
        let pixelSize = CGSize(
            width: (Double(photo.width) * scale).rounded(),
            height: (Double(photo.height) * scale).rounded()
        )

        let color = color(of: photoId)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))
            if photoId == Self.colorChartId {
                // 무늬가 위아래, 좌우로 달라 돌리고 자른 것이 보여서 아래 표시를 얹지 않는다. 얹으면 색 보정 전후가 섞여 보인다.
                Self.drawColorChart(in: pixelSize)
            } else if photo.editJson != nil {
                // 한 색이면 돌리고 자른 것이 보이지 않아, 편집한 사진은 원본의 왼쪽 위 4분의 1을 어둡게 그린다.
                Self.editMarker.setFill()
                // `fill(_:)`은 덮어쓰기(.copy)라 반투명 색이 바탕과 섞이지 않는다.
                context.fill(CGRect(x: 0, y: 0, width: pixelSize.width / 2, height: pixelSize.height / 2), blendMode: .normal)
            }
            MockText.draw(on: photoId, in: pixelSize)
        }
    }

    private static let editMarker = UIColor(white: 0.1, alpha: 0.35)

    /// 색 보정이 보이게 무늬를 그리는 목데이터 사진(받은 편지함의 6번째). 한 색이면 밝기와 채도를 바꿔도 차이를 알아보기 어렵다.
    static let colorChartId = "photo-06"

    /// 위 절반은 진한 색 일곱 줄, 아래 절반은 검정에서 흰색까지 여덟 칸이다.
    private static func drawColorChart(in size: CGSize) {
        let hues: [UIColor] = [
            UIColor(red: 0.85, green: 0.15, blue: 0.15, alpha: 1), UIColor(red: 0.95, green: 0.55, blue: 0.1, alpha: 1),
            UIColor(red: 0.95, green: 0.85, blue: 0.2, alpha: 1), UIColor(red: 0.2, green: 0.7, blue: 0.3, alpha: 1),
            UIColor(red: 0.2, green: 0.75, blue: 0.8, alpha: 1), UIColor(red: 0.2, green: 0.3, blue: 0.85, alpha: 1),
            UIColor(red: 0.8, green: 0.25, blue: 0.7, alpha: 1),
        ]
        let half = size.height / 2
        for (index, hue) in hues.enumerated() {
            hue.setFill()
            let width = size.width / CGFloat(hues.count)
            UIRectFill(CGRect(x: CGFloat(index) * width, y: 0, width: width.rounded(.up), height: half))
        }
        let steps = 8
        for step in 0..<steps {
            UIColor(white: CGFloat(step) / CGFloat(steps - 1), alpha: 1).setFill()
            let width = size.width / CGFloat(steps)
            UIRectFill(CGRect(x: CGFloat(step) * width, y: half, width: width.rounded(.up), height: size.height - half))
        }
    }

    private func index(of id: Photo.ID) throws -> Int {
        guard let index = library.photos.firstIndex(where: { $0.id == id }) else {
            throw PhotoRepositoryError.photoNotFound(id)
        }
        return index
    }

    /// 시안의 사진 칸 색. 실제 사진이 들어갈 곳이라 `Theme`의 화면 색과 섞지 않는다.
    private static let palette: [UIColor] = [
        0x5DB8BC, 0xE8D9C4, 0xA7C4B5, 0xD8B48C, 0x6E9FA3, 0xE9D9A8,
        0xC9E7E8, 0xC8A58A, 0xB9C7A4, 0xF0D2B4, 0x8FB7BA,
    ].map { (hex: UInt32) in
        UIColor(
            red: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

private extension Date {
    /// 서버는 시각을 초 단위로 비교한다.
    var wholeSeconds: Int { Int(timeIntervalSince1970.rounded(.down)) }
}

private extension AttachmentOwner {
    /// 변경 기록의 사진 id 자리에 넣는 값.
    var recordKey: String {
        switch self {
        case .photo(let photoId): photoId
        case .day(let day): day
        }
    }
}
