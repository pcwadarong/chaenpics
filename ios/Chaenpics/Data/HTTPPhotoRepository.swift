import UIKit

/// 로컬 서버(`api/`)를 쓰는 저장소. 지금은 뼈대라 받은 편지함 id만 서버에서 받고, 나머지는 `NotConnected`로 실패해
/// 화면은 읽지 못했다는 안내를 보인다. 읽기는 #14의 다음 조각, 쓰기는 그 뒤 조각에서 `client`로 채운다.
struct HTTPPhotoRepository: PhotoRepository {
    /// 아직 서버에 붙이지 않은 요청.
    struct NotConnected: Error, Equatable {
        let request: String
    }

    let client: APIClient

    private func notConnected(_ request: String = #function) -> NotConnected { NotConnected(request: request) }

    func folders() async throws -> [Folder] { throw notConnected() }
    func inboxFolderId() async throws -> Folder.ID {
        struct Inbox: Decodable { let id: Folder.ID }
        return try await client.send(.get, "/folders/inbox", as: Inbox.self).id
    }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder { throw notConnected() }
    func allPhotos() async throws -> [Photo] { throw notConnected() }
    func photos(in folderId: Folder.ID) async throws -> [Photo] { throw notConnected() }
    func photo(id: Photo.ID) async throws -> Photo { throw notConnected() }
    func memos() async throws -> [Memo] { throw notConnected() }
    func tags() async throws -> [Tag] { throw notConnected() }
    func photoTags() async throws -> [PhotoTag] { throw notConnected() }
    func links() async throws -> [PhotoLink] { throw notConnected() }
    func similarGroups() async throws -> [SimilarGroup] { throw notConnected() }
    func similarMembers() async throws -> [SimilarMember] { throw notConnected() }
    func faces() async throws -> [Face] { throw notConnected() }
    func dismissedSuggestions() async throws -> [DismissedSuggestion] { throw notConnected() }

    func editPhotos(
        _ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> PhotoChange { throw notConnected() }

    func trashPhotos(
        _ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange { throw notConnected() }

    func trashedPhotos() async throws -> [TrashedPhoto] { throw notConnected() }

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

    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] { throw notConnected() }
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws { throw notConnected() }

    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange { throw notConnected() }

    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange { throw notConnected() }
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] { throw notConnected() }
    func exportPresets() async throws -> [ExportPreset] { throw notConnected() }

    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset {
        throw notConnected()
    }

    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage { throw notConnected() }
    func copyOriginal(of photo: Photo, to url: URL) async throws { throw notConnected() }
}
