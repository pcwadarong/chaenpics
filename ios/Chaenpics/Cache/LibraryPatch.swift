import Foundation

/// 이 앱이 쓴 뒤 서버가 답으로 준 값. 다음에 전체를 받기 전에도 받아 둔 목록(메모리와 디스크)에 넣어,
/// 바로 뒤에 서버가 꺼져도 앱을 다시 열면 바꾼 값이 보인다. 답을 받지 못한 변경은 넣지 않는다. 서버에 들어갔는지 모른다.
struct LibraryPatch: Sendable, Equatable {
    /// 바뀐 사진. `deletedAt`이 있으면 휴지통에 있다.
    var photos: [Photo] = []
    /// 휴지통에서 완전히 지운 사진.
    var purgedIds: Set<Photo.ID> = []
    var folders: [Folder] = []
    /// 만들었거나 바뀐 태그. 같은 id가 있으면 값만 바꾼다.
    var tags: [Tag] = []
    var removedTagIds: Set<Tag.ID> = []
    /// 이 사진들에 붙은 태그를 `photoTags`로 통째로 바꾼다. 서버의 답이 그 사진에 붙은 태그 전부를 준다.
    var photoTagsOf: Set<Photo.ID> = []
    var photoTags: [PhotoTag] = []
    /// 이 사진이나 하루의 메모를 `memos`로 통째로 바꾼다.
    var memoOwners: Set<AttachmentOwner> = []
    var memos: [Memo] = []
    /// 이 사진의 링크를 `links`로 통째로 바꾼다.
    var linksOf: Set<Photo.ID> = []
    var links: [PhotoLink] = []
    /// 정리 화면의 다시 추천 안 함. 값이 nil이면 되돌린 것이다.
    var dismissed: [DismissedCleanupItem.ID: Date?] = [:]
    /// 얼굴에 붙은 사람. 값이 nil이면 이름 없는 얼굴이 된다.
    var faceTags: [Face.ID: Tag.ID?] = [:]
    /// 인물 탭에서 숨긴 것. 값이 nil이면 다시 보이게 한 것이다.
    var hidden: [HiddenTarget: Date?] = [:]
    /// 사용자가 바꾼 비슷한 사진 묶음. 넣은 순서대로 다룬 묶음을 통째로 바꾼다(`SimilarChange.applied`).
    var similar: [SimilarChange] = []

    struct HiddenTarget: Hashable, Sendable {
        let kind: DismissedSuggestion.Kind
        let targetId: String
    }

    /// 메모리와 디스크에 같은 순서로 넣는다.
    var orderedDismissed: [(id: DismissedCleanupItem.ID, at: Date?)] {
        dismissed.map { ($0.key, $0.value) }.sorted { ($0.id.kind.rawValue, $0.id.targetId) < ($1.id.kind.rawValue, $1.id.targetId) }
    }

    var isEmpty: Bool {
        photos.isEmpty && purgedIds.isEmpty && folders.isEmpty && tags.isEmpty && removedTagIds.isEmpty
            && photoTagsOf.isEmpty && memoOwners.isEmpty && linksOf.isEmpty && dismissed.isEmpty
            && faceTags.isEmpty && hidden.isEmpty && similar.isEmpty
    }
}

