import Foundation
import Observation

/// 정리 화면이 읽는 값과 "다시 추천 안 함".
@MainActor @Observable
final class CleanupModel: MoveDestinations {
    let loader: Loader<CleanupContents>
    /// 다시 추천 안 함이나 되돌리기를 저장하는 중인 항목. 목록에서 빼 둔다.
    private(set) var savingIds: Set<CleanupItem.ID> = []
    /// 마지막으로 다시 추천 안 함으로 한 항목. 아래 알림에서 한 번에 되돌린다.
    private(set) var dismissal: [CleanupItem.ID]?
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
        let copies = LastCopyGroups()
        loader = Loader(editor: editor) { try await Self.fetch(from: repository, copies: copies, now: now) }
    }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetch(
        from repository: any PhotoRepository, copies: LastCopyGroups, now: @Sendable () -> Date
    ) async throws -> CleanupContents {
        async let photos = repository.allPhotos()
        async let folders = repository.folders()
        async let members = repository.similarMembers()
        async let dismissed = repository.dismissedCleanupItems()
        async let inboxId = repository.inboxFolderId()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        async let copyGroups = copies.read(from: repository)
        return try await CleanupContents(
            photos: photos, folders: folders, similarMembers: members, dismissed: dismissed,
            tags: tags, photoTags: photoTags, copies: copyGroups, inboxId: inboxId, readAt: now()
        )
    }

    /// 다시 추천 안 함으로 하거나(true) 되돌린다. 누른 항목은 바로 목록에서 빼고 저장은 뒤에서 한다.
    /// 서버가 한 번에 하나씩 받아서 앱이 묶어 보낸다(`maxConcurrentSaves`개씩). 저장하지 못한 것만 목록에 다시 나오고 아래 알림으로 알린다.
    /// 되돌리기 알림은 이번에 저장한 것 모두를 한 번에 되돌린다.
    func setDismissed(_ isDismissed: Bool, _ ids: [CleanupItem.ID]) async {
        let ids = ids.filter { savingIds.insert($0).inserted }
        guard !ids.isEmpty else { return }
        for id in ids { failedChoices[id] = nil }
        if isDismissed { dismissal = nil }
        defer { savingIds.subtract(ids) }
        let targets = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, (isDismissed ? loader.value?.dismissalIds(dismissing: id) : loader.value?.dismissalIds(restoring: id)) ?? [id])
        })
        let results = await Self.forEach(ids, limit: Self.maxConcurrentSaves) { [repository] id in
            // 짝마다 남은 기록을 차례로 지운다. 항목의 id가 맨 뒤라 중간에 실패해도 다시 저장할 수 있다.
            var saved: [CleanupItem.ID] = []
            do {
                for target in targets[id] ?? [id] {
                    try await repository.setDismissed(isDismissed, target)
                    saved.append(target)
                }
            } catch {
                // 사본 묶음은 짝을 모두 함께 바꾼다. 일부만 바뀌면 남은 짝끼리 반쪽 묶음으로 보여서, 바꾼 짝을 되돌려 둔다.
                if id.kind == .copyPair {
                    for target in saved.reversed() { try? await repository.setDismissed(!isDismissed, target) }
                }
                throw error
            }
        }
        let saved = ids.filter { results[$0] == nil }
        loader.update { contents in
            for id in saved {
                for target in targets[id] ?? [id] { contents.setDismissed(target, at: isDismissed ? now() : nil) }
            }
        }
        for id in ids where results[id] != nil { failedChoices[id] = isDismissed }
        if isDismissed, !saved.isEmpty { dismissal = saved }
        if results.values.contains(where: { $0 is PhotoRepositoryError }) {
            // 저장소가 거절했으면 화면의 항목이 이미 없어진 것이다.
            await loader.load()
        } else if !saved.isEmpty {
            // 읽는 중이었으면 그 읽기가 버려져서, 다른 곳에서 바뀐 사진을 놓친다.
            reload()
        }
    }

    /// 마지막으로 다시 추천 안 함으로 한 것을 모두 되돌린다.
    func undoDismissal() {
        guard let dismissal else { return }
        self.dismissal = nil
        Task { await setDismissed(false, dismissal) }
    }

    /// 알림 시간이 다 됐을 때. 그사이 새 알림이 떴으면 그건 두고 그 알림 몫만 닫는다.
    func expireDismissal(_ ids: [CleanupItem.ID]) {
        if dismissal == ids { dismissal = nil }
    }

    /// 한 번에 보내는 요청 수. 서버가 하나씩 받아 수백 개면 차례로 보내기엔 길고, 한꺼번에 보내면 Worker에 몰린다.
    static let maxConcurrentSaves = 4

    /// 실패한 것의 에러. 성공한 것은 들어 있지 않다.
    private nonisolated static func forEach<ID: Hashable & Sendable>(
        _ ids: [ID], limit: Int, _ work: @escaping @Sendable (ID) async throws -> Void
    ) async -> [ID: any Error] {
        await withTaskGroup(of: (ID, (any Error)?).self) { group in
            var failures: [ID: any Error] = [:]
            var next = ids.makeIterator()
            func add() -> Bool {
                guard let id = next.next() else { return false }
                group.addTask {
                    do { try await work(id); return (id, nil) } catch { return (id, error) }
                }
                return true
            }
            for _ in 0..<limit where !add() { break }
            while let (id, error) = await group.next() {
                if let error { failures[id] = error }
                _ = add()
            }
            return failures
        }
    }

    // MARK: 휴지통으로 보내기

    /// 휴지통으로 보내는 중인 사진. 보내기는 옮기기, 그리드 삭제와 같은 줄(`BatchSender`)이 하고, 그동안 목록과 용량에서 뺀다.
    /// 실패하면 빠져 사진이 다시 나오고, 이유와 다시 시도는 `BatchUndoNotice`가 알린다.
    var trashingIds: Set<Photo.ID> { editor.batchSender.trashingIds(shownEditCount: loader.appliedEditCount) }

    /// 보이는 항목을 모두 정리하면 줄어드는 용량. 휴지통으로 보내는 중인 사진은 뺀다.
    var totalBytes: Int? {
        guard loader.value != nil else { return nil }
        let trashing = trashingIds
        return CleanupContents.totalBytes(of: CleanupKind.allCases.flatMap { items($0, hiding: trashing) })
    }

    /// 저장 중이라 숨긴 것을 뺀 항목. 화면, 고르기, 지울 대상 계산이 모두 이 값을 쓴다.
    /// 비슷한 사진 묶음은 저장 중인 구성원과 짝만 빼고, 지울 칸이 남지 않으면 묶음도 뺀다.
    /// 사본 묶음은 남은 짝으로 다시 잇는다. 가운데 사진이 빠지면 둘로 갈라지고, 짝이 남지 않으면 묶음도 뺀다.
    func items(_ kind: CleanupKind) -> [CleanupItem] { items(kind, hiding: trashingIds) }

    /// 줄을 돌아 만드는 `trashingIds`를 항목마다 다시 만들지 않게 한 번 받아 넘긴다.
    private func items(_ kind: CleanupKind, hiding trashing: Set<Photo.ID>) -> [CleanupItem] {
        (loader.value?.items(kind) ?? []).flatMap { shown($0, hiding: trashing) }
    }

    /// 분류마다 보이는 항목. 줄을 돌아 만드는 `trashingIds`를 한 번만 만든다.
    var itemsByKind: [CleanupKind: [CleanupItem]] {
        let trashing = trashingIds
        return Dictionary(uniqueKeysWithValues: CleanupKind.allCases.map { ($0, items($0, hiding: trashing)) })
    }

    /// 항목이 하나라도 있는 분류. 비면 카드를 숨긴다. 저장하는 중이라 잠깐 빈 분류도 숨고, 실패해 돌아오면 카드도 돌아온다.
    /// 아직 읽지 못했을 때도 비어 보이니, 읽은 뒤에만 부른다(`LoadableView` 안).
    /// 사본은 서버가 짝을 다 잇지 못했으면(`isCopyListTruncated`) 묶음이 없어도 보인다. 정리할 것이 없는 것과 다르다.
    static func visibleKinds(_ itemsByKind: [CleanupKind: [CleanupItem]], isCopyListTruncated: Bool = false) -> [CleanupKind] {
        CleanupKind.allCases.filter { itemsByKind[$0]?.isEmpty == false || ($0 == .copyPair && isCopyListTruncated) }
    }

    /// 서버가 사본 짝을 다 잇지 못했다. 정리하면 더 나온다.
    var isCopyListTruncated: Bool { loader.value?.isCopyListTruncated ?? false }

    /// 보고 있던 분류가 비면 남은 첫 분류로 옮긴다. 보던 분류를 따로 바꿔 두지 않아서,
    /// 지우다 실패해 항목이 돌아오면 보던 분류로 다시 돌아간다.
    static func shownKind(preferring kind: CleanupKind, among visible: [CleanupKind]) -> CleanupKind {
        visible.contains(kind) ? kind : visible.first ?? kind
    }

    var dismissedItems: [CleanupItem] {
        (loader.value?.dismissedItems ?? []).compactMap { savingIds.contains($0.id) ? nil : $0 }
    }

    private func shown(_ item: CleanupItem, hiding trashingIds: Set<Photo.ID>) -> [CleanupItem] {
        guard !savingIds.contains(item.id) else { return [] }
        guard item.photos.contains(where: { trashingIds.contains($0.id) }) else { return [item] }
        if item.isCopyGroup { return item.removingCopies(trashingIds) }
        return shownSimilar(item, hiding: trashingIds).map { [$0] } ?? []
    }

    private func shownSimilar(_ item: CleanupItem, hiding trashingIds: Set<Photo.ID>) -> CleanupItem? {
        guard item.keptPhoto != nil else { return nil }
        let photos = item.photos.filter { !trashingIds.contains($0.id) }
        let paired = item.pairedPhotos.filter { !trashingIds.contains($0.id) }
        // 남길 사진까지 지우는 중이면 묶음 전체가 가는 중이다.
        guard let kept = photos.first, kept == item.keptPhoto else { return nil }
        let rest = CleanupItem(id: item.id, photos: photos, keptPhoto: kept, pairedPhotos: paired)
        return rest.defaultCellIds.isEmpty ? nil : rest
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
        let choices = pendingChoices
        for isDismissed in [true, false] {
            let ids = choices.filter { $0.value == isDismissed }.map(\.key)
            if !ids.isEmpty { Task { await setDismissed(isDismissed, ids) } }
        }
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

/// 마지막으로 읽은 사본 묶음. 서버에 닿지 못하면 이것을 보인다. 다른 분류도 오프라인에서는 받아 둔 목록을 보여서 같게 한다.
/// 사본은 `/sync`에 들지 않아 디스크에 두지 않는다. 앱을 새로 켜고 처음부터 오프라인이면 분류가 보이지 않는다.
private actor LastCopyGroups {
    private var last: CopyGroups?

    /// 서버가 이 주소를 모르면(404) nil이고 분류를 숨긴다. 닿지 못한 것 말고 다른 실패는 다른 목록처럼 던진다.
    func read(from repository: any PhotoRepository) async throws -> CopyGroups? {
        do {
            let groups = try await repository.copyGroups()
            last = groups
            return groups
        } catch APIError.unreachable {
            return last
        }
    }
}
