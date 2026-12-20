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

    private struct ChangeRecord {
        let before: [Photo.ID: PhotoEdits]
        let after: [Photo.ID: PhotoEdits]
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
        let before = try currentValues(of: edits)
        try Self.confirm(confirmedCount, targetCount: edits.count)
        try checkNotPurging(edits.keys)

        let id = UUID().uuidString.lowercased()
        changes[id] = ChangeRecord(before: before, after: edits)
        return PhotoChange(id: id, photos: try write(edits))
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
        return PhotoChange(id: id, photos: try write(change.before))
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

    private func currentValues(of edits: [Photo.ID: PhotoEdits]) throws -> [Photo.ID: PhotoEdits] {
        try edits.reduce(into: [:]) { values, edit in
            values[edit.key] = library.photos[try index(of: edit.key)].currentValues(of: edit.value)
        }
    }

    private func write(_ edits: [Photo.ID: PhotoEdits]) throws -> [Photo] {
        try edits.map { id, values in
            let index = try index(of: id)
            library.photos[index].apply(values)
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
