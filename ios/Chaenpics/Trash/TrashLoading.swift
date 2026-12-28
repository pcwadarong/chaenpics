import Foundation
import Observation

/// 비우기를 누른 폴더 칸과 그때 칸에 든 사진. 그 사진이 정말 다 지워지면 칸을 휴지통에서 뺀다(`TrashFolderClearer`).
/// 사진은 비우기를 누른 뒤 24시간이 지나야 지워져서 그때까지 기억한다. 앱을 다시 켜도 이어지게 기기에 둔다.
/// 비우기를 누르지 않은 칸은 사진을 하나씩 꺼내거나 지워 비어도 빼지 않는다. 빈 폴더 모양을 복구할 수 있어야 해서다.
/// `UserDefaults`는 여러 스레드에서 함께 써도 되는 타입이라 `@unchecked`로 둔다(Apple 문서 "Thread Safety").
struct EmptiedTrashFolders: @unchecked Sendable {
    /// 칸마다 다른 버린 변경의 id(`TrashedFolder.changeId`)로 둔다. 칸을 복구하면 목록에서 빠져 잊으므로, 복구를 되돌려 칸이 돌아와도 지난 비우기가 따라가지 않는다.
    private static let key = "trash.emptiedFolderPhotos"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// 버린 변경의 id마다 비우기를 누를 때 칸에 든 사진.
    var marks: [PhotoChange.ID: Set<Photo.ID>] {
        (defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]).mapValues(Set.init)
    }

    var changeIds: Set<PhotoChange.ID> { Set(marks.keys) }

    func add(_ cells: some Sequence<TrashFolderCell>) {
        var marks = marks
        for cell in cells { marks[cell.folder.changeId] = Set(cell.photos.map(\.id)) }
        save(marks)
    }

    /// 서버의 칸 목록에 없는 것은 잊는다. 그사이 복구했거나 이미 뺐다.
    func keep(only listed: some Sequence<TrashedFolder>) {
        let ids = Set(listed.map(\.changeId))
        save(marks.filter { ids.contains($0.key) })
    }

    func remove(_ changeId: PhotoChange.ID) {
        var marks = marks
        marks[changeId] = nil
        save(marks)
    }

    private func save(_ marks: [PhotoChange.ID: Set<Photo.ID>]) {
        defaults.set(marks.mapValues { $0.sorted() }, forKey: Self.key)
    }
}

/// 비우기를 누른 칸의 사진이 정말 다 지워졌으면 칸을 휴지통에서 뺀다(`POST /folders/:id/trash/clear`).
/// 휴지통을 다 읽어 보인 뒤에 따로 보내서 여는 것을 늦추지 않는다. 뺐으면 폴더를 읽는 화면이 다시 읽게 알린다.
///
/// ```
/// 칸 사진 0장, 비우기 표시 있음 ─→ 표시한 사진 중 휴지통 밖에 살아 있는 것?
///     ├─ 있다 ─→ 비우기가 취소됐다(낱장으로 복구). 표시를 지우고 칸을 둔다
///     └─ 없다 ─→ 칸 빼기 ─┬─ 됐다, 이미 없다(404) ─→ 표시를 지운다
///                        ├─ 사진이 다시 들어왔다(409) ─→ 다음 읽기에 다시 본다
///                        └─ 그 밖 ─→ 칸을 두고 `unclearedIds`로 알린다
/// ```
@MainActor @Observable
final class TrashFolderClearer {
    /// 빼지 못한 칸. 다음 읽기 뒤에 다시 보낸다.
    private(set) var unclearedIds: Set<Folder.ID> = []
    /// 보내는 중인 칸. 화면 둘이 같은 목록을 읽어도 한 번만 보낸다.
    @ObservationIgnored private var sending: Set<Folder.ID> = []
    @ObservationIgnored private var running: Task<Void, Never>?
    private let repository: any PhotoRepository
    private let deleter: FolderDeleter
    private let emptied: EmptiedTrashFolders

    init(repository: any PhotoRepository, deleter: FolderDeleter, emptied: EmptiedTrashFolders = EmptiedTrashFolders()) {
        self.repository = repository
        self.deleter = deleter
        self.emptied = emptied
    }

    /// 방금 읽은 휴지통에서 뺄 칸을 찾아 보낸다. 기다리지 않는다.
    func clear(in trash: TrashContents) {
        let folders = trash.folders.map(\.folder)
        emptied.keep(only: folders)
        unclearedIds.formIntersection(folders.map(\.id))
        let marks = emptied.marks
        let due = folders.filter { $0.photoCount == 0 && marks[$0.changeId] != nil && !sending.contains($0.id) }
        guard !due.isEmpty else { return }
        sending.formUnion(due.map(\.id))
        let previous = running
        running = Task {
            await previous?.value
            var changed = false
            for folder in due {
                if await clear(folder, photoIds: marks[folder.changeId] ?? []) { changed = true }
                sending.remove(folder.id)
            }
            if changed { deleter.foldersChanged() }
        }
    }

    /// 보내는 것이 끝날 때까지 기다린다. 시험에서 쓴다.
    func untilIdle() async {
        while let running {
            await running.value
            if self.running == running { self.running = nil }
        }
    }

    /// 칸이 휴지통에서 나갔으면 true.
    private func clear(_ folder: TrashedFolder, photoIds: Set<Photo.ID>) async -> Bool {
        if !photoIds.isEmpty {
            guard let alive = try? await repository.currentPhotos(photoIds) else {
                unclearedIds.insert(folder.id)
                return false
            }
            // 기다리는 동안 낱장으로 복구했다. 서버가 그 사진의 비우기를 취소했으니 칸도 빈 폴더 모양으로 둔다.
            if !alive.isEmpty {
                emptied.remove(folder.changeId)
                return false
            }
        }
        do {
            try await repository.clearTrashedFolder(folder.id)
        } catch PhotoRepositoryError.folderNotFound {
            // 다른 기기나 앞선 요청이 이미 뺐다.
        } catch PhotoRepositoryError.trashFolderNotEmpty {
            // 그사이 사진이 다시 들어왔다. 다음에 읽은 칸의 장 수로 다시 본다.
            return false
        } catch {
            unclearedIds.insert(folder.id)
            return false
        }
        emptied.remove(folder.changeId)
        unclearedIds.remove(folder.id)
        return true
    }
}

extension TrashContents {
    /// 휴지통 화면과 폴더 칸 화면이 함께 읽는 값. 비우기를 요청한 지 24시간이 지난 사진은 지워 달라고 다시 보낸다(`PhotoEditor.finishDuePurges`).
    /// 다 지운 칸을 빼는 일은 보인 뒤에 `TrashFolderClearer`가 한다.
    static func load(from repository: any PhotoRepository, editor: PhotoEditor, now: @Sendable () -> Date = { .now }) async throws -> TrashContents {
        var photos = try await repository.trashedPhotos()
        if await editor.finishDuePurges(in: photos) { photos = try await repository.trashedPhotos() }
        let folders = try await repository.trashedFolders()
        return TrashContents(photos: photos, folders: folders, readAt: now())
    }
}
