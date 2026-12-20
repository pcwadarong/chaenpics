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
        var failedLargeThumbnailCount = 0
        var largeThumbnailDelay = Duration.zero
        /// 서버가 완전히 지우는 중이라고 답할 사진.
        var purgingPhotoIds: Set<Photo.ID> = []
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
    }

    private struct ChangeRecord {
        let before: [Photo.ID: Values]
        let after: [Photo.ID: Values]
        var isUndone = false
    }

    /// 저장한 요청. 같은 id로 다시 오면 또 바꾸지 않는다.
    private struct FinishedRequest {
        let content: AnyHashable
        let photoIds: Set<Photo.ID>
        let changedCount: Int
    }

    /// 사진의 값을 바꾸거나 휴지통으로 보낸 요청의 내용. 장 수까지 같아야 같은 요청이다.
    private enum PhotoRequest: Hashable {
        case edit([Photo.ID: PhotoEdits], confirmedCount: Int?)
        case trash(Set<Photo.ID>, confirmedCount: Int?)
    }

    private var library: MockLibrary
    private var trouble: Trouble
    private var changes: [PhotoChange.ID: ChangeRecord] = [:]
    private var finishedRequests: [PhotoChange.ID: FinishedRequest] = [:]

    init(library: MockLibrary, trouble: Trouble = Trouble()) {
        self.library = library
        self.trouble = trouble
    }

    /// 바꾼 뒤에 휴지통을 비우기 시작한 상황을 흉내 낸다.
    func startPurging(_ photoIds: Set<Photo.ID>) {
        trouble.purgingPhotoIds.formUnion(photoIds)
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

    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        try await waitForEdit()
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

    func trashPhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        guard !photoIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await waitForEdit()
        let request = PhotoRequest.trash(photoIds, confirmedCount: confirmedCount)
        if let finished = try finishedRequest(changeId, content: request) {
            return TrashChange(
                id: finished.changedCount > 0 ? changeId : nil, changedCount: finished.changedCount,
                photos: library.photos.filter { photoIds.contains($0.id) }, isUndone: changes[changeId]?.isUndone ?? false
            )
        }
        let now = Date.now
        let requested = Dictionary(uniqueKeysWithValues: photoIds.map { ($0, Values(deletedAt: now)) })
        let current = try currentValues(of: requested)
        try Self.confirm(confirmedCount, targetCount: photoIds.count)
        try checkNotPurging(photoIds)
        let before = current.filter { $0.value.deletedAt == .some(nil) }
        let after = requested.filter { before[$0.key] != nil }
        if !after.isEmpty { record(changeId, before: before, after: after) }
        finishedRequests[changeId] = FinishedRequest(content: request, photoIds: photoIds, changedCount: after.count)
        _ = try write(after)
        return TrashChange(
            id: after.isEmpty ? nil : changeId, changedCount: after.count,
            photos: library.photos.filter { photoIds.contains($0.id) }
        )
    }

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
        let tag = Tag(id: UUID().uuidString.lowercased(), kind: kind, name: name, status: .temporary)
        library.tags.append(tag)
        return tag
    }

    func editTags(_ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?) async throws -> TagChange {
        guard !photoIds.isEmpty, (1...maxTagsPerEdit).contains(choices.count) else {
            throw PhotoRepositoryError.invalidRequest
        }
        try await waitForEdit()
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
        guard !after.isEmpty else { return TagChange(id: nil, changedCount: 0, photoTags: tags(of: photoIds)) }
        let id = PhotoChange.newId()
        record(id, before: try currentValues(of: after), after: after)
        _ = try write(after)
        return TagChange(id: id, changedCount: after.count, photoTags: tags(of: photoIds))
    }

    func editMemo(_ edit: AttachmentEdit<Memo>, changeId: PhotoChange.ID) async throws -> AttachmentChange<Memo> {
        try await editAttachment(
            edit, changeId: changeId, in: \.memos, notFound: PhotoRepositoryError.memoNotFound,
            values: { Values(memos: $0) },
            make: { id, photoId, body in
                if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw PhotoRepositoryError.memoEmpty }
                if body.utf16.count > Memo.maxLength { throw PhotoRepositoryError.memoTooLong }
                return Memo(id: id, targetKind: .photo, targetId: photoId, body: body, updatedAt: .now)
            }
        )
    }

    func editLink(_ edit: AttachmentEdit<PhotoLink>, changeId: PhotoChange.ID) async throws -> AttachmentChange<PhotoLink> {
        try await editAttachment(
            edit, changeId: changeId, in: \.links, notFound: PhotoRepositoryError.linkNotFound,
            values: { Values(links: $0) },
            make: { id, photoId, content in
                guard let url = URL(webAddress: content.address) else { throw PhotoRepositoryError.linkURLInvalid }
                let names = [content.label, content.app].compactMap(\.self)
                guard names.allSatisfy({
                    !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf16.count <= PhotoLink.maxLabelLength
                }) else { throw PhotoRepositoryError.invalidRequest }
                return PhotoLink(id: id, photoId: photoId, url: url, label: content.label, app: content.app)
            }
        )
    }

    private func editAttachment<Item: PhotoAttachment>(
        _ edit: AttachmentEdit<Item>, changeId: PhotoChange.ID, in list: WritableKeyPath<MockLibrary, [Item]>,
        notFound: (Item.ID) -> PhotoRepositoryError, values: ([Item.ID: Item?]) -> Values,
        make: (Item.ID, Photo.ID, Item.Content) throws -> Item
    ) async throws -> AttachmentChange<Item> {
        try await waitForEdit()
        let items = { (photoId: Photo.ID) in self.library[keyPath: list].filter { $0.attachedPhotoId == photoId } }
        if let finished = try finishedRequest(changeId, content: edit) {
            return AttachmentChange(
                id: finished.changedCount > 0 ? changeId : nil, items: finished.photoIds.flatMap(items),
                isUndone: changes[changeId]?.isUndone ?? false
            )
        }

        func attachedPhotoId(of id: Item.ID) throws -> Photo.ID {
            guard let photoId = library[keyPath: list].first(where: { $0.id == id })?.attachedPhotoId else { throw notFound(id) }
            return photoId
        }
        let photoId: Photo.ID
        let after: Values
        switch edit {
        case .add(let target, let content):
            photoId = target
            let id = UUID().uuidString.lowercased()
            after = values([id: try make(id, target, content)])
        case .update(let id, let content):
            photoId = try attachedPhotoId(of: id)
            after = values([id: try make(id, photoId, content)])
        case .remove(let id):
            photoId = try attachedPhotoId(of: id)
            after = values([id: nil])
        }
        let before = try currentValues(of: [photoId: after])
        try checkNotPurging([photoId])
        let didChange = before != [photoId: after]
        if didChange {
            record(changeId, before: before, after: [photoId: after])
            _ = try write([photoId: after])
        }
        finishedRequests[changeId] = FinishedRequest(content: edit, photoIds: [photoId], changedCount: didChange ? 1 : 0)
        return AttachmentChange(id: didChange ? changeId : nil, items: items(photoId))
    }

    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange {
        guard let change = changes[id] else { throw PhotoRepositoryError.changeNotFound(id) }
        if change.isUndone { throw PhotoRepositoryError.alreadyUndone }
        let current = try currentValues(of: change.after)
        let changedLater = change.after.keys.filter { current[$0] != change.after[$0] }.sorted()
        if !changedLater.isEmpty { throw PhotoRepositoryError.changedLater(changedLater) }
        try checkNotPurging(change.after.keys)
        try Self.confirm(confirmedCount, targetCount: change.after.count)

        changes[id]?.isUndone = true
        let photos = try write(change.before)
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
        items.filter { $0.attachedPhotoId.map(photoIds.contains) ?? false }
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
        try edits.map { id, values in
            let index = try index(of: id)
            let folderBefore = Self.shownFolderId(of: library.photos[index])
            library.photos[index].apply(values.photo)
            if let deletedAt = values.deletedAt { library.photos[index].deletedAt = deletedAt }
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

    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        if size == .large, trouble.failedLargeThumbnailCount > 0 {
            trouble.failedLargeThumbnailCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        if size == .large { try await Task.sleep(for: trouble.largeThumbnailDelay) }
        let index = try index(of: photoId)
        let photo = library.photos[index]
        let scale = Double(size.maxEdge) / Double(max(photo.width, photo.height))
        let pixelSize = CGSize(
            width: (Double(photo.width) * scale).rounded(),
            height: (Double(photo.height) * scale).rounded()
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { context in
            Self.palette[index % Self.palette.count].setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))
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