extension HTTPLibrary {
    /// 있던 자리는 지키고 값만 바꾼다. 휴지통에 새로 들어간 사진은 맨 앞(서버가 최근에 버린 것부터 준다),
    /// 휴지통에서 나온 사진과 새 폴더는 맨 뒤에 둔다. 디스크도 같은 자리에 둔다(`LibraryCache.apply`).
    func applying(_ patch: LibraryPatch) -> HTTPLibrary {
        guard !patch.isEmpty else { return self }
        var library = self
        let changed = Dictionary(patch.photos.map { ($0.id, $0) }) { _, last in last }
        let kept = changed.filter { $0.value.deletedAt == nil }
        let thrown = changed.compactMapValues { photo in photo.deletedAt.map { (photo, $0) } }

        let listed = Set(photos.map(\.id))
        library.photos = photos.compactMap { photo in
            guard changed[photo.id] != nil else { return photo }
            return kept[photo.id]
        } + patch.photos.filter { kept[$0.id] != nil && !listed.contains($0.id) }

        let trashedIds = Set(trashed.map(\.id))
        func trashedPhoto(_ photo: Photo, _ deletedAt: Date, was: TrashedPhoto?) -> TrashedPhoto {
            // 같은 때 버린 사진이면 비우기 상태를 지킨다. 다시 버렸으면 새로 버린 사진이다.
            guard let was, was.deletedAt == deletedAt else { return TrashedPhoto(photo: photo, deletedAt: deletedAt) }
            return TrashedPhoto(
                photo: photo, deletedAt: deletedAt, purgeRequestedAt: was.purgeRequestedAt, purgeAfter: was.purgeAfter,
                isPurging: was.isPurging,
                purgeError: was.purgeError
            )
        }
        let newlyTrashed = patch.photos.compactMap { photo -> TrashedPhoto? in
            guard let (photo, deletedAt) = thrown[photo.id], !trashedIds.contains(photo.id) else { return nil }
            return trashedPhoto(photo, deletedAt, was: nil)
        }
        library.trashed = newlyTrashed + trashed.compactMap { item in
            guard !patch.purgedIds.contains(item.id) else { return nil }
            guard changed[item.id] != nil else { return item }
            return thrown[item.id].map { trashedPhoto($0.0, $0.1, was: item) }
        }

        var folders = library.folders
        for folder in patch.folders {
            if let index = folders.firstIndex(where: { $0.id == folder.id }) {
                folders[index] = folder
            } else {
                folders.append(folder)
            }
        }
        library.folders = folders

        var tags = library.tags.filter { !patch.removedTagIds.contains($0.id) }
        for tag in patch.tags where !patch.removedTagIds.contains(tag.id) {
            if let index = tags.firstIndex(where: { $0.id == tag.id }) {
                tags[index] = tag
            } else {
                tags.append(tag)
            }
        }
        library.tags = tags
        library.photoTags = photoTags.filter { !patch.photoTagsOf.contains($0.photoId) }
            + patch.photoTags.filter { patch.photoTagsOf.contains($0.photoId) }
        library.memos = memos.filter { !patch.memoOwners.contains($0.owner) }
            + patch.memos.filter { patch.memoOwners.contains($0.owner) }
        library.links = links.filter { !patch.linksOf.contains($0.photoId) }
            + patch.links.filter { patch.linksOf.contains($0.photoId) }
        library.dismissed = dismissed.filter { patch.dismissed[$0.id] == nil }
            + patch.orderedDismissed.compactMap { id, at in at.map { DismissedCleanupItem(id: id, dismissedAt: $0) } }
        library.faces = faces.map { face in
            guard let tagId = patch.faceTags[face.id] else { return face }
            var face = face
            face.tagId = tagId
            return face
        }
        // 이미 숨긴 것은 자리와 시각을 지킨다. 서버도 이미 그 상태인 것은 건너뛴다.
        let shownAgain = Set(patch.hidden.filter { $0.value == nil }.keys)
        let stillHidden = hidden.filter { !shownAgain.contains($0.target) }
        let hiddenKeys = Set(stillHidden.map(\.target))
        library.hidden = stillHidden + patch.hidden
            .compactMap { key, at in at.map { DismissedSuggestion(kind: key.kind, targetId: key.targetId, dismissedAt: $0) } }
            .filter { !hiddenKeys.contains($0.target) }
            .sorted { ($0.kind.rawValue, $0.targetId) < ($1.kind.rawValue, $1.targetId) }
        for change in patch.similar {
            (library.similarGroups, library.similarMembers) = change.applied(to: library.similarGroups, library.similarMembers)
        }
        return library
    }
}

extension DismissedSuggestion {
    var target: LibraryPatch.HiddenTarget { LibraryPatch.HiddenTarget(kind: kind, targetId: targetId) }
}

extension AttachmentOwner {
    /// 서버가 변경 기록과 디스크 캐시의 줄에 쓰는 이름. 하루 메모는 `day:2026-10-02`다(api/README "하루 메모").
    var key: String {
        switch self {
        case .photo(let id): id
        case .day(let day): "day:\(day)"
        }
    }
}
