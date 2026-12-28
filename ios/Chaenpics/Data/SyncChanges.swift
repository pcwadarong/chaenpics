import Foundation

/// `GET /sync?since=토큰`의 답(docs/CACHING.md 5-2 "답의 모양과 넣는 규칙"). 넣는 규칙은 api/test/sync.test.ts의 `apply`와 같다.
enum SyncAnswer: Sendable {
    case changes(SyncChanges)
    /// 토큰으로 이어 받을 수 없다. 같이 온 토큰을 들고 전체를 받는다.
    case fullRequired(reason: String, token: String)
}

/// 토큰 뒤에 바뀐 것의 지금 값. 목록마다 기존 목록 라우트와 같은 모양이고, 얼굴만 벡터 대신 `hasEmbedding`이다.
struct SyncChanges: Sendable, Equatable {
    let token: String
    /// 휴지통에 있는 사진도 들어 있다(`deletedAt`).
    var photos: [Photo] = []
    /// 완전히 지운 사진.
    var removedPhotoIds: [Photo.ID] = []
    /// 하루 메모가 바뀐 날.
    var days: [String] = []
    /// `photos`와 `removedPhotoIds`의 사진, `days`의 하루에 딸린 것 전부. 빈 목록이면 딸린 것이 없어진 것이다.
    var photoTags: [PhotoTag] = []
    var memos: [Memo] = []
    var links: [PhotoLink] = []
    var faces: [SyncFace] = []
    var similar: SimilarSync?
    /// nil이면 그대로다. 목록이면 통째로 바꾼다.
    var tags: [Tag]?
    var folders: [Folder]?
    /// 인물 탭의 숨김과 정리 화면의 다시 추천 안 함을 합친 것.
    var dismissedSuggestions: [SyncDismissed]?

    /// 바뀐 것이 하나도 없으면 거짓. 토큰만 새로 둔다.
    var hasChanges: Bool {
        !photos.isEmpty || !removedPhotoIds.isEmpty || !days.isEmpty || !faces.isEmpty || similar != nil
            || tags != nil || folders != nil || dismissedSuggestions != nil
    }
}

/// `/sync`의 얼굴. 벡터는 한 번 올라가면 바뀌지 않아 주지 않고, 있는지만 준다.
struct SyncFace: Hashable, Sendable, Decodable {
    let id: Face.ID
    let photoId: Photo.ID
    let tagId: Tag.ID?
    let bbox: FaceBox?
    let hasEmbedding: Bool

    init(id: Face.ID, photoId: Photo.ID, tagId: Tag.ID?, bbox: FaceBox?, hasEmbedding: Bool) {
        self.id = id
        self.photoId = photoId
        self.tagId = tagId
        self.bbox = bbox
        self.hasEmbedding = hasEmbedding
    }

    /// `Face`처럼 위치를 읽지 못하면 위치만 nil이다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        photoId = try container.decode(String.self, forKey: .photoId)
        tagId = try container.decodeIfPresent(String.self, forKey: .tagId)
        bbox = try? container.decodeIfPresent(FaceBox.self, forKey: .bbox)
        hasEmbedding = try container.decode(Bool.self, forKey: .hasEmbedding)
    }

    private enum CodingKeys: String, CodingKey { case id, photoId, tagId, bbox, hasEmbedding }
}

/// 비슷한 사진 묶음. `full`이면 통째로 바꾸고, 아니면 `groupIds`의 묶음과 그 묶음이나 `photoIds`의 사진이 든 구성원을 바꾼다.
struct SimilarSync: Hashable, Sendable, Decodable {
    let full: Bool
    let groupIds: [SimilarGroup.ID]
    let photoIds: [Photo.ID]
    let groups: [SimilarGroup]
    let members: [SimilarMember]
}

/// `dismissed_suggestions` 한 줄. 종류를 글자로 받는다. 앱이 모르는 정리 분류 하나 때문에 답 전체를 읽지 못하면 안 된다.
struct SyncDismissed: Hashable, Sendable, Decodable {
    let kind: String
    let targetId: String
    let dismissedAt: Date
}

extension SyncAnswer: Decodable {
    private enum CodingKeys: String, CodingKey {
        case token, fullRequired, photos, removedPhotoIds, days, photoTags, memos, links, faces, similar, tags, folders,
             dismissedSuggestions
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let token = try container.decode(String.self, forKey: .token)
        guard !token.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .token, in: container, debugDescription: "빈 토큰")
        }
        if let reason = try container.decodeIfPresent(String.self, forKey: .fullRequired) {
            self = .fullRequired(reason: reason, token: token)
            return
        }
        // 칸이 빠진 답은 넣지 않는다. 빠진 칸을 빈 목록으로 읽으면 바뀐 것을 조용히 놓친다.
        self = .changes(SyncChanges(
            token: token,
            photos: try container.decode([Photo].self, forKey: .photos),
            removedPhotoIds: try container.decode([Photo.ID].self, forKey: .removedPhotoIds),
            days: try container.decode([String].self, forKey: .days),
            photoTags: try container.decode([PhotoTag].self, forKey: .photoTags),
            memos: try container.decode([Memo].self, forKey: .memos),
            links: try container.decode([PhotoLink].self, forKey: .links),
            faces: try container.decode([SyncFace].self, forKey: .faces),
            similar: try container.decode(SimilarSync?.self, forKey: .similar),
            tags: try container.decode([Tag]?.self, forKey: .tags),
            folders: try container.decode([Folder]?.self, forKey: .folders),
            dismissedSuggestions: try container.decode([SyncDismissed]?.self, forKey: .dismissedSuggestions)
        ))
    }
}

