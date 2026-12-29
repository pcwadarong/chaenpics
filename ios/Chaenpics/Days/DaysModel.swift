import Foundation

/// 날짜별 화면이 읽는 값과, 고른 사진을 옮길 폴더 만들기.
@MainActor
struct DaysModel: MoveDestinations {
    let loader: Loader<DaysLibrary>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        loader = Loader(editor: editor) { try await Self.fetch(from: repository) }
    }

    var tree: FolderTree? { loader.value?.tree }
    var inboxId: Folder.ID? { loader.value?.inboxId }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await loader.createFolder(name: name, parentId: parentId, in: repository) { $0.addFolder($1) }
    }

    func reloadTree() async { await loader.load() }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetch(from repository: any PhotoRepository) async throws -> DaysLibrary {
        async let photos = repository.allPhotos()
        async let memos = repository.memos()
        async let folders = repository.folders()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        async let inboxId = repository.inboxFolderId()
        return try await DaysLibrary(
            days: PhotoDays(photos: photos, memos: memos), folders: folders, tags: tags, photoTags: photoTags, inboxId: inboxId
        )
    }
}

/// 날짜로 묶은 사진과, 고른 사진을 옮기고 태그를 바꾸는 시트가 쓰는 폴더와 태그.
struct DaysLibrary: Sendable, PhotoEditable {
    private(set) var days: PhotoDays
    private(set) var tree: FolderTree
    let inboxId: Folder.ID
    private var folders: [Folder]
    private var tags: [Tag]
    private var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]
    /// 읽거나 바꿀 때마다 새로 정한다. 화면이 날짜로 묶은 그리드를 다시 만들지 이것으로 정한다(`ShownCache`).
    private(set) var revision = UUID()

    init(days: PhotoDays, folders: [Folder], tags: [Tag], photoTags: [PhotoTag], inboxId: Folder.ID) {
        self.days = days
        self.folders = folders
        self.tags = tags
        self.inboxId = inboxId
        tagIdsByPhoto = Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) }
        tree = FolderTree(folders: folders, photos: days.photos)
    }

    var allTags: [Tag] { tags.inChipOrder }

    func tagIds(of photos: [Photo]) -> [Photo.ID: Set<Tag.ID>] {
        Dictionary(uniqueKeysWithValues: photos.map { ($0.id, tagIdsByPhoto[$0.id] ?? []) })
    }

    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !folders.contains(where: { $0.id == folder.id }) else { return }
        folders.append(folder)
        tree = FolderTree(folders: folders, photos: days.photos)
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        days.apply(savedEdits)
        revision = UUID()
        for saved in savedEdits {
            switch saved {
            case .photo, .trashed, .restored, .memos, .links, .faces: break
            case .tags(let photoId, let choices): tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag):
                if let index = tags.firstIndex(where: { $0.id == tag.id }) {
                    tags[index] = tag
                } else {
                    tags.append(tag)
                }
            case .removedTag(let tagId): tags.removeAll { $0.id == tagId }
            }
        }
        tree = FolderTree(folders: folders, photos: days.photos)
    }
}
