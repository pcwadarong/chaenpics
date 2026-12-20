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

    /// 사진 한 장에서 바꾼 값. 사진의 값과 태그를 같은 기록에 남겨 같은 방법으로 되돌린다.
    private struct Values: Hashable {
        var photo = PhotoEdits()
        var tags: [Tag.ID: Bool] = [:]
    }

    private struct ChangeRecord {
        let before: [Photo.ID: Values]
        let after: [Photo.ID: Values]
        var isUndone = false
    }

    private var library: MockLibrary
    private var trouble: Trouble
    private var changes: [PhotoChange.ID: ChangeRecord] = [:]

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

    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?) async throws -> PhotoChange {
        try await Task.sleep(for: trouble.delay)
        if trouble.failedEditCount > 0 {
            trouble.failedEditCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        let after = edits.mapValues { Values(photo: $0) }
        let before = try currentValues(of: after)
        try Self.confirm(confirmedCount, targetCount: edits.count)
        try checkNotPurging(edits.keys)
        return PhotoChange(id: record(before: before, after: after), photos: try write(after))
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
        try await Task.sleep(for: trouble.delay)
        if trouble.failedEditCount > 0 {
            trouble.failedEditCount -= 1
            throw URLError(.notConnectedToInternet)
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
        guard !after.isEmpty else { return TagChange(id: nil, changedCount: 0, photoTags: tags(of: photoIds)) }
        let id = record(before: try currentValues(of: after), after: after)
        _ = try write(after)
        return TagChange(id: id, changedCount: after.count, photoTags: tags(of: photoIds))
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
        let hasTags = change.before.values.contains { !$0.tags.isEmpty }
        return PhotoChange(id: id, photos: photos, photoTags: hasTags ? tags(of: Set(change.before.keys)) : nil)
    }

    private func record(before: [Photo.ID: Values], after: [Photo.ID: Values]) -> PhotoChange.ID {
        let id = UUID().uuidString.lowercased()
        changes[id] = ChangeRecord(before: before, after: after)
        return id
    }

    private func tags(of photoIds: Set<Photo.ID>) -> [PhotoTag] {
        library.photoTags.filter { photoIds.contains($0.photoId) }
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
            values[photoId] = Values(
                photo: library.photos[try index(of: photoId)].currentValues(of: edited.photo),
                tags: Dictionary(uniqueKeysWithValues: edited.tags.keys.map { tagId in
                    (tagId, library.photoTags.contains(PhotoTag(photoId: photoId, tagId: tagId)))
                })
            )
        }
    }

    private func write(_ edits: [Photo.ID: Values]) throws -> [Photo] {
        try edits.map { id, values in
            let index = try index(of: id)
            library.photos[index].apply(values.photo)
            library.photoTags.removeAll { $0.photoId == id && values.tags[$0.tagId] != nil }
            library.photoTags += values.tags.filter(\.value).map { PhotoTag(photoId: id, tagId: $0.key) }
            return library.photos[index]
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
