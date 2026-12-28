import Foundation

/// 비우기를 누른 폴더 칸. 칸의 사진이 다 지워지면 칸을 휴지통에서 뺀다(`POST /folders/:id/trash/clear`).
/// 사진은 비우기를 누른 뒤 24시간이 지나야 지워져서 그때까지 기억한다. 앱을 다시 켜도 이어지게 기기에 둔다.
/// 비우기를 누르지 않은 칸은 사진을 하나씩 꺼내거나 지워 비어도 빼지 않는다. 빈 폴더 모양을 복구할 수 있어야 해서다.
/// `UserDefaults`는 여러 스레드에서 함께 써도 되는 타입이라 `@unchecked`로 둔다(Apple 문서 "Thread Safety").
struct EmptiedTrashFolders: @unchecked Sendable {
    /// 칸마다 다른 버린 변경의 id(`TrashedFolder.changeId`)로 둔다. 칸을 복구하면 목록에서 빠져 잊으므로, 복구를 되돌려 칸이 돌아와도 지난 비우기가 따라가지 않는다.
    private static let key = "trash.emptiedFolderChanges"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var changeIds: Set<PhotoChange.ID> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    func add(_ folders: some Sequence<TrashedFolder>) {
        save(changeIds.union(folders.map(\.changeId)))
    }

    /// 서버의 칸 목록에 없는 것은 잊는다. 그사이 복구했거나 이미 뺐다.
    func keep(only listed: [TrashedFolder]) {
        save(changeIds.intersection(listed.map(\.changeId)))
    }

    func remove(_ changeId: PhotoChange.ID) {
        save(changeIds.subtracting([changeId]))
    }

    private func save(_ ids: Set<PhotoChange.ID>) {
        defaults.set(ids.sorted(), forKey: Self.key)
    }
}

extension TrashContents {
    /// 휴지통 화면과 폴더 칸 화면이 함께 읽는 값.
    /// 1. 비우기를 요청한 지 24시간이 지난 사진을 지워 달라고 다시 보낸다(`PhotoEditor.finishDuePurges`).
    /// 2. 비우기를 누른 칸 중 사진이 남지 않은 칸을 휴지통에서 뺀다. 못 빼면 칸을 그대로 두고 `unclearedCount`로 알린다.
    static func load(
        from repository: any PhotoRepository, editor: PhotoEditor, emptied: EmptiedTrashFolders, now: @Sendable () -> Date = { .now }
    ) async throws -> TrashContents {
        var photos = try await repository.trashedPhotos()
        if await editor.finishDuePurges(in: photos) { photos = try await repository.trashedPhotos() }
        let folders = try await repository.trashedFolders()
        emptied.keep(only: folders)
        let changeIds = emptied.changeIds
        var listed: [TrashedFolder] = []
        var uncleared = 0
        for folder in folders {
            // 칸의 사진 수는 서버가 같은 순간에 센 값이다. 사진 목록과 칸 목록 사이에 바뀌었으면 서버가 409로 막는다.
            guard folder.photoCount == 0, changeIds.contains(folder.changeId) else {
                listed.append(folder)
                continue
            }
            do {
                try await repository.clearTrashedFolder(folder.id)
                emptied.remove(folder.changeId)
            } catch PhotoRepositoryError.folderNotFound {
                // 다른 기기가 이미 뺐다.
                emptied.remove(folder.changeId)
            } catch {
                // 사진이 다시 들어왔거나 서버에 닿지 못했다. 칸을 두고 다음에 다시 본다.
                listed.append(folder)
                uncleared += 1
            }
        }
        return TrashContents(photos: photos, folders: listed, unclearedCount: uncleared, readAt: now())
    }
}
