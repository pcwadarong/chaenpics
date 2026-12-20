/// 폴더 홈이 읽는 값과 폴더 만들기.
@MainActor
struct FolderHomeModel {
    let loader: Loader<FolderHome>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        loader = Loader(editor: editor) { try await Self.fetchHome(from: repository) }
    }

    func createFolder(name: String) async throws {
        try await loader.createFolder(name: name, parentId: nil, in: repository) { $0.addTopLevelFolder($1) }
    }

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetchHome(from repository: any PhotoRepository) async throws -> FolderHome {
        async let folders = repository.folders()
        async let photos = repository.allPhotos()
        async let memos = repository.memos()
        async let inboxId = repository.inboxFolderId()
        return try await FolderHome(folders: folders, photos: photos, memos: memos, inboxId: inboxId)
    }
}
