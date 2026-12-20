import Observation

/// 저장이 끝난 수정 하나. 사진 전체가 아니라 바꾼 값만 들고 있어, 늦게 온 응답이 그 사이에 바꾼 다른 값을 덮지 않는다.
struct SavedEdit: Sendable {
    let photoId: Photo.ID
    let edits: PhotoEdits
}

/// 저장한 수정을 다시 읽지 않고 바로 반영할 수 있는 값.
protocol PhotoEditable {
    mutating func apply(_ savedEdits: [SavedEdit])
}

/// 사진을 바꾸는 한 곳. 화면마다 따로 읽은 값에 저장한 수정이 빠지지 않게 여기에 모아 둔다.
/// 화면을 떠난 뒤에 끝난 저장도 알려야 해서 사진 정보 화면보다 오래 산다.
@MainActor @Observable
final class PhotoEditor {
    /// 저장한 순서대로. 각 `Loader`는 어디까지 반영했는지 개수로 기억한다.
    private(set) var savedEdits: [SavedEdit] = []
    /// 아직 저장이 확인되지 않은 즐겨찾기. 화면에는 저장된 값보다 이 값을 먼저 보여준다.
    private(set) var unsavedFavorites: [Photo.ID: Bool] = [:]
    private(set) var failedFavoriteIds: Set<Photo.ID> = []
    /// 완전히 지우는 중이라 즐겨찾기를 바꾸지 못한 사진. 다시 시도해도 되지 않아 고른 값은 버리고 알리기만 한다.
    private(set) var purgingFavoriteIds: Set<Photo.ID> = []

    private let repository: any PhotoRepository
    private var savingFavoriteIds: Set<Photo.ID> = []

    init(repository: any PhotoRepository) {
        self.repository = repository
    }

    func save(_ edits: PhotoEdits, for photoId: Photo.ID) async throws {
        _ = try await repository.editPhotos([photoId: edits], confirmedCount: nil)
        savedEdits.append(SavedEdit(photoId: photoId, edits: edits))
    }

    /// 빠르게 여러 번 눌러도 사진마다 한 번에 하나씩만 보내고, 마지막에 고른 값까지 저장한다.
    func setFavorite(_ isFavorite: Bool, for photoId: Photo.ID) {
        unsavedFavorites[photoId] = isFavorite
        failedFavoriteIds.remove(photoId)
        purgingFavoriteIds.remove(photoId)
        guard savingFavoriteIds.insert(photoId).inserted else { return }
        Task {
            await saveFavorite(of: photoId)
            savingFavoriteIds.remove(photoId)
        }
    }

    func retryFavorites() {
        for photoId in failedFavoriteIds {
            guard let isFavorite = unsavedFavorites[photoId] else { continue }
            setFavorite(isFavorite, for: photoId)
        }
    }

    func dismissPurgingNotice() { purgingFavoriteIds = [] }

    private func saveFavorite(of photoId: Photo.ID) async {
        while let choice = unsavedFavorites[photoId] {
            do {
                try await save(PhotoEdits(favorite: choice), for: photoId)
                if unsavedFavorites[photoId] == choice { unsavedFavorites[photoId] = nil }
            } catch PhotoRepositoryError.photoPurging {
                unsavedFavorites[photoId] = nil
                purgingFavoriteIds.insert(photoId)
            } catch {
                // 저장하는 동안 다시 눌렀으면 실패한 값은 이미 필요 없으니 새로 고른 값을 보낸다.
                if unsavedFavorites[photoId] == choice {
                    failedFavoriteIds.insert(photoId)
                    return
                }
            }
        }
    }
}

extension Array: PhotoEditable where Element == Photo {
    mutating func apply(_ savedEdits: [SavedEdit]) {
        let editsById = Dictionary(grouping: savedEdits, by: \.photoId)
        for index in indices {
            for saved in editsById[self[index].id] ?? [] { self[index].apply(saved.edits) }
        }
    }
}
