/// 검색 화면이 읽는 값과, 고른 사진을 옮길 폴더 만들기.
@MainActor
struct SearchModel: MoveDestinations {
    let loader: Loader<SearchLibrary>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        loader = Loader(editor: editor) { try await Self.fetchLibrary(from: repository) }
    }

    var tree: FolderTree? { loader.value?.tree }
    var inboxId: Folder.ID? { loader.value?.inboxId }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await loader.createFolder(name: name, parentId: parentId, in: repository) { $0.addFolder($1) }
    }

    func reloadTree() async { await loader.load() }

    /// 하나라도 읽지 못하면 실패로 둔다. 일부만 읽은 채로 찾으면 빠진 사진을 없는 사진으로 알게 된다.
    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetchLibrary(from repository: any PhotoRepository) async throws -> SearchLibrary {
        async let folders = repository.folders()
        async let photos = repository.allPhotos()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        async let memos = repository.memos()
        async let dismissed = repository.dismissedSuggestions()
        async let inboxId = repository.inboxFolderId()
        return try await SearchLibrary(
            folders: folders, photos: photos, tags: tags, photoTags: photoTags, memos: memos,
            dismissed: dismissed, inboxId: inboxId
        )
    }
}
