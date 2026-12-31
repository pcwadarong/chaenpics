import Foundation
import Observation

/// 저장이 끝난 수정 하나. 사진 전체가 아니라 바꾼 값만 들고 있어, 늦게 온 응답이 그 사이에 바꾼 다른 값을 덮지 않는다.
enum SavedEdit: Sendable {
    case photo(Photo.ID, PhotoEdits)
    /// 붙인 태그는 true, 뗀 태그는 false.
    case tags(Photo.ID, [Tag.ID: Bool])
    /// 새로 만들었거나 이름을 바꾼 태그. 같은 이름이 이미 있어 서버가 알려준 태그일 수도 있다.
    case newTag(Tag)
    /// 없앤 태그. 사진에서 뗀 것은 `tags`로 따로 온다.
    case removedTag(Tag.ID)
    /// 이 사진이나 하루에 딸린 메모 전부. 한 곳의 메모는 앞 요청의 답을 받은 뒤에 다음 것을 보내서, 늦게 온 답이 나중 메모를 덮지 않는다.
    case memos(AttachmentOwner, [Memo])
    /// 링크도 `memos`와 같다.
    case links(AttachmentOwner, [PhotoLink])
    case trashed(Set<Photo.ID>)
    /// 휴지통에서 나온 사진. 화면의 목록에는 없는 사진이라 전체를 담는다.
    case restored([Photo])
    /// 얼굴에 붙인 사람. nil이면 다시 이름 없는 얼굴이다. 인물 탭과 사진 정보의 얼굴 칸이 따로 읽어서 한쪽에서 바꾼 것을 다른 쪽에 알린다.
    case faces(Set<Face.ID>, Tag.ID?)

    static func currentFavorite(of photo: Photo) -> SavedEdit {
        .photo(photo.id, PhotoEdits(favorite: photo.favorite))
    }

    static func currentFolder(of photo: Photo) -> SavedEdit {
        .photo(photo.id, PhotoEdits(folderId: photo.folderId))
    }

    /// 저장소에서 방금 받은 사진의 찍은 시각을 화면에 맞출 때 쓴다.
    static func currentTakenAt(of photo: Photo) -> SavedEdit {
        .photo(photo.id, photo.currentValues(of: PhotoEdits(takenAtOverride: .clear)))
    }

    /// 장소를 빌려 오거나 되돌린 뒤 저장소에서 받은 위치와 장소 이름을 화면에 맞출 때 쓴다.
    static func currentPlace(of photo: Photo) -> SavedEdit {
        .photo(photo.id, photo.currentValues(of: PhotoEdits(locationOverride: .clear, placeDetail: .clear, placeName: .clear)))
    }

    /// 서버가 정규화해 돌려준 편집을 화면에 맞출 때 쓴다. 보낸 글자가 아니라 받은 글자라야 캐시 이름이 서버와 같다.
    static func currentEdit(of photo: Photo) -> SavedEdit {
        .photo(photo.id, PhotoEdits(editJson: photo.editJson.map { .set($0) } ?? .clear))
    }

    static func currentLiveVideo(of photo: Photo) -> SavedEdit {
        .photo(photo.id, PhotoEdits(liveVideo: photo.liveVideo))
    }

    /// 서버가 영상을 이미 지웠다고 알려 온 사진. 다시 켜기 버튼이 사라지고 보통 사진으로 남는다.
    static func liveVideoErased(_ photoIds: [Photo.ID]) -> [SavedEdit] {
        photoIds.map { .photo($0, PhotoEdits(liveVideo: .erased)) }
    }
}

/// 저장한 수정을 다시 읽지 않고 바로 반영할 수 있는 값.
protocol PhotoEditable {
    mutating func apply(_ savedEdits: [SavedEdit])
}

/// 사용자가 확인한 사진과 지금 롤의 사진이 다르다. 아무것도 바꾸지 않았다.
struct RollChangedError: Error {
    let roll: FilmRoll
}

/// 확인한 사진이 그 사이에 빠지거나 늘었거나, 찍은 시각이 달라졌다. 아무것도 바꾸지 않았다.
struct TimeShiftTargetChangedError: Error {
    let target: TimeShiftTarget
}

