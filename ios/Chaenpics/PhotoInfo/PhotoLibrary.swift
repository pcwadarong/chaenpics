import Foundation

/// 사진 한 장의 정보.
struct PhotoInfo: Sendable {
    let photo: Photo
    /// 맨 위 폴더부터 이 사진이 든 폴더까지의 이름.
    let folderPath: [String]
    /// 사람과 반려동물이 먼저다.
    let tags: [Tag]
    let memos: [Memo]
    let links: [PhotoLink]
    /// 이 사진이 든 롤. 롤 번호가 없으면 nil이다.
    let roll: FilmRoll?
    /// 이 사진에서 찾은 얼굴. 숨긴 이름 없는 얼굴은 없다.
    var faces: [PhotoFace] = []
}

/// 사진 정보의 얼굴 칸 하나.
struct PhotoFace: Identifiable, Hashable, Sendable {
    let id: Face.ID
    let photoId: Photo.ID
    /// 얼굴 위치. 모르면 칸이 사진 전체를 보여준다.
    let box: FaceBox?
    /// 이름을 붙인 사람. 이름이 없으면 nil이다.
    let person: Tag?
}

/// 사진 정보 화면이 읽는 값. 넘길 때마다 읽지 않게 모든 사진의 정보를 한 번에 들고 있는다.
struct PhotoLibrary: Sendable, PhotoEditable, SimilarEditable {
    private var photosById: [Photo.ID: Photo]
    private let foldersById: [Folder.ID: Folder]
    private var tagsById: [Tag.ID: Tag]
    private var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]
    private var memosByPhoto: [Photo.ID: [Memo]]
    private var linksByPhoto: [Photo.ID: [PhotoLink]]
    /// 날짜를 바꿀 때마다 다시 묶지 않게, 롤에 든 사진의 id만 들고 있는다.
    private var rollsByPhoto: [Photo.ID: (rollNo: String, photoIds: [Photo.ID])]
    /// 묶음 번호. 휴지통으로 간 사진도 지우지 않는다. 보던 표지가 휴지통에 가도 남은 RAW를 그 자리에 보여야 한다.
    private var bundleIdByPhoto: [Photo.ID: String]
    /// 묶음 번호마다 든 사진. 넘겨 볼 장을 그릴 때마다 묶음 수만큼 찾아서, 전체 사진을 훑지 않게 둔다.
    private var photoIdsByBundle: [String: Set<Photo.ID>]
    private var similarGroups: [SimilarGroup]
    private var similarMembers: [SimilarMember]
    /// 사진마다 찾은 얼굴. 숨긴 얼굴도 둔다. 숨긴 뒤 인물 탭에서 다시 보이게 하고 이름을 붙이면(`SavedEdit.faces`) 바로 얼굴 칸에 나와야 한다.
    private var facesByPhoto: [Photo.ID: [Face]]
    /// 숨긴 이름 없는 얼굴. 인물 탭에서 "숨기기"로 묻지 말라고 한 얼굴(지나가던 사람 같은)이라 사진마다 늘어놓지 않는다.
    /// 이름이 붙으면 숨김과 상관없이 보인다.
    private let hiddenFaceIds: Set<Face.ID>
    /// 얼굴 이름이 바뀌었을 때 그 얼굴이 든 사진을 찾는다.
    private var photoIdByFace: [Face.ID: Photo.ID]

    init(
        photos: [Photo], folders: [Folder], tags: [Tag], photoTags: [PhotoTag], memos: [Memo], links: [PhotoLink],
        similarGroups: [SimilarGroup] = [], similarMembers: [SimilarMember] = [], faces: [Face] = [],
        dismissed: [DismissedSuggestion] = []
    ) {
        photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        foldersById = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        tagsById = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        tagIdsByPhoto = Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) }
        memosByPhoto = Dictionary(grouping: memos.filter { $0.targetKind == .photo }, by: \.targetId)
            .mapValues(\.newestFirst)
        linksByPhoto = Dictionary(grouping: links, by: \.photoId)
        rollsByPhoto = Self.rollsByPhoto(photos)
        bundleIdByPhoto = photos.reduce(into: [:]) { $0[$1.id] = $1.bundleId }
        photoIdsByBundle = bundleIdByPhoto.reduce(into: [:]) { $0[$1.value, default: []].insert($1.key) }
        self.similarGroups = similarGroups
        self.similarMembers = similarMembers
        hiddenFaceIds = Set(dismissed.filter { $0.kind == .hiddenFace }.map(\.targetId))
        facesByPhoto = Dictionary(grouping: faces, by: \.photoId)
        photoIdByFace = Dictionary(faces.map { ($0.id, $0.photoId) }) { first, _ in first }
    }

    /// 사진 정보의 얼굴 하나에서 그 사람을 뗄 것. 그 얼굴 하나의 이름만 뗀다.
    /// 이 사진에 그 사람의 다른 얼굴이 남으면 태그는 그대로라(서버도 같다) 태그가 떨어지는 사진에 넣지 않는다.
    func unnameTarget(of face: PhotoFace, unsavedTags: [Tag.ID: Bool] = [:]) -> UnnameTarget? {
        guard let person = face.person else { return nil }
        let others = faces(of: face.photoId).contains { $0.id != face.id && $0.person?.id == person.id }
        let isTagged = info(of: face.photoId, unsavedTags: unsavedTags)?.tags.contains { $0.id == person.id } ?? false
        return UnnameTarget(
            person: person, faceIds: [face.id], facePhotoIds: [face.photoId],
            untaggedPhotoIds: isTagged && !others ? [face.photoId] : [], tagOnlyPhotoIds: []
        )
    }

    /// 사진의 얼굴. 왼쪽에 있는 얼굴부터다. 위치를 모르는 얼굴은 맨 뒤다.
    func faces(of photoId: Photo.ID) -> [PhotoFace] {
        (facesByPhoto[photoId] ?? [])
            .filter { $0.tagId != nil || !hiddenFaceIds.contains($0.id) }
            .sorted { ($0.bbox?.x ?? .infinity, $0.id) < ($1.bbox?.x ?? .infinity, $1.id) }
            .map { face in
                PhotoFace(id: face.id, photoId: face.photoId, box: face.bbox, person: face.tagId.flatMap { tagsById[$0] })
            }
    }

    /// 이 사진이 든, 그리드에서 한 칸으로 겹쳐 보이는 비슷한 사진 묶음과 휴지통 밖의 장 수.
    /// 푼 묶음이나 한 장만 남은 묶음은 그리드에서 보통 사진이라 nil이다(`FolderDetail.grid`).
    func stack(of photoId: Photo.ID) -> (group: SimilarGroup, count: Int)? {
        guard let groupId = similarMembers.first(where: { $0.photoId == photoId })?.groupId,
              let group = similarGroups.first(where: { $0.id == groupId && $0.stacked }) else { return nil }
        let count = similarMembers.count { $0.groupId == groupId && photosById[$0.photoId] != nil }
        return count > 1 ? (group, count) : nil
    }

    mutating func apply(_ saves: [SimilarSave]) {
        (similarGroups, similarMembers) = saves.applied(to: similarGroups, similarMembers)
    }

    /// 같은 묶음에서 지금 휴지통 밖에 있는 사진. 표지(RAW가 아닌 사진)가 먼저다. 묶음이 아니면 그 사진 한 장이다.
    func bundleMembers(of photoId: Photo.ID) -> [Photo] {
        guard let bundleId = bundleIdByPhoto[photoId] else { return photosById[photoId].map { [$0] } ?? [] }
        let members = (photoIdsByBundle[bundleId] ?? []).compactMap { photosById[$0] }.sorted { $0.id < $1.id }
        return members.bundleGroups.first ?? []
    }

    /// 넘겨 볼 장. 묶음은 표지 한 장으로 줄인다. 묶음 안의 사진이 여럿 들어와도 순서는 처음 나온 자리다.
    func pageIds(_ photoIds: [Photo.ID]) -> [Photo.ID] {
        var seen: Set<String> = []
        return photoIds.compactMap { id in
            guard let bundleId = bundleIdByPhoto[id] else { return id }
            guard seen.insert(bundleId).inserted else { return nil }
            return bundleMembers(of: id).first?.id ?? id
        }
    }

    private static func rollsByPhoto(_ photos: [Photo]) -> [Photo.ID: (rollNo: String, photoIds: [Photo.ID])] {
        Dictionary(uniqueKeysWithValues: FilmRoll.grouped(photos).flatMap { roll in
            let photoIds = roll.photos.map(\.id)
            return photoIds.map { ($0, (rollNo: roll.rollNo, photoIds: photoIds)) }
        })
    }

    /// 위치 없는 사진에 제안할 같은 날 사진의 장소(`PlaceBorrowing`). 휴지통 사진은 이 목록에 없다.
    func placeSuggestions(for photoId: Photo.ID) -> [BorrowedPlace] {
        guard let photo = photosById[photoId], photo.location == nil else { return [] }
        return PlaceBorrowing.suggestions(for: photo, among: Array(photosById.values))
    }

    /// 아무 사진에도 붙지 않은 태그까지. 사람과 반려동물이 먼저다.
    var tags: [Tag] { Array(tagsById.values).inChipOrder }

    /// 휴지통으로 간 사진처럼 더는 목록에 없으면 nil이다. `unsavedTags`는 저장된 태그보다 먼저 보여준다.
    func info(of photoId: Photo.ID, unsavedTags: [Tag.ID: Bool] = [:]) -> PhotoInfo? {
        guard let photo = photosById[photoId] else { return nil }
        var tagIds = tagIdsByPhoto[photoId] ?? []
        tagIds.apply(unsavedTags)
        return PhotoInfo(
            photo: photo,
            folderPath: folderPath(to: photo.folderId),
            tags: tagIds.compactMap { tagsById[$0] }.inChipOrder,
            memos: memosByPhoto[photoId] ?? [],
            links: linksByPhoto[photoId] ?? [],
            roll: rollsByPhoto[photoId].map { FilmRoll(rollNo: $0.rollNo, photos: $0.photoIds.compactMap { photosById[$0] }) },
            faces: faces(of: photoId)
        )
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        for saved in savedEdits {
            switch saved {
            case .photo(let photoId, let edits): photosById[photoId]?.apply(edits)
            case .trashed(let photoIds):
                for photoId in photoIds { photosById[photoId] = nil }
                rollsByPhoto = Self.rollsByPhoto(Array(photosById.values))
            case .restored(let photos):
                for photo in photos {
                    photosById[photo.id] = photo
                    bundleIdByPhoto[photo.id] = photo.bundleId
                    if let bundleId = photo.bundleId { photoIdsByBundle[bundleId, default: []].insert(photo.id) }
                }
                rollsByPhoto = Self.rollsByPhoto(Array(photosById.values))
            case .tags(let photoId, let choices): tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag): tagsById[tag.id] = tag
            case .removedTag(let tagId): tagsById[tagId] = nil
            case .memos(.photo(let photoId), let memos): memosByPhoto[photoId] = memos.newestFirst
            case .links(.photo(let photoId), let links): linksByPhoto[photoId] = links
            case .faces(let faceIds, let tagId):
                for faceId in faceIds {
                    guard let photoId = photoIdByFace[faceId],
                          let index = facesByPhoto[photoId]?.firstIndex(where: { $0.id == faceId }) else { continue }
                    facesByPhoto[photoId]?[index].tagId = tagId
                }
            case .memos(.day, _), .links(.day, _): break
            }
        }
    }

    /// 이 목록에 없는 폴더에 든 사진이 있는지. 사진 정보에서 새 폴더를 만들어 옮기면 저장된 수정은 폴더 id만 바꾼다.
    func hasUnknownFolder(among photoIds: [Photo.ID]) -> Bool {
        photoIds.contains { id in photosById[id].map { foldersById[$0.folderId] == nil } ?? false }
    }

    private func folderPath(to folderId: Folder.ID) -> [String] {
        var names: [String] = []
        var next = foldersById[folderId]
        while let folder = next {
            names.insert(folder.name, at: 0)
            next = folder.parentId.flatMap { foldersById[$0] }
        }
        return names
    }
}

extension PhotoLibrary {
    @MainActor
    static func loader(repository: any PhotoRepository, editor: PhotoEditor) -> Loader<PhotoLibrary> {
        Loader(editor: editor) {
            async let photos = repository.allPhotos()
            async let folders = repository.folders()
            async let tags = repository.tags()
            async let photoTags = repository.photoTags()
            async let memos = repository.memos()
            async let links = repository.links()
            async let groups = repository.similarGroups()
            async let members = repository.similarMembers()
            // 받아 둔 목록의 얼굴이다. 벡터는 읽지 않는다(`faceSpots`).
            async let faces = repository.faceSpots()
            async let dismissed = repository.dismissedSuggestions()
            return try await PhotoLibrary(
                photos: photos, folders: folders, tags: tags, photoTags: photoTags, memos: memos, links: links,
                similarGroups: groups, similarMembers: members, faces: faces, dismissed: dismissed
            )
        }
    }
}
