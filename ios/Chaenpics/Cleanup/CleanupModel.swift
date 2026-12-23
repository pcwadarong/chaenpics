import Foundation
import Observation

/// 정리 화면이 읽는 값과 "다시 추천 안 함".
@MainActor @Observable
final class CleanupModel: MoveDestinations {
    let loader: Loader<CleanupContents>
    /// 저장하는 중인 항목.
    private(set) var savingIds: Set<CleanupItem.ID> = []
    /// 저장하지 못한 선택. 다시 추천 안 하려던 것은 true, 되돌리려던 것은 false다. 화면에는 저장된 값만 보여준다.
    private var failedChoices: [CleanupItem.ID: Bool] = [:]
    /// 남기기를 저장하는 중인 임시 태그.
    private(set) var keepingTagIds: Set<Tag.ID> = []
    /// 남기기를 저장하지 못한 임시 태그.
    private var failedKeepIds: Set<Tag.ID> = []
    private let repository: any PhotoRepository
    private let editor: PhotoEditor
    private let now: @Sendable () -> Date

    init(repository: any PhotoRepository, editor: PhotoEditor, now: @escaping @Sendable () -> Date = { .now }) {
        self.repository = repository
        self.editor = editor
        self.now = now
        loader = Loader(editor: editor) { try await Self.fetch(from: repository, now: now) }
    }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetch(
        from repository: any PhotoRepository, now: @Sendable () -> Date
    ) async throws -> CleanupContents {
        async let photos = repository.allPhotos()
        async let folders = repository.folders()
        async let members = repository.similarMembers()
        async let dismissed = repository.dismissedCleanupItems()
        async let inboxId = repository.inboxFolderId()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        return try await CleanupContents(
            photos: photos, folders: folders, similarMembers: members, dismissed: dismissed,
            tags: tags, photoTags: photoTags, inboxId: inboxId, readAt: now()
        )
    }

    /// 저장이 끝난 뒤에만 목록에서 빼거나 다시 넣는다.
    func setDismissed(_ isDismissed: Bool, _ id: CleanupItem.ID) async {
        guard savingIds.insert(id).inserted else { return }
        failedChoices[id] = nil
        defer { savingIds.remove(id) }
        let ids = isDismissed ? [id] : loader.value?.dismissalIds(restoring: id) ?? [id]
        do {
            for target in ids { try await repository.setDismissed(isDismissed, target) }
            loader.update { contents in
                for target in ids { contents.setDismissed(target, at: isDismissed ? now() : nil) }
            }
            // 읽는 중이었으면 그 읽기가 버려져서, 다른 곳에서 바뀐 사진을 놓친다.
            reload()
        } catch {
            failedChoices[id] = isDismissed
            // 저장소가 거절했으면 화면의 항목이 이미 없어진 것이다.
            if error is PhotoRepositoryError { await loader.load() }
        }
    }

    /// 다시 읽어 보니 이미 저장됐거나 없어진 항목은 빠진다.
    private var pendingChoices: [CleanupItem.ID: Bool] {
        guard let contents = loader.value else { return failedChoices }
        let shownIds = Set(CleanupKind.allCases.flatMap(contents.items).map(\.id))
        let dismissedIds = Set(contents.dismissedItems.map(\.id))
        return failedChoices.filter { ($0.value ? shownIds : dismissedIds).contains($0.key) }
    }

    var failureMessage: String? {
        let choices = pendingChoices
        let texts = [(true, "다시 추천 안 함"), (false, "다시 추천하기")].compactMap { isDismissed, name in
            let count = choices.count { $0.value == isDismissed }
            return count == 0 ? nil : "\(name) \(count.countText)개"
        }
        let keepCount = pendingKeepIds.count
        let all = texts + (keepCount == 0 ? [] : ["태그 남기기 \(keepCount.countText)개"])
        return all.isEmpty ? nil : all.joined(separator: ", ") + "를 저장하지 못했어요"
    }

    func retry() {
        for (id, isDismissed) in pendingChoices { Task { await setDismissed(isDismissed, id) } }
        let tags = loader.value?.temporaryTags.map(\.tag) ?? []
        for tag in tags where pendingKeepIds.contains(tag.id) { Task { await keep(tag) } }
    }

    func dismissFailures() {
        failedChoices = [:]
        failedKeepIds = []
    }

    /// 지울지 물은 임시 태그를 남긴다. 남기면 고정 태그가 되어 다시 묻지 않는다.
    /// 남기기의 뜻(고정 태그로 바꾼다)은 시안에 없어 소유자가 정한 것이라 여기 한 곳에서만 부른다.
    func keep(_ tag: Tag) async {
        guard keepingTagIds.insert(tag.id).inserted else { return }
        failedKeepIds.remove(tag.id)
        defer { keepingTagIds.remove(tag.id) }
        do {
            editor.record(try await repository.keepTags([tag.id]).map(SavedEdit.newTag))
        } catch PhotoRepositoryError.tagNotFound, PhotoRepositoryError.tagsChanged {
            // 그사이에 없어졌거나, 다른 곳에서 남겼거나 사진이 늘어 지울지 물을 태그가 아니다. 다시 읽어 목록에서 뺀다.
            await loader.load()
        } catch {
            failedKeepIds.insert(tag.id)
        }
    }

    /// 다시 읽어 보니 이미 남았거나 없어진 태그는 빠진다.
    private var pendingKeepIds: Set<Tag.ID> {
        failedKeepIds.intersection(loader.value?.temporaryTags.map(\.id) ?? [])
    }

    func reload() { Task { await loader.load() } }

    var tree: FolderTree? { loader.value?.tree }
    var inboxId: Folder.ID? { loader.value?.inboxId }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await loader.createFolder(name: name, parentId: parentId, in: repository) { $0.addFolder($1) }
    }

    func reloadTree() async { await loader.load() }
}
