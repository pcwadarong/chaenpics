import UIKit

/// 로컬 서버(`api/`)를 쓰는 저장소. 읽기는 목록 전체를 같은 시점으로 받아 둔 `HTTPLibrarySync`에서 준다.
/// 쓰기와 내보내기 프리셋은 아직 `NotConnected`로 실패해 화면이 저장하거나 읽지 못했다는 안내를 보인다.
struct HTTPPhotoRepository: PhotoRepository {
    /// 아직 서버에 붙이지 않은 요청.
    struct NotConnected: Error, Equatable {
        let request: String
    }

    let client: APIClient
    private let library: HTTPLibrarySync
    private let files: PhotoFileCache

    init(client: APIClient, maxAge: Duration = .seconds(30), files: PhotoFileCache = .standard) {
        self.client = client
        library = HTTPLibrarySync(client: client, maxAge: maxAge)
        self.files = files
    }

    private func notConnected(_ request: String = #function) -> NotConnected { NotConnected(request: request) }

    func folders() async throws -> [Folder] { try await library.current().folders }
    func inboxFolderId() async throws -> Folder.ID {
        struct Inbox: Decodable { let id: Folder.ID }
        return try await client.send(.get, "/folders/inbox", as: Inbox.self).id
    }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder { throw notConnected() }
    func allPhotos() async throws -> [Photo] { try await library.current().photos }

    func photos(in folderId: Folder.ID) async throws -> [Photo] {
        let current = try await library.current()
        guard current.folders.contains(where: { $0.id == folderId }) else {
            throw PhotoRepositoryError.folderNotFound(folderId)
        }
        return current.photos.filter { $0.folderId == folderId }
    }

    /// 목록과 달리 EXIF 원문까지 서버에서 바로 받는다.
    func photo(id: Photo.ID) async throws -> Photo { try await client.send(.get, Self.photoPath(id)) }

    func memos() async throws -> [Memo] { try await library.current().memos }
    func tags() async throws -> [Tag] { try await library.current().tags }
    func photoTags() async throws -> [PhotoTag] { try await library.current().photoTags }
    func links() async throws -> [PhotoLink] { try await library.current().links }
    func similarGroups() async throws -> [SimilarGroup] { try await library.current().similarGroups }
    func similarMembers() async throws -> [SimilarMember] { try await library.current().similarMembers }
    func faces() async throws -> [Face] { try await library.current().faces }
    func dismissedSuggestions() async throws -> [DismissedSuggestion] { try await library.current().hidden }

    func editPhotos(
        _ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> PhotoChange { throw notConnected() }

    func trashPhotos(
        _ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange { throw notConnected() }

    /// 비우기 상태는 `revision`이 그대로여도 서버가 바꾸므로, 받아 둔 목록이 아니라 서버에서 처음부터 다시 받는다.
    func trashedPhotos() async throws -> [TrashedPhoto] {
        for _ in 0..<HTTPLibrarySync.maxAttempts {
            do {
                return try await client.fetchList("/photos/trash", as: TrashItem.self).items.map(\.trashedPhoto)
            } catch is ListChanged {
                continue
            }
        }
        throw ListChanged()
    }

    func restorePhotos(
        _ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange { throw notConnected() }

    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult {
        throw notConnected()
    }

    func createTag(name: String, kind: Tag.Kind) async throws -> Tag { throw notConnected() }

    func editTags(
        _ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TagChange { throw notConnected() }

    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion { throw notConnected() }
    func keepTags(_ tagIds: Set<Tag.ID>) async throws -> [Tag] { throw notConnected() }

    func editMemo(_ edit: AttachmentEdit<Memo>, changeId: PhotoChange.ID) async throws -> AttachmentChange<Memo> {
        throw notConnected()
    }

    func editLink(
        _ edit: AttachmentEdit<PhotoLink>, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<PhotoLink> { throw notConnected() }

    func renamePerson(id: Tag.ID, name: String) async throws -> Tag { throw notConnected() }
    func createPet(name: String) async throws -> Tag { throw notConnected() }

    func mergePerson(
        id: Tag.ID, into otherId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange { throw notConnected() }

    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws {
        throw notConnected()
    }

    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] { try await library.current().dismissed }
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws { throw notConnected() }

    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange { throw notConnected() }

    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange { throw notConnected() }
    /// 내보내기 직전의 값이라 받아 둔 목록이 아니라 한 장씩 서버에 묻는다. 없어졌거나 휴지통에 들어간 사진은 뺀다.
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        try await withThrowingTaskGroup(of: Photo?.self) { group in
            var pending = photoIds.makeIterator()
            var photos: [Photo] = []
            func addNext() {
                guard let id = pending.next() else { return }
                group.addTask {
                    do {
                        let photo: Photo = try await client.send(.get, Self.photoPath(id))
                        return photo.deletedAt == nil ? photo : nil
                    } catch PhotoRepositoryError.photoNotFound {
                        return nil
                    }
                }
            }
            // 수천 장이어도 요청을 한꺼번에 열지 않는다.
            for _ in 0..<6 { addNext() }
            while let photo = try await group.next() {
                if let photo { photos.append(photo) }
                addNext()
            }
            return photos
        }
    }
    func exportPresets() async throws -> [ExportPreset] { throw notConnected() }

    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset {
        throw notConnected()
    }

    /// 한 번 받은 썸네일은 폰에 두고 다시 묻지 않는다. 휴지통에 있는 사진도 준다.
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        let url = files.url(of: photoId, size.file)
        if let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) { return image }
        try files.prepare(size.file)
        try await client.download("\(Self.photoPath(photoId))/\(size.file.rawValue)", to: url)
        guard let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) else {
            // 그림이 아닌 파일을 남겨 두면 다음에도 같은 실패를 캐시에서 꺼낸다.
            try? FileManager.default.removeItem(at: url)
            throw APIError.invalidResponse(status: 200)
        }
        return image
    }

    /// 원본은 크고 내보내기가 끝나면 지우는 사본이라 캐시에 두지 않고 `url`에 바로 받는다.
    func copyOriginal(of photo: Photo, to url: URL) async throws {
        try await client.download("\(Self.photoPath(photo.id))/original", to: url)
    }

    private static func photoPath(_ id: Photo.ID) -> String { "/photos/\(id)" }
}
