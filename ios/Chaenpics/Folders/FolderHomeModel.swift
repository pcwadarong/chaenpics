/// 폴더 홈이 읽는 값과 폴더 만들기.
@MainActor
struct FolderHomeModel {
    let loader: Loader<FolderHome>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository) {
        self.repository = repository
        loader = Loader { try await Self.fetchHome(from: repository) }
    }

    /// 만든 폴더를 바로 보여주고, 다시 읽기는 기다리지 않는다.
    func createFolder(name: String) async throws {
        do {
            let folder = try await repository.createFolder(name: name, parentId: nil)
            loader.update { $0.addTopLevelFolder(folder) }
        } catch PhotoRepositoryError.folderNameTaken {
            // 보이는 목록에 없는 폴더와 겹쳤을 수 있다. 안내가 늦어지지 않게 기다리지 않는다.
            Task { await loader.load() }
            throw PhotoRepositoryError.folderNameTaken
        }
        Task { await loader.load() }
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
