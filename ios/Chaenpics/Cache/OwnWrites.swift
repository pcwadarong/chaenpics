import Foundation

/// 마지막 전체 받기 뒤 이 앱이 서버에 쓴 것 가운데 받아 둔 목록에 답이 들어가지 않은 것. 메모리와 디스크(`LibraryCache`)에 같이 둔다.
/// 다시 닿아 `revision`이 달라졌을 때, 그 차이가 이 앱의 쓰기뿐인지 가린다(`HTTPLibrary.showsSame(as:ownWrites:)`).
/// 답을 넣은 쓰기는 따로 적지 않는다. 받아 둔 목록에 이미 들어 있어 새 목록과 그대로 견준다.
/// 전체 받기가 끝나면 빈 값으로 돌아가 끝없이 늘지 않는다.
struct OwnWrites: Codable, Equatable, Sendable {
    /// 답을 못 받았거나, 거절됐거나, 답이 바뀐 것을 다 담지 못한 쓰기가 있었다(되돌리기, 비우기). 받아 둔 목록이 어디서 다른지 모른다.
    var isUncertain = false
    /// 분석이 올린 얼굴. 올릴 때마다 목록에 넣지 않는다(`addFaces`).
    var faceIds: Set<Face.ID> = []
    /// 분석이 비슷한 사진 묶음을 올린 사진. 서버가 그 사진들의 묶음을 통째로 바꾼다(`saveSimilarGroups`).
    var similarPhotoIds: Set<Photo.ID> = []
}

extension HTTPLibrary {
    /// 받아 둔 이 목록이 새로 받은 `server`와 같은 것을 보이는지. `revision`이 달라도 이 앱의 쓰기만 끼었으면 같다.
    /// 다른 기기의 쓰기가 끼었거나, 같은 사진을 이 앱과 다른 기기가 둘 다 바꿨으면 받아 둔 값이 서버와 달라 false다.
    /// `revision`에 들지 않는 것은 견주지 않는다(api/README "목록끼리 시점 맞추기"): 새 사진, 새 폴더, 새 태그, 흐림 점수, 휴지통의 비우기 상태.
    /// 폴더 이름 바꾸기는 `revision`을 바꾸지만 폴더도 견주지 않는다. 새 목록의 이름으로 그대로 덮고, 다른 기기가 바꾼 이름은
    /// 이 앱의 쓰기와 부딪히지 않아 다시 읽게 할 까닭이 없다.
    /// 폴더의 `updatedAt`도 견주지 않는다. 이 앱이 옮긴 뒤 올린 값(`LibraryPatch.touchingFolders`)과 서버의 시각은 다르다.
    func showsSame(as server: HTTPLibrary, ownWrites: OwnWrites) -> Bool {
        guard !ownWrites.isUncertain else { return false }

        // 사진은 휴지통과 합쳐 id로 견준다. 받아 둔 쪽에 없던 사진은 새로 올린 것이다.
        func photos(_ library: HTTPLibrary) -> [Photo.ID: Photo] {
            let all = library.photos + library.trashed.map(\.photo)
            return Dictionary(all.map { photo in
                var photo = photo
                photo.blurScore = nil
                return (photo.id, photo)
            }) { first, _ in first }
        }
        let mine = photos(self)
        let theirs = photos(server)
        // 지워진 사진도 받아 둔 쪽에 있으면 다른 것이다.
        for (id, photo) in mine where theirs[id] != photo { return false }
        let known = Set(mine.keys)
        let added = Set(theirs.keys).subtracting(known)

        func same<Item: Hashable>(_ path: KeyPath<HTTPLibrary, [Item]>, skip: (Item) -> Bool = { _ in false }) -> Bool {
            Set(self[keyPath: path].filter { !skip($0) }) == Set(server[keyPath: path].filter { !skip($0) })
        }
        guard same(\.photoTags, skip: { added.contains($0.photoId) }),
            same(\.memos, skip: { $0.targetKind == .photo && added.contains($0.targetId) }),
            same(\.links, skip: { added.contains($0.photoId) }),
            same(\.dismissed),
            same(\.hidden)
        else { return false }

        // 새 태그는 `revision`을 바꾸지 않는다. 받아 둔 태그만 견준다.
        let tagIds = Set(tags.map(\.id))
        guard Set(tags) == Set(server.tags.filter { tagIds.contains($0.id) }) else { return false }

        // 얼굴은 벡터를 빼고 견준다. 분석이 올린 얼굴은 받아 둔 쪽에 없거나 벡터만 채워진다.
        // 다른 기기가 그 얼굴에 이름을 붙였으면 `tagId`가 달라 걸린다.
        struct FaceRow: Hashable { let id: Face.ID, photoId: Photo.ID, tagId: Tag.ID?, bbox: FaceBox? }
        let knownFaces = Set(faces.map(\.id))
        func faceRows(_ faces: [Face]) -> Set<FaceRow> {
            Set(faces.compactMap { face in
                if ownWrites.faceIds.contains(face.id), !knownFaces.contains(face.id), face.tagId == nil { return nil }
                return FaceRow(id: face.id, photoId: face.photoId, tagId: face.tagId, bbox: face.bbox)
            })
        }
        guard faceRows(faces) == faceRows(server.faces) else { return false }

        // 분석이 묶음을 올린 사진은 그 묶음과 구성원을 빼고 견준다.
        func similar(_ library: HTTPLibrary) -> (groups: Set<SimilarGroup>, members: Set<SimilarMember>) {
            let skipped = Set(library.similarMembers.filter { ownWrites.similarPhotoIds.contains($0.photoId) }.map(\.groupId))
            return (
                Set(library.similarGroups.filter { !skipped.contains($0.id) }),
                Set(library.similarMembers.filter { !skipped.contains($0.groupId) })
            )
        }
        return similar(self) == similar(server)
    }
}

extension LibraryPatch {
    /// 사진이 들어오거나 나간 폴더의 `updatedAt`을 지금으로 올린 패치. 서버가 같은 때 그 폴더의 시각을 바꾸는데(`touchFolders`)
    /// 답에는 사진만 와서, 그대로면 폴더의 "최근" 순서가 다음 전체 받기까지 옛 값이다. 휴지통에 있는 사진은 어느 폴더에도 없는 것으로 본다.
    func touchingFolders(in library: HTTPLibrary, at now: Date) -> LibraryPatch {
        let before = Dictionary(library.photos.map { ($0.id, $0.folderId) }) { first, _ in first }
        var touched: Set<Folder.ID> = []
        for photo in photos {
            let old = before[photo.id]
            let new = photo.deletedAt == nil ? photo.folderId : nil
            guard old != new else { continue }
            if let old { touched.insert(old) }
            if let new { touched.insert(new) }
        }
        guard !touched.isEmpty else { return self }
        var patch = self
        for id in touched {
            let index = patch.folders.firstIndex { $0.id == id }
            guard var folder = index.map({ patch.folders[$0] }) ?? library.folders.first(where: { $0.id == id }) else { continue }
            folder.updatedAt = max(folder.updatedAt, now)
            if let index { patch.folders[index] = folder } else { patch.folders.append(folder) }
        }
        return patch
    }
}
