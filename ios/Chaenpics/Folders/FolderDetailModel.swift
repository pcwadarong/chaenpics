/// 폴더 안 화면이 읽는 값과 폴더 만들기, 이름 바꾸기.
@MainActor
struct FolderDetailModel: MoveDestinations {
    let loader: Loader<FolderDetail>
    private let folderId: Folder.ID
    private let repository: any PhotoRepository

    init(folderId: Folder.ID, repository: any PhotoRepository, editor: PhotoEditor) {
        self.folderId = folderId
        self.repository = repository
        loader = Loader(editor: editor) { try await Self.fetchDetail(of: folderId, from: repository) }
    }

    var tree: FolderTree? { loader.value?.tree }
    var inboxId: Folder.ID? { loader.value?.inboxId }

    func createSubfolder(name: String) async throws {
        _ = try await createFolder(name: name, parentId: folderId)
    }

    /// 사진을 옮길 폴더는 이 폴더 밖에도 만든다.
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await loader.createFolder(name: name, parentId: parentId, in: repository) { $0.addFolder($1) }
    }

    func renameFolder(_ folder: Folder, to name: String) async throws {
        try await loader.renameFolder(folder, to: name, in: repository) { $0.renameFolder($1) }
    }

    func reloadTree() async { await loader.load() }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetchDetail(
        of folderId: Folder.ID,
        from repository: any PhotoRepository
    ) async throws -> FolderDetail {
        async let folders = repository.folders()
        async let photos = repository.allPhotos()
        async let tags = repository.tags()
        async let photoTags = repository.photoTags()
        async let groups = repository.similarGroups()
        async let members = repository.similarMembers()
        async let inboxId = repository.inboxFolderId()
        return try await FolderDetail(
            folderId: folderId, folders: folders, photos: photos, tags: tags, photoTags: photoTags,
            similarGroups: groups, similarMembers: members, inboxId: inboxId
        )
    }
}
