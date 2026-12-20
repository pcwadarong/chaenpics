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
    /// 같은 롤의 사진 수. 필름 사진이 아니면 nil이다.
    let rollPhotoCount: Int?
}

/// 사진 정보 화면이 읽는 값. 넘길 때마다 읽지 않게 모든 사진의 정보를 한 번에 들고 있는다.
struct PhotoLibrary: Sendable, PhotoEditable {
    private var photosById: [Photo.ID: Photo]
    private let foldersById: [Folder.ID: Folder]
    private let tagsByPhoto: [Photo.ID: [Tag]]
    private let memosByPhoto: [Photo.ID: [Memo]]
    private let linksByPhoto: [Photo.ID: [PhotoLink]]
    private let photoCountByRoll: [Roll: Int]

    private struct Roll: Hashable {
        let filmStock: String?
        let rollNo: String

        init?(_ photo: Photo) {
            guard let rollNo = photo.rollNo else { return nil }
            self.rollNo = rollNo
            filmStock = photo.filmStock
        }
    }

    init(
        photos: [Photo], folders: [Folder], tags: [Tag], photoTags: [PhotoTag], memos: [Memo], links: [PhotoLink]
    ) {
        photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        foldersById = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let tagsById = Dictionary(uniqueKeysWithValues: tags.map { ($0.id, $0) })
        tagsByPhoto = Dictionary(grouping: photoTags, by: \.photoId).mapValues { photoTags in
            photoTags.compactMap { tagsById[$0.tagId] }.sorted { ($0.kind.chipOrder, $0.name) < ($1.kind.chipOrder, $1.name) }
        }
        memosByPhoto = Dictionary(grouping: memos.filter { $0.targetKind == .photo }, by: \.targetId)
            .mapValues { $0.sorted { ($0.updatedAt, $0.id) > ($1.updatedAt, $1.id) } }
        linksByPhoto = Dictionary(grouping: links, by: \.photoId)
        photoCountByRoll = Dictionary(photos.compactMap { Roll($0).map { ($0, 1) } }, uniquingKeysWith: +)
    }

    /// 휴지통으로 간 사진처럼 더는 목록에 없으면 nil이다.
    func info(of photoId: Photo.ID) -> PhotoInfo? {
        guard let photo = photosById[photoId] else { return nil }
        return PhotoInfo(
            photo: photo,
            folderPath: folderPath(to: photo.folderId),
            tags: tagsByPhoto[photoId] ?? [],
            memos: memosByPhoto[photoId] ?? [],
            links: linksByPhoto[photoId] ?? [],
            rollPhotoCount: Roll(photo).flatMap { photoCountByRoll[$0] }
        )
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        for saved in savedEdits { photosById[saved.photoId]?.apply(saved.edits) }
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