/// 저장하지 못한 태그가 있어, 먼저 저장해야 하는 일을 하지 않았다.
struct UnsavedTagsError: Error {}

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
    /// 이미 완전히 지워서 즐겨찾기를 저장할 수 없는 사진. 고른 값은 버리고 알리기만 한다.
    private(set) var purgedFavoriteIds: Set<Photo.ID> = []

    /// 사진마다 아직 저장이 확인되지 않은 태그. 붙일 태그는 true, 뗄 태그는 false다. 저장된 값보다 먼저 보여준다.
    private(set) var unsavedTags: [Photo.ID: [Tag.ID: Bool]] = [:]
    private(set) var failedTagPhotoIds: Set<Photo.ID> = []
    /// 완전히 지우는 중이라 태그를 바꾸지 못한 사진. 즐겨찾기처럼 고른 값은 버리고 알리기만 한다.
    private(set) var purgingTagPhotoIds: Set<Photo.ID> = []
    /// 이미 완전히 지워서 태그를 저장할 수 없는 사진. 고른 값은 버리고 알리기만 한다.
    private(set) var purgedTagPhotoIds: Set<Photo.ID> = []
    /// 고른 태그가 없어진 사진. 없어진 태그만 버리고, 같은 사진의 다른 태그는 저장한다.
    private(set) var missingTagPhotoIds: Set<Photo.ID> = []

    /// 아직 되돌리지 않은 한꺼번에 바꾸기. 바꾼 순서대로라, 같은 사진을 여러 번 바꿨으면 마지막 것부터 되돌린다.
    /// 앱을 다시 켜면 비어 있다.
    private(set) var dateChanges: [DateChange] = []

    /// 고른 사진을 바꾼 순서대로. 마지막 것부터 되돌린다.
    private(set) var batchChanges: [BatchChange] = []

    /// 얼굴에 이름을 붙이거나 사람을 합친 순서대로. 마지막 것부터 되돌린다.
    private(set) var personChanges: [PersonChange] = []
    /// 정리 화면에서 지운 임시 태그. 마지막 것을 되돌리기 알림으로 보여준다.
    private(set) var tagDeletions: [TagDeletion] = []

    /// 지운 순서대로.
    private(set) var removedAttachments: [RemovedAttachment] = []

    /// 저장한 묶음 바꾸기. 화면마다 읽어 둔 묶음에 넣는다(`Loader`).
    private(set) var similarSaves: [SimilarSave] = []
    /// 서버에 보내는 중인 폴더 이름. 받아 둔 목록은 답이 온 뒤에야 바뀌어서, 그사이 다시 읽은 값에 얹는다(`Loader`).
    private(set) var unsavedFolderNames: [Folder.ID: UnsavedFolderName] = [:]
    private var folderRenameCount = 0
    /// 아직 되돌리지 않은 묶음 바꾸기. 마지막 것을 탭 아래 되돌리기 알림으로 보여준다.
    private(set) var similarChanges: [SimilarChange] = []
    /// 저장하지 못한 묶음 바꾸기. 탭 아래 알림으로 알리고, 다시 보낼 수 있으면 같은 변경 id로 보낸다.
    private(set) var failedSimilar: FailedSimilarEdit?
    /// 묶음을 바꾸는 중. 그동안 다른 묶음 바꾸기 버튼을 막는다. 앞의 답이 오기 전에 같은 묶음을 또 바꾸면 순서가 꼬인다.
    private(set) var isSavingSimilar = false

    /// 알림에서 되돌리는 중인 변경. 되돌리는 동안 고르기를 시작하거나 새 알림이 와서 알림이 가려져도 끝까지 돌고,
    /// 다시 나타난 알림은 이걸 보고 "되돌리는 중"으로 남는다.
    fileprivate(set) var undoingIds: Set<PhotoChange.ID> = []
    /// 알림에서 되돌리지 못한 것. 알림은 가려지거나 바뀔 수 있어 결과를 여기 두고, 닫을 때까지 `SaveNotices`가 보여준다.
    /// 그래서 되돌리기 알림이 말없이 사라졌다면 되돌린 것이다.
    fileprivate(set) var undoFailures: [UndoFailure] = []

    /// 확인을 마친 옮기기와 삭제를 뒤에서 차례로 보낸다. 화면을 떠나도 끝까지 보내야 해서 편집기가 들고 있다.
    @ObservationIgnored private(set) lazy var batchSender = BatchSender(editor: self)
    /// 폴더 지우기를 고르고 뒤에서 보낸다. 화면을 떠나도 끝까지 보내야 해서 편집기가 들고 있다.
    @ObservationIgnored private(set) lazy var folderDeleter = FolderDeleter(repository: repository)
    /// 여행 폴더의 블로그 글 주소를 보내고 되돌린다.
    @ObservationIgnored private(set) lazy var folderBlogLinker = FolderBlogLinker(repository: repository)
    /// 휴지통의 폴더 칸을 복구한다. 화면을 떠나도 끝까지 보내야 해서 편집기가 들고 있다.
    @ObservationIgnored private(set) lazy var folderRestorer = TrashFolderRestorer(repository: repository, deleter: folderDeleter)
    /// 비우기를 마친 폴더 칸을 휴지통에서 뺀다. 휴지통 화면 둘이 같은 칸을 두 번 보내지 않게 편집기가 들고 있다.
    @ObservationIgnored private(set) lazy var trashFolderClearer = TrashFolderClearer(repository: repository, deleter: folderDeleter)

    private let repository: any PhotoRepository
    private var favoriteSaves: [Photo.ID: Task<Void, Never>] = [:]
    private var tagSaves: [Photo.ID: Task<Void, Never>] = [:]

    init(repository: any PhotoRepository) {
        self.repository = repository
    }

    /// 다른 곳에서 저장한 수정을 모든 화면에 알린다.
    func record(_ edits: [SavedEdit]) { savedEdits += edits }

    func save(_ edits: PhotoEdits, for photoId: Photo.ID) async throws {
        try await save(edits, for: [photoId], confirmedCount: nil)
    }

    /// 같은 수정을 한 번에 보낸다. RAW와 함께 찍은 사진의 날짜가 한쪽만 바뀌어 그리드에서 두 칸으로 갈라지지 않게 한다.
    /// `confirmedCount`는 화면에 보여준 장 수다. 여러 장인데 대상 수와 다르면 저장소가 거절한다(AGENTS.md 0번 6항).
    func save(_ edits: PhotoEdits, for photoIds: [Photo.ID], confirmedCount: Int?) async throws {
        _ = try await repository.editPhotos(
            Dictionary(uniqueKeysWithValues: photoIds.map { ($0, edits) }), confirmedCount: confirmedCount
        )
        savedEdits += photoIds.map { .photo($0, edits) }
    }

    /// 편집 화면이 고친 편집을 저장한다. 사진은 화면이 들어올 때 받은 id 하나이고, `seen`은 그때 본 편집이다.
    /// 저장하면 탭 아래 되돌리기 알림에 남는다. 409면 서버의 지금 값을 모든 화면에 알리고 그대로 던진다.
    /// 답을 못 받아 다시 누를 때는 같은 `changeId`로 부른다. 앞의 시도가 저장됐으면 서버가 그 결과를 다시 준다.
    func saveEdit(_ editJson: String?, of photo: Photo, seen: String?, changeId: PhotoChange.ID) async throws {
        let change: PhotoChange
        do {
            change = try await repository.saveEdit(editJson, of: photo.id, seen: seen, changeId: changeId)
        } catch PhotoRepositoryError.editConflict(let photoId, let current) {
            savedEdits.append(.photo(photoId, PhotoEdits(editJson: current.map { .set($0) } ?? .clear)))
            throw PhotoRepositoryError.editConflict(photoId, current: current)
        }
        savedEdits += change.photos.map(SavedEdit.currentEdit)
        guard let id = change.id, !change.isUndone else { return }
        batchChanges.append(BatchChange(
            id: id, action: .edit(reverted: editJson == nil), count: 1, fileNames: [photo.id: photo.fileName]
        ))
    }

    /// 롤의 사진 전부를 `day`로 옮긴다. 시각은 사진마다 그대로 둔다.
    /// 화면이 들고 있던 사진은 그 사이에 휴지통으로 갔거나 늘었을 수 있어, 바꾸기 직전에 다시 읽어 확인한 사진과 맞춰 본다.
    func moveRoll(of photoId: Photo.ID, to day: Date, confirmed: FilmRoll) async throws {
        // 롤에 새로 들어온 사진은 고른 사진에 없어 한 장씩 물어서는 모른다. 목록 전체를 다시 받는다.
        try await repository.syncLibrary()
        let rolls = FilmRoll.grouped(try await repository.allPhotos())
        guard let roll = rolls.first(where: { $0.photoIds.contains(photoId) }) else {
            throw PhotoRepositoryError.photoNotFound(photoId)
        }
        guard roll.photoIds == confirmed.photoIds else { throw RollChangedError(roll: roll) }

        try await change(roll.photos, rollNo: roll.rollNo, action: .day(DayText.dotted(day.gmtDay))) { $0.takenAtMoved(to: day) }
    }

    /// 사진마다 지금 보이는 시각에서 같은 만큼 민다.
    /// 저장된 뒤에 응답만 받지 못하고 다시 누르면 두 번 밀린다. 그래서 사진뿐 아니라 시각도 확인한 값과 맞춰 본다.
    func shiftTime(of confirmed: TimeShiftTarget, byMinutes minutes: Int) async throws {
        let latest: [Photo]
        if confirmed.rollNo == nil {
            latest = try await repository.currentPhotos(Set(confirmed.photos.map(\.id)))
        } else {
            // `moveRoll`과 같다.
            try await repository.syncLibrary()
            latest = try await repository.allPhotos()
        }
        let target = try confirmed.refreshed(from: latest)
        guard target.takenAtById == confirmed.takenAtById else {
            // 화면도 예전 시각을 들고 있었다는 뜻이라 방금 읽은 값으로 맞춘다.
            savedEdits += target.photos.map(SavedEdit.currentTakenAt)
            throw TimeShiftTargetChangedError(target: target)
        }
        try await change(target.photos, rollNo: target.rollNo, action: .shift(minutes: minutes)) {
            $0.takenAtShifted(byMinutes: minutes)
        }
    }

    /// 기록 하나로 저장해 한 번에 되돌릴 수 있게 한다. `photos`는 확인한 사진과 같은지 맞춰 본 뒤에 넘긴다.
    private func change(
        _ photos: [Photo], rollNo: String?, action: DateChange.Action,
        takenAt: (Photo) -> PhotoEdits.Override<Date>
    ) async throws {
        let edits = photos.map { ($0.id, PhotoEdits(takenAtOverride: takenAt($0))) }
        let change = try await repository.editPhotos(
            Dictionary(uniqueKeysWithValues: edits), confirmedCount: photos.count
        )
        savedEdits += edits.map(SavedEdit.photo)
        // 바꾼 것이 없어 기록이 없거나, 다시 보낸 끝에 이미 되돌려진 것이면 되돌리기를 보이지 않는다.
        guard let id = change.id, !change.isUndone else { return }
        dateChanges.append(DateChange(id: id, rollNo: rollNo, photoIds: Set(photos.map(\.id)), action: action))
    }

    /// 이 사진에서 되돌릴 수 있는 가장 나중의 한꺼번에 바꾸기.
    func lastDateChange(of photoId: Photo.ID) -> DateChange? {
        dateChanges.last { $0.photoIds.contains(photoId) }
    }

    func undo(_ change: DateChange) async throws {
        let photos: [Photo]
        do {
            photos = try await repository.undoChange(id: change.id, confirmedCount: change.photoIds.count).photos
        } catch PhotoRepositoryError.alreadyUndone {
            // 되돌린 뒤에 응답만 받지 못한 경우다. 되돌아간 값을 읽어 와야 화면이 예전 날짜로 남지 않는다.
            photos = try await repository.allPhotos().filter { change.photoIds.contains($0.id) }
        }
        savedEdits += photos.map(SavedEdit.currentTakenAt)
        forget(change.id)
    }

    /// 골라서 바꾼 날짜는 화면 아래의 알림과 사진 정보 양쪽에서 되돌릴 수 있다. 한쪽에 남으면 이미 되돌린 것을 또 보여준다.
    private func forget(_ changeId: PhotoChange.ID) {
        dateChanges.removeAll { $0.id == changeId }
        batchChanges.removeAll { $0.id == changeId }
    }

    /// 빠르게 여러 번 눌러도 사진마다 한 번에 하나씩만 보내고, 마지막에 고른 값까지 저장한다.
    func setFavorite(_ isFavorite: Bool, for photoId: Photo.ID) {
        unsavedFavorites[photoId] = isFavorite
        failedFavoriteIds.remove(photoId)
        purgingFavoriteIds.remove(photoId)
        guard favoriteSaves[photoId] == nil else { return }
        favoriteSaves[photoId] = Task {
            await saveFavorite(of: photoId)
            favoriteSaves[photoId] = nil
        }
    }

    func retryFavorites() {
        for photoId in failedFavoriteIds {
            guard let isFavorite = unsavedFavorites[photoId] else { continue }
            setFavorite(isFavorite, for: photoId)
        }
    }

    func dismissPurgingNotice() { purgingFavoriteIds = [] }
    func dismissPurgedFavoriteNotice() { purgedFavoriteIds = [] }

    private func saveFavorite(of photoId: Photo.ID) async {
        while let choice = unsavedFavorites[photoId] {
            do {
                try await save(PhotoEdits(favorite: choice), for: photoId)
                if unsavedFavorites[photoId] == choice { unsavedFavorites[photoId] = nil }
            } catch PhotoRepositoryError.photoPurging {
                unsavedFavorites[photoId] = nil
                purgingFavoriteIds.insert(photoId)
            } catch PhotoRepositoryError.photoNotFound {
                unsavedFavorites[photoId] = nil
                purgedFavoriteIds.insert(photoId)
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

extension PhotoEditor {
    /// 묶음에서 남기려던 사진이 아직 휴지통 밖에 있는지 본다. 남길 사진이 없는 대상이면 읽지 않는다.
    func checkKeptPhoto(of confirmed: BatchTarget) async throws {
        guard !confirmed.keptPhotoIds.isEmpty else { return }
        try requireKeptPhoto(of: confirmed, in: try await repository.currentPhotos(Set(confirmed.keptPhotoIds)))
    }

    private func requireKeptPhoto(of confirmed: BatchTarget, in photos: [Photo]) throws {
        let shownIds = Set(photos.map(\.id))
        let goneIds = Set(confirmed.keptPhotoIds.filter { !shownIds.contains($0) })
        guard !goneIds.isEmpty else { return }
        // 화면의 묶음에서도 빼서, 남은 사진 중에 남길 한 장을 다시 정하게 한다.
        savedEdits.append(.trashed(goneIds))
        throw KeptPhotoGoneError()
    }

    /// 바꾸기 직전에 서버에 다시 물어, 확인한 사진과 바뀔 사진이 하나라도 다르면 `BatchTargetChangedError`를 던진다.
    /// 받아 둔 목록은 다른 기기가 바꾼 것을 늦게 담아(docs/CACHING.md 5-1), 고른 사진만 한 장씩 묻는다.
    /// 태그는 한 장의 답에 붙은 태그가 없어 목록 전체를 다시 받는다.
    func check(_ confirmed: BatchTarget) async throws {
        // 사진 화면에서 누른 별이나 태그가 아직 저장되는 중이면, 나중에 도착해서 고른 값을 덮을 수 있다.
        switch confirmed.action {
        case .favorite: for photo in confirmed.photos { await favoriteSaves[photo.id]?.value }
        case .tags: for photo in confirmed.photos { await tagSaves[photo.id]?.value }
        case .move, .day, .days, .shift, .trash, .restore, .liveVideo, .place: break
        }
        if confirmed.action == .restore {
            let target = confirmed.refreshed(from: try await repository.trashedPhotos().map(\.photo))
            guard target.photos.count == confirmed.photos.count else { throw BatchTargetChangedError(target: target) }
            return
        }
        let isTags = if case .tags = confirmed.action { true } else { false }
        let photoTags: [PhotoTag]
        let photos: [Photo]
        if isTags {
            try await repository.syncLibrary()
            // 두 목록이 다른 시점이면 태그가 이미 바뀐 사진을 바뀔 사진으로 센다.
            (photoTags, photos) = try await SnapshotRead.together { [repository] in
                (try await repository.photoTags(), try await repository.allPhotos())
            }
        } else {
            photoTags = []
            photos = try await repository.currentPhotos(Set(confirmed.photos.map(\.id) + confirmed.keptPhotoIds))
        }
        // 보내기 전의 마지막 읽기라 남길 사진도 여기서 다시 본다. 이 뒤에 없어지는 것은 서버만 막을 수 있다.
        try requireKeptPhoto(of: confirmed, in: photos)
        let target = confirmed.refreshed(from: photos, photoTags: photoTags)
        guard target.isSame(as: confirmed) else {
            // 화면도 예전 값을 들고 있었다는 뜻이라 방금 읽은 값으로 맞춘다.
            savedEdits.append(.trashed(Set(confirmed.photos.map(\.id)).subtracting(target.photos.map(\.id))))
            savedEdits += target.photos.map {
                .photo($0.id, $0.currentValues(
                    of: PhotoEdits(
                        folderId: $0.folderId, favorite: $0.favorite, takenAtOverride: .clear,
                        locationOverride: .clear, placeDetail: .clear, placeName: .clear, liveVideo: $0.liveVideo
                    )
                ))
            }
            showTags(confirmed.tagChoices.keys, of: target.photos.map(\.id), in: photoTags)
            throw BatchTargetChangedError(target: target)
        }
    }

    /// 답을 받지 못한 옮기기나 삭제 뒤에, 그 사진의 지금 값을 서버에 물어 모든 화면에 맞춘다.
    /// 휴지통에 간 사진은 답에 없다(`currentPhotos`). 묻지 못하면 화면은 그대로이고 nil이다.
    func reread(_ target: BatchTarget) async -> [Photo]? {
        let ids = Set(target.photos.map(\.id))
        guard let photos = try? await repository.currentPhotos(ids) else { return nil }
        savedEdits.append(.trashed(ids.subtracting(photos.map(\.id))))
        savedEdits += photos.map(SavedEdit.currentFolder)
        return photos
    }

    /// 답을 받지 못한 장소 넣기를 다시 보내기 전에 그 사진의 지금 값을 서버에 물어 모든 화면에 맞춘다.
    /// 휴지통에 간 사진은 답에 없다. 묻지 못하면 던진다. 모르는 채로 보내면 그사이 생긴 위치를 덮을 수 있다.
    func rereadPlace(_ target: BatchTarget) async throws -> [Photo] {
        let ids = Set(target.photos.map(\.id))
        let photos = try await repository.currentPhotos(ids)
        savedEdits.append(.trashed(ids.subtracting(photos.map(\.id))))
        savedEdits += photos.map(SavedEdit.currentPlace)
        return photos
    }

    /// 고른 사진을 기록 하나로 바꾼다. `check`를 지난 대상을 넘기고, 응답을 받지 못했으면 같은 `changeId`로 다시 부른다.
    func apply(_ target: BatchTarget, changeId: PhotoChange.ID) async throws {
        let photoIds = target.changingIds
        let saved: (id: PhotoChange.ID?, count: Int, isUndone: Bool)
        switch target.action {
        case .favorite(let isOn):
            let change = try await repository.editPhotos(
                Dictionary(uniqueKeysWithValues: photoIds.map { ($0, PhotoEdits(favorite: isOn)) }),
                confirmedCount: photoIds.count, changeId: changeId
            )
            savedEdits += change.photos.map(SavedEdit.currentFavorite)
            // 이미 그 상태라 보내지 않은 사진에도 저장하지 못한 별이 남아 있을 수 있다.
            forgetFailedFavorites(of: Set(target.photos.map(\.id)))
            saved = (change.id, photoIds.count, change.isUndone)
        case .move(let folder):
            let change = try await repository.editPhotos(
                Dictionary(uniqueKeysWithValues: photoIds.map { ($0, PhotoEdits(folderId: folder.id)) }),
                confirmedCount: photoIds.count, changeId: changeId
            )
            savedEdits += change.photos.map(SavedEdit.currentFolder)
            saved = (change.id, photoIds.count, change.isUndone)
        case .tags:
            let choices = target.tagChoices
            let change = try await repository.editTags(
                choices, of: photoIds, confirmedCount: photoIds.count, changeId: changeId
            )
            showTags(choices.keys, of: photoIds, in: change.photoTags)
            forgetFailedTags(choices.keys, of: target.photos.map(\.id))
            saved = (change.id, change.changedCount, change.isUndone)
        case .day(let day):
            saved = try await setTakenAt(of: target, changeId: changeId) { $0.takenAtMoved(to: day) }
        case .days(let days):
            // `changingPhotos`에는 날이 있는 사진만 든다.
            saved = try await setTakenAt(of: target, changeId: changeId) { $0.takenAtMoved(to: days[$0.id] ?? $0.localClock) }
        case .shift(let minutes):
            saved = try await setTakenAt(of: target, changeId: changeId) { $0.takenAtShifted(byMinutes: minutes) }
        case .trash:
            let change: TrashChange
            do {
                change = try await repository.trashPhotos(
                    photoIds, keeping: target.keptGroups, confirmedCount: photoIds.count, changeId: changeId
                )
            } catch let error as PhotoRepositoryError {
                // 서버가 쓰는 순간에 본 남길 사진이 휴지통에 있거나 없다. 아무것도 버리지 않았다.
                // 화면의 묶음에서도 빼서, 남은 사진 중에 남길 한 장을 다시 정하게 한다(`requireKeptPhoto`와 같다).
                let goneIds: [Photo.ID] = switch error {
                case .keptPhotoTrashed(let ids): ids.isEmpty ? target.keptPhotoIds : ids
                case .photoNotFound(let id) where target.keptPhotoIds.contains(id): [id]
                default: []
                }
                guard !goneIds.isEmpty else { throw error }
                savedEdits.append(.trashed(Set(goneIds)))
                throw KeptPhotoGoneError(isRefused: true)
            }
            savedEdits.append(.trashed(Set(change.photos.filter { $0.deletedAt != nil }.map(\.id))))
            saved = (change.id, change.changedCount, change.isUndone)
        case .restore:
            let change = try await repository.restorePhotos(photoIds, confirmedCount: photoIds.count, changeId: changeId)
            savedEdits.append(.restored(change.photos.filter { $0.deletedAt == nil }))
            saved = (change.id, change.changedCount, change.isUndone)
        case .liveVideo(let isOn):
            let change: TrashChange
            do {
                change = try await repository.setLiveVideo(isOn, of: photoIds, confirmedCount: photoIds.count, changeId: changeId)
            } catch PhotoRepositoryError.liveVideoErased(let erasedIds) {
                savedEdits += SavedEdit.liveVideoErased(erasedIds)
                throw PhotoRepositoryError.liveVideoErased(erasedIds)
            }
            savedEdits += change.photos.map(SavedEdit.currentLiveVideo)
            saved = (change.id, change.changedCount, change.isUndone)
        case .place(let place):
            // 답을 잃고 남으면 "다시 보내기"가 위치가 아직 없는지 다시 본다(`PendingChange.fillsEmptyLocation`).
            let change = try await EmptyLocationWrite.$isOn.withValue(true) {
                try await repository.editPhotos(
                    Dictionary(uniqueKeysWithValues: photoIds.map { ($0, place.edits) }),
                    confirmedCount: photoIds.count, changeId: changeId
                )
            }
            savedEdits += change.photos.map(SavedEdit.currentPlace)
            saved = (change.id, photoIds.count, change.isUndone)
        }
        guard let id = saved.id, !saved.isUndone else { return }
        batchChanges.append(BatchChange(
            id: id, action: .batch(target.action), count: saved.count,
            fileNames: Dictionary(uniqueKeysWithValues: target.changingPhotos.map { ($0.id, $0.fileName) })
        ))
        // 사진 정보에도 남긴다. 거기에 앞서 바꾼 롤 날짜만 보이면, 이미 더 바뀐 사진이라 되돌리기가 늘 거절된다.
        let dateAction: DateChange.Action? = switch target.action {
        case .day(let day): .day(DayText.dotted(day.gmtDay))
        case .days: .suggestedDays
        case .shift(let minutes): .shift(minutes: minutes)
        case .favorite, .move, .tags, .trash, .restore, .liveVideo, .place: nil
        }
        if let dateAction {
            dateChanges.append(DateChange(id: id, rollNo: nil, photoIds: photoIds, action: dateAction))
        }
    }

    private func setTakenAt(
        of target: BatchTarget, changeId: PhotoChange.ID, _ takenAt: (Photo) -> PhotoEdits.Override<Date>
    ) async throws -> (id: PhotoChange.ID?, count: Int, isUndone: Bool) {
        let photos = target.changingPhotos
        let change = try await repository.editPhotos(
            Dictionary(uniqueKeysWithValues: photos.map { ($0.id, PhotoEdits(takenAtOverride: takenAt($0))) }),
            confirmedCount: photos.count, changeId: changeId
        )
        savedEdits += change.photos.map(SavedEdit.currentTakenAt)
        return (change.id, photos.count, change.isUndone)
    }

    /// 저장소에서 방금 받은 `photoTags`에 맞춰, 화면의 사진에 이 태그들이 붙고 떨어지게 한다.
    private func showTags(_ tagIds: some Collection<Tag.ID>, of photoIds: some Sequence<Photo.ID>, in photoTags: [PhotoTag]) {
        guard !tagIds.isEmpty else { return }
        let attached = Set(photoTags)
        savedEdits += photoIds.map { photoId in
            .tags(photoId, Dictionary(uniqueKeysWithValues: tagIds.map {
                ($0, attached.contains(PhotoTag(photoId: photoId, tagId: $0)))
            }))
        }
    }

    func undo(_ change: BatchChange) async throws {
        let photos: [Photo]
        var photoTags: [PhotoTag]?
        do {
            let undone = try await repository.undoChange(id: change.id, confirmedCount: change.count)
            photos = undone.photos
            photoTags = undone.photoTags
        } catch PhotoRepositoryError.liveVideoErased(let erasedIds) {
            // 다시 해도 같아서 되돌리기 알림을 없앤다.
            savedEdits += SavedEdit.liveVideoErased(erasedIds)
            forget(change.id)
            throw PhotoRepositoryError.liveVideoErased(erasedIds)
        } catch PhotoRepositoryError.alreadyUndone {
            // 되돌린 뒤에 응답만 받지 못한 경우다.
            let all = change.action == .batch(.restore)
                ? try await repository.trashedPhotos().map(\.photo) : try await repository.allPhotos()
            photos = all.filter { change.fileNames[$0.id] != nil }
        }
        guard case .batch(let action) = change.action else {
            savedEdits += photos.map(SavedEdit.currentEdit)
            return forget(change.id)
        }
        switch action {
        case .favorite: savedEdits += photos.map(SavedEdit.currentFavorite)
        case .move: savedEdits += photos.map(SavedEdit.currentFolder)
        case .tags(let adding, let removing):
            let current = if let photoTags { photoTags } else { try await repository.photoTags() }
            showTags((adding + removing).map(\.id), of: change.fileNames.keys, in: current)
        case .day, .days, .shift: savedEdits += photos.map(SavedEdit.currentTakenAt)
        case .trash: savedEdits.append(.restored(photos.filter { $0.deletedAt == nil }))
        case .restore: savedEdits.append(.trashed(Set(photos.filter { $0.deletedAt != nil }.map(\.id))))
        case .liveVideo: savedEdits += photos.map(SavedEdit.currentLiveVideo)
        case .place: savedEdits += photos.map(SavedEdit.currentPlace)
        }
        forget(change.id)
    }

    /// 되돌리기 알림을 닫으면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func dismissBatchChanges() { batchChanges = [] }

    /// 알림이 저절로 사라질 때. 그사이 새로 바꾼 것이 있으면 그 알림은 남긴다. 앞의 것은 닫을 때처럼 함께 잊는다.
    func expireBatchChange(_ id: PhotoChange.ID) {
        if batchChanges.last?.id == id { dismissBatchChanges() }
    }

    /// 전에 저장하지 못한 별을 다시 저장하면, 방금 고른 값이 예전 값으로 돌아간다.
    private func forgetFailedFavorites(of photoIds: Set<Photo.ID>) {
        for photoId in failedFavoriteIds.intersection(photoIds) { unsavedFavorites[photoId] = nil }
        failedFavoriteIds.subtract(photoIds)
    }

    /// 같은 태그만 잊는다. 이번에 바꾸지 않은 태그는 다시 저장할 수 있게 남긴다.
    private func forgetFailedTags(_ tagIds: some Collection<Tag.ID>, of photoIds: [Photo.ID]) {
        for photoId in failedTagPhotoIds.intersection(photoIds) {
            let left = (unsavedTags[photoId] ?? [:]).filter { !tagIds.contains($0.key) }
            unsavedTags[photoId] = left.isEmpty ? nil : left
            if left.isEmpty { failedTagPhotoIds.remove(photoId) }
        }
    }
}

extension PhotoEditor {
    /// 확인한 사진만 완전히 지운다. 보내기 직전에 휴지통을 다시 읽어, 확인한 사진이 하나라도 달라졌으면 아무것도 지우지 않는다.
    func purge(_ confirmed: PurgeTarget) async throws -> PurgeResult {
        let trashed = try await repository.trashedPhotos()
        let target = confirmed.refreshed(from: trashed)
        guard target.deletedAtById == confirmed.deletedAtById else {
            await forgetPurged(confirmed, notIn: trashed)
            throw PurgeTargetChangedError(target: target)
        }
        do {
            let result = try await repository.purgePhotos(target.deletedAtById, confirmedCount: target.photos.count)
            forgetChanges(of: result.purgedIds)
            return result
        } catch let error as PhotoRepositoryError {
            // 저장소가 거절했으면 하나도 지우지 않은 것이다.
            throw error
        } catch {
            guard let trashed = try? await repository.trashedPhotos() else { throw PurgeUnansweredError(target: confirmed) }
            await forgetPurged(confirmed, notIn: trashed)
            throw PurgeUnansweredError(target: confirmed.refreshed(from: trashed))
        }
    }

    /// "비우기"를 요청한 지 24시간이 지난 사진을 지워 달라고 다시 보낸다. 앱을 열 때와 휴지통을 열 때 부른다.
    /// 서버는 처음 보낸 요청으로는 지우지 않고, 예약 실행이 없는 환경에서는 이 요청이 지우는 유일한 길이다(docs/PLAN.md "휴지통과 영구 삭제").
    /// 장 수는 요청할 때 이미 확인받았다. 지금 읽은 휴지통에서 기한이 지난 사진만 보내서, 그사이 복구한 사진은 빠진다.
    /// 서버는 한 번에 25장까지 지워서 지운 것이 있는 동안 이어서 보낸다. 실패하면 조용히 멈추고 다음에 앱을 열 때 다시 한다.
    /// `read`는 방금 읽은 휴지통이다. 넘기면 첫 차례에 다시 읽지 않는다. 요청을 한 번이라도 보냈으면 true라서, 부른 쪽이 휴지통을 다시 읽는다.
    @discardableResult
    func finishDuePurges(at now: Date = .now, in read: [TrashedPhoto]? = nil) async -> Bool {
        var read = read
        var isSent = false
        /// 이번에 보냈고 더 보내도 줄지 않는 사진. 다음 차례에는 그 뒤의 사진을 보낸다.
        var settledIds: Set<Photo.ID> = []
        for _ in 0..<Self.duePurgeRounds {
            let known = read
            read = nil
            guard let trashed = if let known { known } else { try? await repository.trashedPhotos() } else { return isSent }
            // 잠겨서 남은 사진(`originalRemains`)도 다시 보낸다. 잠금이 풀린 뒤 지울 길이 이것뿐이다.
            // 지우다 멈춰 표시가 남은 사진(`isPurging`)도 보낸다. 서버는 거절하지 않고 건너뛰다가, 표시한 지 1시간이 넘으면 이어받아 지운다.
            // 원본을 찾지 못한 사진은 다시 보내도 같아서 뺀다.
            let due = trashed.filter {
                $0.purgeError != .originalMissing && $0.purgeAfter.map { $0 <= now } == true && !settledIds.contains($0.id)
            }
            let batch = Array(due.prefix(Self.duePurgeBatch))
            guard !batch.isEmpty else { return isSent }
            isSent = true
            guard let result = try? await repository.purgePhotos(PurgeTarget(photos: batch).deletedAtById, confirmedCount: batch.count)
            else { return isSent }
            forgetChanges(of: result.purgedIds)
            // 지운 것이 있고 맡지 않은 것이 남았으면 같은 사진으로 이어서 보낸다.
            if !result.purgedIds.isEmpty, result.notAttemptedCount > 0 { continue }
            // 이 묶음은 더 줄지 않는다. 잠겼거나 지우는 중인 사진이 앞을 채워도 뒤의 사진이 밀리지 않게 넘어간다.
            guard due.count > batch.count else { return isSent }
            settledIds.formUnion(batch.map(\.id))
        }
        return isSent
    }

    /// 앱을 한 번 열 때 이어서 보내는 횟수. 25장씩 200장이다. 남은 것은 다음에 연다.
    private static let duePurgeRounds = 8

    /// 한 요청에 보내는 장 수. 서버의 `MAX_PHOTOS`(api/src/validate.ts)와 같고, 넘으면 서버가 요청 전체를 400으로 거절한다.
    /// 더 작게 자르지 않는 것은, 서버가 받은 사진 안에서 실패한 지 오래된 것부터 맡아 고르게 돌리기 때문이다.
    private static let duePurgeBatch = 5_000

    /// 휴지통에서 없어진 사진은 완전히 지웠거나 다른 곳에서 복구한 것이다. 복구한 사진의 기록까지 잊지 않게 보관함에도 없는지 본다.
    private func forgetPurged(_ confirmed: PurgeTarget, notIn trashed: [TrashedPhoto]) async {
        let goneIds = Set(confirmed.photos.map(\.id)).subtracting(trashed.map(\.id))
        guard !goneIds.isEmpty, let photos = try? await repository.allPhotos() else { return }
        forgetChanges(of: goneIds.subtracting(photos.map(\.id)))
    }

    /// 완전히 지운 사진이 섞인 기록은 저장소가 전부 거절해서, 되돌리기를 보여줘도 할 수 없다.
    private func forgetChanges(of purgedIds: Set<Photo.ID>) {
        batchChanges.removeAll { !purgedIds.isDisjoint(with: $0.fileNames.keys) }
        dateChanges.removeAll { !purgedIds.isDisjoint(with: $0.photoIds) }
        personChanges.removeAll { !purgedIds.isDisjoint(with: $0.photoIds) }
        tagDeletions.removeAll { !purgedIds.isDisjoint(with: $0.photoIds) }
        let purgedOwners = Set(purgedIds.map(AttachmentOwner.photo))
        removedAttachments.removeAll { purgedOwners.contains($0.owner) }
    }
}

extension PhotoEditor {
    /// 만든 태그를 목록에 바로 넣는다. 사진에 붙이는 것은 따로 저장해서, 붙이기만 실패해도 다시 만들지 않는다.
    func createTag(name: String, kind: Tag.Kind) async throws -> Tag {
        do {
            let tag = try await repository.createTag(name: name, kind: kind)
            savedEdits.append(.newTag(tag))
            return tag
        } catch PhotoRepositoryError.tagNameTaken(let tag) {
            // 만든 뒤에 응답만 받지 못했으면 목록에 아직 없는 태그다.
            savedEdits.append(.newTag(tag))
            throw PhotoRepositoryError.tagNameTaken(tag)
        }
    }

    /// 빠르게 이어 눌러도 사진마다 한 번에 하나씩만 보내고, 마지막에 고른 상태까지 저장한다.
    func setTag(_ tagId: Tag.ID, isOn: Bool, for photoId: Photo.ID) {
        unsavedTags[photoId, default: [:]][tagId] = isOn
        purgingTagPhotoIds.remove(photoId)
        missingTagPhotoIds.remove(photoId)
        sendTags(of: photoId)
    }

    func retryTags() {
        for photoId in failedTagPhotoIds { sendTags(of: photoId) }
    }

    /// 저장하지 못했거나 저장하는 중인 태그를 모두 저장하고 나서 끝난다. 하나라도 남으면 `UnsavedTagsError`를 던진다.
    func saveUnsavedTags() async throws {
        retryTags()
        while let save = tagSaves.values.first { await save.value }
        guard unsavedTags.isEmpty else { throw UnsavedTagsError() }
    }

    func dismissPurgingTagNotice() { purgingTagPhotoIds = [] }
    func dismissPurgedTagNotice() { purgedTagPhotoIds = [] }
    func dismissMissingTagNotice() { missingTagPhotoIds = [] }

    /// 확인한 태그를 지우고 화면마다 태그와 사진에서 뺀다. 응답을 받지 못했으면 같은 `changeId`로 다시 부른다.
    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws {
        let deletion = try await repository.deleteTags(confirmed, changeId: changeId)
        showTags(deletion.uses.map(\.id), of: deletion.photoIds, in: [])
        savedEdits += deletion.uses.map { .removedTag($0.id) }
        if !deletion.isUndone, !tagDeletions.contains(where: { $0.id == deletion.id }) { tagDeletions.append(deletion) }
    }

    /// 지운 태그를 되살리고 원래 붙어 있던 사진에 다시 붙인다.
    func undo(_ deletion: TagDeletion) async throws {
        do {
            _ = try await repository.undoChange(id: deletion.id, confirmedCount: deletion.photoIds.count)
        } catch PhotoRepositoryError.alreadyUndone {
            // 되돌린 뒤에 응답만 받지 못한 경우다.
        }
        savedEdits += deletion.uses.map { .newTag($0.tag) }
        let restored = deletion.uses.flatMap { use in use.photoIds.map { PhotoTag(photoId: $0, tagId: use.id) } }
        showTags(deletion.uses.map(\.id), of: deletion.photoIds, in: restored)
        tagDeletions.removeAll { $0.id == deletion.id }
    }

    /// 되돌리기 알림을 닫으면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func dismissTagDeletions() { tagDeletions = [] }

    /// `expireBatchChange`와 같다.
    func expireTagDeletion(_ id: PhotoChange.ID) {
        if tagDeletions.last?.id == id { dismissTagDeletions() }
    }

    func keep(_ change: PersonChange) { personChanges.append(change) }
    func forget(_ change: PersonChange) { personChanges.removeAll { $0.id == change.id } }
    /// 반만 되돌린 이름 떼기를 남은 쪽으로 바꾼다. 알림은 같은 자리에 남아 남은 쪽만 다시 되돌린다.
    func replace(_ change: PersonChange) {
        guard let index = personChanges.firstIndex(where: { $0.id == change.id }) else { return }
        personChanges[index] = change
    }

    /// 되돌리기 알림을 닫으면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func dismissPersonChanges() { personChanges = [] }

    /// `expireBatchChange`와 같다.
    func expirePersonChange(_ id: PhotoChange.ID) {
        if personChanges.last?.id == id { dismissPersonChanges() }
    }

    // MARK: 알림에서 되돌리기


    /// 되돌렸으면 true. 실패는 `undoFailures`에 남긴다. 같은 변경을 되돌리는 중이면 다시 보내지 않는다.
    @discardableResult
    func runUndo(_ id: PhotoChange.ID, prompt: UndoPrompt) async -> Bool {
        guard !undoingIds.contains(id) else { return false }
        undoingIds.insert(id)
        defer { undoingIds.remove(id) }
        let form = UndoForm(laterChange: prompt.laterChange, laterFolderChange: prompt.laterFolderChange)
        let didUndo = await form.undo(with: prompt.undo, fileName: prompt.fileName)
        // 다시 시도하는 동안에도 앞의 실패 알림은 "되돌리는 중"으로 남고, 끝나면 결과로 바뀐다.
        undoFailures.removeAll { $0.id == id }
        if !didUndo { undoFailures.append(UndoFailure(id: id, prompt: prompt, form: form)) }
        return didUndo
    }

    func dismissUndoFailure(_ id: PhotoChange.ID) { undoFailures.removeAll { $0.id == id } }

    private func sendTags(of photoId: Photo.ID) {
        failedTagPhotoIds.remove(photoId)
        guard tagSaves[photoId] == nil else { return }
        tagSaves[photoId] = Task {
            await saveTags(of: photoId)
            tagSaves[photoId] = nil
        }
    }

    private func saveTags(of photoId: Photo.ID) async {
        while let unsaved = unsavedTags[photoId] {
            let choices = Dictionary(uniqueKeysWithValues: unsaved.prefix(maxTagsPerEdit).map { ($0.key, $0.value) })
            do {
                _ = try await repository.editTags(choices, of: [photoId], confirmedCount: nil)
                savedEdits.append(.tags(photoId, choices))
                // 저장하는 동안 다시 누른 태그는 남겨 이어서 보낸다.
                let left = (unsavedTags[photoId] ?? [:]).filter { choices[$0.key] != $0.value }
                unsavedTags[photoId] = left.isEmpty ? nil : left
            } catch PhotoRepositoryError.photoPurging {
                unsavedTags[photoId] = nil
                purgingTagPhotoIds.insert(photoId)
            } catch PhotoRepositoryError.photoNotFound {
                unsavedTags[photoId] = nil
                purgedTagPhotoIds.insert(photoId)
            } catch {
                if case PhotoRepositoryError.tagNotFound(let ids) = error {
                    let left = (unsavedTags[photoId] ?? [:]).filter { !ids.contains($0.key) }
                    if left.count < unsavedTags[photoId]?.count ?? 0 { missingTagPhotoIds.insert(photoId) }
                    unsavedTags[photoId] = left.isEmpty ? nil : left
                }
                if unsavedTags[photoId] == unsaved {
                    failedTagPhotoIds.insert(photoId)
                    return
                }
            }
        }
    }
}

extension PhotoEditor {
    /// 저장한 뒤에 이 사진이나 하루에 딸린 메모 전부를 준다. 이미 없는 메모를 지우면 지운 것으로 본다.
    /// `unchangedFrom`을 주면 그 메모가 그사이 다른 곳에서 바뀌었을 때 보내지 않는다(`AttachmentChangedElsewhere`).
    func saveMemo(
        _ edit: AttachmentEdit<Memo>, of owner: AttachmentOwner, unchangedFrom seen: Memo? = nil, changeId: PhotoChange.ID
    ) async throws -> [Memo] {
        do {
            let change = try await repository.editMemo(edit, unchangedFrom: seen, changeId: changeId)
            savedEdits.append(.memos(owner, change.items))
            if case .remove = edit { keepRemoval(change, .memo, of: owner) }
            return change.items
        } catch PhotoRepositoryError.memoNotFound(let id) {
            // 화면에만 남아 있는 메모다. 다시 읽지 못해도 저장하지 못한 이유는 그대로 알린다.
            if let memos = try? await readMemos(of: owner) { savedEdits.append(.memos(owner, memos)) }
            if edit == .remove(id) { return [] }
            throw PhotoRepositoryError.memoNotFound(id)
        }
    }

    /// `saveMemo`와 같다.
    func saveLink(
        _ edit: AttachmentEdit<PhotoLink>, of owner: AttachmentOwner, unchangedFrom seen: PhotoLink? = nil, changeId: PhotoChange.ID
    ) async throws -> [PhotoLink] {
        do {
            let change = try await repository.editLink(edit, unchangedFrom: seen, changeId: changeId)
            savedEdits.append(.links(owner, change.items))
            if case .remove = edit { keepRemoval(change, .link, of: owner) }
            return change.items
        } catch PhotoRepositoryError.linkNotFound(let id) {
            if let links = try? await readLinks(of: owner) { savedEdits.append(.links(owner, links)) }
            if edit == .remove(id) { return [] }
            throw PhotoRepositoryError.linkNotFound(id)
        }
    }

    /// 이 사진이나 하루에서 되돌릴 수 있는 가장 나중에 지운 것.
    func lastRemoved(_ kind: RemovedAttachment.Kind, of owner: AttachmentOwner) -> RemovedAttachment? {
        removedAttachments.last { $0.owner == owner && $0.kind == kind }
    }

    /// 지운 메모나 링크를 되살린다. 실패는 `removedAttachments`에 남겨서, 화면을 떠났다 와도 다시 누를 수 있다.
    func undo(_ removed: RemovedAttachment) async {
        guard let current = removedAttachments.first(where: { $0.id == removed.id }), current.undo != .sending else { return }
        setUndo(.sending, of: removed.id)
        do {
            let change = try await undoneChange(removed.id)
            // 이미 되돌려졌으면 응답에 목록이 없어서 읽어 온다.
            switch removed.kind {
            case .memo:
                let memos = if let memos = change?.memos { memos } else { try await readMemos(of: removed.owner) }
                savedEdits.append(.memos(removed.owner, memos))
            case .link:
                let links = if let links = change?.links { links } else { try await readLinks(of: removed.owner) }
                savedEdits.append(.links(removed.owner, links))
            }
            removedAttachments.removeAll { $0.id == removed.id }
        } catch PhotoRepositoryError.photoPurging {
            setUndo(.purging, of: removed.id)
        } catch {
            setUndo(.failed, of: removed.id)
        }
    }

    private func undoneChange(_ id: PhotoChange.ID) async throws -> PhotoChange? {
        do {
            return try await repository.undoChange(id: id, confirmedCount: nil)
        } catch PhotoRepositoryError.alreadyUndone {
            return nil
        }
    }

    private func keepRemoval<Item>(_ change: AttachmentChange<Item>, _ kind: RemovedAttachment.Kind, of owner: AttachmentOwner) {
        guard let id = change.id, !change.isUndone else { return }
        removedAttachments.append(RemovedAttachment(id: id, owner: owner, kind: kind))
    }

    private func setUndo(_ undo: RemovedAttachment.Undo, of id: RemovedAttachment.ID) {
        guard let index = removedAttachments.firstIndex(where: { $0.id == id }) else { return }
        removedAttachments[index].undo = undo
    }

    private func readMemos(of owner: AttachmentOwner) async throws -> [Memo] {
        try await repository.memos().filter { $0.owner == owner }
    }

    private func readLinks(of owner: AttachmentOwner) async throws -> [PhotoLink] {
        try await repository.links().filter { $0.owner == owner }
    }
}

extension Array: PhotoEditable where Element == Photo {
    mutating func apply(_ savedEdits: [SavedEdit]) {
        var editsById: [Photo.ID: [PhotoEdits]] = [:]
        func applyEdits() {
            guard !editsById.isEmpty else { return }
            for index in indices {
                for edits in editsById[self[index].id] ?? [] { self[index].apply(edits) }
            }
            editsById = [:]
        }
        for saved in savedEdits {
            switch saved {
            case .photo(let photoId, let edits): editsById[photoId, default: []].append(edits)
            case .trashed(let photoIds): removeAll { photoIds.contains($0.id) }
            case .restored(let photos):
                // 앞의 수정은 되돌아온 사진에 이미 들어 있다. 뒤에 쓰면 예전 값으로 덮는다.
                applyEdits()
                let knownIds = Set(map(\.id))
                append(contentsOf: photos.filter { !knownIds.contains($0.id) })
            case .tags, .newTag, .removedTag, .memos, .links, .faces: break
            }
        }
        applyEdits()
    }
}

/// 저장하지 못한 묶음 바꾸기와 알릴 글.
struct FailedSimilarEdit: Identifiable, Equatable, Sendable {
    let edit: SimilarEdit
    let changeId: PhotoChange.ID
    let message: String
    /// 닿지 못했거나 답을 못 받은 것. 같은 변경 id로 다시 보내면 이미 저장됐어도 또 바꾸지 않는다.
    let canRetry: Bool

    var id: PhotoChange.ID { changeId }
}

extension PhotoEditor {
    /// 묶음을 바로 바꾼다. 사진의 값은 바꾸지 않아 장 수를 확인받지 않고, 저장되면 되돌리기 알림을 띄운다(AGENTS.md 0-6의 예외).
    /// 실패하면 알림(`failedSimilar`)으로 알린다. 저장했으면 true.
    @discardableResult
    func editSimilar(_ edit: SimilarEdit) async -> Bool {
        await sendSimilar(edit, changeId: PhotoChange.newId())
    }

    /// 저장하지 못한 묶음 바꾸기를 같은 변경 id와 내용으로 다시 보낸다.
    func retrySimilar() {
        guard let failed = failedSimilar, failed.canRetry else { return }
        Task { await sendSimilar(failed.edit, changeId: failed.changeId) }
    }

    func dismissFailedSimilar() { failedSimilar = nil }

    private func sendSimilar(_ edit: SimilarEdit, changeId: PhotoChange.ID) async -> Bool {
        guard !isSavingSimilar else { return false }
        isSavingSimilar = true
        failedSimilar = nil
        defer { isSavingSimilar = false }
        do {
            let change = try await repository.editSimilar(edit, changeId: changeId)
            similarSaves.append(.change(change))
            // 다시 보낸 끝에 이미 되돌려진 것이면 되돌리기를 보이지 않는다.
            if !change.isUndone { similarChanges.append(change) }
            return true
        } catch {
            let (message, canRetry) = Self.similarFailure(error, of: edit)
            failedSimilar = FailedSimilarEdit(edit: edit, changeId: changeId, message: message, canRetry: canRetry)
            // 서버가 거절했으면 화면의 묶음이 서버와 다르다. 다시 읽어 맞춘다.
            if !canRetry, error is PhotoRepositoryError { await rereadSimilar() }
            return false
        }
    }

    /// 실패를 알릴 글과, 같은 변경 id로 다시 보낼 만한지.
    static func similarFailure(_ error: any Error, of edit: SimilarEdit) -> (message: String, canRetry: Bool) {
        let failed = edit.failureText
        switch error {
        case PhotoRepositoryError.photoTrashed(let photoIds):
            return ("휴지통에 있는 사진 \(photoIds.count.photoCountText)이 있어 \(failed)", false)
        case PhotoRepositoryError.notInGroup, PhotoRepositoryError.invalidRequest, PhotoRepositoryError.photoNotFound:
            return ("그사이 묶음이 바뀌어 \(failed). 다시 불러왔어요", false)
        case PhotoRepositoryError.photoPurging:
            return ("완전히 지우는 중인 사진이 있어 \(failed)", false)
        case let error where error.isUnreachable:
            return ("서버에 닿지 못해 \(failed)", true)
        default:
            if let reason = ConfirmedSave.reason(for: error) { return (reason, false) }
            // 답을 못 받았거나 모르는 실패다. 같은 변경 id로 다시 보내면 이미 저장됐어도 또 바꾸지 않는다.
            return (failed, true)
        }
    }

    /// 묶음 바꾸기를 되돌린다. 되돌리기의 답에는 묶음이 없어서 묶음을 다시 읽어 화면에 넣는다.
    /// 되돌린 뒤 다시 읽지 못하면 화면이 다음에 읽을 때 맞는다. 되돌린 것은 실패로 알리지 않는다.
    func undo(_ change: SimilarChange) async throws {
        do {
            _ = try await repository.undoChange(id: change.id, confirmedCount: nil)
        } catch PhotoRepositoryError.alreadyUndone {
            // 되돌린 뒤에 응답만 받지 못한 경우다.
        }
        similarChanges.removeAll { $0.id == change.id }
        await rereadSimilar()
    }

    /// 되돌리기 알림을 닫으면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func dismissSimilarChanges() { similarChanges = [] }

    /// `expireBatchChange`와 같다.
    func expireSimilarChange(_ id: PhotoChange.ID) {
        if similarChanges.last?.id == id { dismissSimilarChanges() }
    }

    private func rereadSimilar() async {
        guard let (groups, members) = try? await SnapshotRead.together({ [repository] in
            (try await repository.similarGroups(), try await repository.similarMembers())
        }) else { return }
        similarSaves.append(.all(groups: groups, members: members))
    }
}

extension SimilarEdit {
    /// "묶음을 풀지 못했어요"
    var failureText: String {
        switch self {
        case .group: "사진을 묶지 못했어요"
        case .unstack: "묶음을 풀지 못했어요"
        case .cover: "대표 사진을 바꾸지 못했어요"
        case .remove: "묶음에서 빼지 못했어요"
        }
    }
}

extension SimilarChange {
    /// 되돌리기 알림의 글. "사진 4장을 묶었어요"
    var summary: String {
        switch edit {
        case .group(let photoIds, _): "사진 \(photoIds.count.photoCountText)을 묶었어요"
        case .unstack: "묶음을 풀었어요"
        case .cover: "대표 사진을 바꿨어요"
        case .remove: "묶음에서 한 장을 뺐어요"
        }
    }

    var undoTitle: String {
        switch edit {
        case .group: "묶기 되돌리기"
        case .unstack: "풀기 되돌리기"
        case .cover: "대표 바꾸기 되돌리기"
        case .remove: "빼기 되돌리기"
        }
    }

    var undoDetail: String {
        switch edit {
        case .group: "새 묶음을 없애고, 다른 묶음에서 옮겨 온 사진은 원래 묶음으로 돌려요"
        case .unstack: "묶음을 다시 한 칸으로 겹쳐요"
        case .cover: "대표 사진을 바꾸기 전 사진으로 돌려요"
        case .remove: "뺀 사진을 다시 묶음에 넣어요"
        }
    }

    /// 되돌리지 못하게 막은 일. 사진 정보는 그대로라 묶음만 말한다.
    static let laterChange = "묶음을 또 바꾼"
}

/// 보내는 중인 폴더 이름. `order`는 마지막 바꾸기를 시작한 순서다.
struct UnsavedFolderName: Equatable, Sendable {
    let name: String
    let order: Int
    /// 마지막 바꾸기가 실패하면 돌아갈 이름. 잇달아 바꾸면 처음 바꾸기 전의 이름이고, 앞의 바꾸기가 저장되면 그 이름이다.
    var fallback: String
    /// `fallback`을 정한 바꾸기의 순서. 처음 이름이면 0이다. 답이 늦게 와도 먼저 시작한 저장이 뒤의 저장을 덮지 않게 본다.
    var fallbackOrder = 0
}

/// 끝난 폴더 이름 바꾸기가 화면에 할 일.
enum FolderRenameEnd: Equatable {
    /// 그 폴더의 마지막 바꾸기였다. 실패했으면 `fallback`으로 돌린다. nil이면 바꾸기 전에 보이던 이름으로 돌린다.
    case latest(fallback: String?)
    /// 뒤에 시작한 바꾸기가 가는 중이다. 화면을 바꾸지 않고 실패도 알리지 않는다.
    case superseded
}

extension PhotoEditor {
    /// 폴더 이름 바꾸기를 시작한다. `folder`는 지금 보이는 폴더다. 앞의 바꾸기가 가는 중이면 그것이 돌아갈 이름을 이어받는다.
    func beginFolderRename(_ folder: Folder, to name: String) -> Int {
        folderRenameCount += 1
        let pending = unsavedFolderNames[folder.id]
        unsavedFolderNames[folder.id] = UnsavedFolderName(
            name: name,
            order: folderRenameCount,
            fallback: pending?.fallback ?? folder.name,
            fallbackOrder: pending?.fallbackOrder ?? 0
        )
        return folderRenameCount
    }

    /// 끝난 바꾸기를 적는다. `saved`는 저장된 이름이고 실패했으면 nil이다.
    /// 그 폴더의 마지막 바꾸기면 보내는 중인 이름을 지운다. 아니면 저장된 이름을 뒤의 바꾸기가 실패할 때 돌아갈 이름으로 둔다.
    func endFolderRename(_ id: Folder.ID, order: Int, saved: String?) -> FolderRenameEnd {
        guard var pending = unsavedFolderNames[id] else { return .latest(fallback: nil) }
        guard pending.order == order else {
            if let saved, order > pending.fallbackOrder {
                pending.fallback = saved
                pending.fallbackOrder = order
                unsavedFolderNames[id] = pending
            }
            return .superseded
        }
        unsavedFolderNames[id] = nil
        return .latest(fallback: pending.fallback)
    }
}