extension HTTPLibrary {
    /// 답을 넣기 전에 따로 받아야 하는 벡터. 새 얼굴과 빈 벡터를 채운 얼굴이다. 이미 벡터가 있는 얼굴은 다시 받지 않는다.
    func facesNeedingEmbeddings(_ changes: SyncChanges) -> [Face.ID] {
        let known = Dictionary(faces.map { ($0.id, $0) }) { first, _ in first }
        return changes.faces.filter { face in
            face.hasEmbedding && (known[face.id]?.embedding ?? []).isEmpty
        }.map(\.id)
    }

    /// `/sync`의 답을 넣은 목록. 있던 항목은 자리를 지키고 새 항목은 뒤(휴지통은 앞)에 붙는다. 디스크도 이 순서를 보고
    /// 바뀐 줄만 다시 쓴다(`LibraryCache.save`). `embeddings`는 `facesNeedingEmbeddings`의 얼굴을 따로 받은 벡터다.
    /// `revision`은 그대로 둔다. 서버의 `revision`은 전체 받기에만 오고, `/sync` 뒤에는 쓰지 않는다.
    func applying(_ changes: SyncChanges, embeddings: [Face.ID: [Double]?] = [:]) -> HTTPLibrary {
        var library = self
        let changed = Dictionary(changes.photos.map { ($0.id, $0) }) { _, last in last }
        let removed = Set(changes.removedPhotoIds)
        let touched = Set(changed.keys).union(removed)
        let days = Set(changes.days)

        let listed = Set(photos.map(\.id))
        library.photos = photos.compactMap { photo in
            guard !removed.contains(photo.id) else { return nil }
            guard let next = changed[photo.id] else { return photo }
            return next.deletedAt == nil ? next : nil
        } + changes.photos.filter { $0.deletedAt == nil && !listed.contains($0.id) }

        let trashedIds = Set(trashed.map(\.id))
        let newlyTrashed = changes.photos.compactMap { photo -> TrashedPhoto? in
            guard let deletedAt = photo.deletedAt, !trashedIds.contains(photo.id) else { return nil }
            return TrashedPhoto(photo: photo, deletedAt: deletedAt)
        }
        library.trashed = newlyTrashed + trashed.compactMap { item in
            guard !removed.contains(item.id) else { return nil }
            guard let next = changed[item.id] else { return item }
            guard let deletedAt = next.deletedAt else { return nil }
            // 비우기 상태는 `/sync`에 없다. 같은 때 버린 사진이면 지키고, 다시 버렸으면 새로 버린 사진이다(`LibraryPatch.applying`과 같다).
            guard item.deletedAt == deletedAt else { return TrashedPhoto(photo: next, deletedAt: deletedAt) }
            return TrashedPhoto(
                photo: next, deletedAt: deletedAt, purgeRequestedAt: item.purgeRequestedAt, purgeAfter: item.purgeAfter,
                isPurging: item.isPurging, purgeError: item.purgeError
            )
        }

        library.photoTags = photoTags.filter { !touched.contains($0.photoId) } + changes.photoTags
        library.memos = memos.filter { memo in
            switch memo.targetKind {
            case .photo: !touched.contains(memo.targetId)
            case .day: !days.contains(memo.targetId)
            }
        } + changes.memos
        library.links = links.filter { !touched.contains($0.photoId) } + changes.links

        let known = Dictionary(faces.map { ($0.id, $0) }) { first, _ in first }
        func face(_ synced: SyncFace) -> Face {
            let old = known[synced.id]?.embedding
            // 벡터가 없다는 답이면 서버의 값은 `[]`이나 null이다. 받아 둔 값이 있으면 그것을 지킨다.
            let embedding: [Double]? = synced.hasEmbedding
                ? (old?.isEmpty == false ? old : embeddings[synced.id] ?? nil)
                : old ?? []
            return Face(id: synced.id, photoId: synced.photoId, tagId: synced.tagId, embedding: embedding, bbox: synced.bbox)
        }
        let syncedFaces = Dictionary(changes.faces.map { ($0.id, $0) }) { _, last in last }
        library.faces = faces.compactMap { old in
            guard !removed.contains(old.photoId) else { return nil }
            return syncedFaces[old.id].map(face) ?? old
        } + changes.faces.filter { known[$0.id] == nil }.map(face)

        library.similarMembers = similarMembers.filter { !removed.contains($0.photoId) }
        if let similar = changes.similar {
            if similar.full {
                library.similarGroups = similar.groups
                library.similarMembers = similar.members
            } else {
                let groupIds = Set(similar.groupIds)
                let photoIds = Set(similar.photoIds)
                library.similarGroups = similarGroups.filter { !groupIds.contains($0.id) } + similar.groups
                library.similarMembers = library.similarMembers.filter {
                    !groupIds.contains($0.groupId) && !photoIds.contains($0.photoId)
                } + similar.members
            }
        }

        if let tags = changes.tags { library.tags = tags }
        if let folders = changes.folders { library.folders = folders }
        if let rows = changes.dismissedSuggestions {
            library.hidden = rows.compactMap { row in
                DismissedSuggestion.Kind(rawValue: row.kind).map { DismissedSuggestion(kind: $0, targetId: row.targetId, dismissedAt: row.dismissedAt) }
            }
            // 앱이 모르는 정리 분류는 뺀다. 전체 받기도 같은 줄을 뺀다(`DismissedRow.item`).
            library.dismissed = rows.compactMap { row in
                CleanupKind(rawValue: row.kind).map { DismissedCleanupItem(id: .init(kind: $0, targetId: row.targetId), dismissedAt: row.dismissedAt) }
            }
        }
        return library
    }
}
