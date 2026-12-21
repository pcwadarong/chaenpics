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
}

/// 사진 정보 화면이 읽는 값. 넘길 때마다 읽지 않게 모든 사진의 정보를 한 번에 들고 있는다.
struct PhotoLibrary: Sendable, PhotoEditable {
    private var photosById: [Photo.ID: Photo]
    private let foldersById: [Folder.ID: Folder]
    private var tagsById: [Tag.ID: Tag]
    private var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]
    private var memosByPhoto: [Photo.ID: [Memo]]
    private var linksByPhoto: [Photo.ID: [PhotoLink]]
    /// 날짜를 바꿀 때마다 다시 묶지 않게, 롤에 든 사진의 id만 들고 있는다.
    private var rollsByPhoto: [Photo.ID: (rollNo: String, photoIds: [Photo.ID])]

    init(
        photos: [Photo], folders: [Folder], tags: [Tag], photoTags: [PhotoTag], memos: [Memo], links: [PhotoLink]
    ) {
        photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        foldersById = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        tagsById = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        tagIdsByPhoto = Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) }
        memosByPhoto = Dictionary(grouping: memos.filter { $0.targetKind == .photo }, by: \.targetId)
            .mapValues(\.newestFirst)
        linksByPhoto = Dictionary(grouping: links, by: \.photoId)
        rollsByPhoto = Self.rollsByPhoto(photos)
    }

    private static func rollsByPhoto(_ photos: [Photo]) -> [Photo.ID: (rollNo: String, photoIds: [Photo.ID])] {
        Dictionary(uniqueKeysWithValues: FilmRoll.grouped(photos).flatMap { roll in
            let photoIds = roll.photos.map(\.id)
            return photoIds.map { ($0, (rollNo: roll.rollNo, photoIds: photoIds)) }
        })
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
            roll: rollsByPhoto[photoId].map { FilmRoll(rollNo: $0.rollNo, photos: $0.photoIds.compactMap { photosById[$0] }) }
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
                for photo in photos { photosById[photo.id] = photo }
                rollsByPhoto = Self.rollsByPhoto(Array(photosById.values))
            case .tags(let photoId, let choices): tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag): tagsById[tag.id] = tag
            case .removedTag(let tagId): tagsById[tagId] = nil
            case .memos(.photo(let photoId), let memos): memosByPhoto[photoId] = memos.newestFirst
            case .links(.photo(let photoId), let links): linksByPhoto[photoId] = links
            case .memos(.day, _), .links(.day, _): break
            }
        }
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
            return try await PhotoLibrary(
                photos: photos, folders: folders, tags: tags, photoTags: photoTags, memos: memos, links: links
            )
        }
    }
}
