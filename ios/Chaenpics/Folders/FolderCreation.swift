extension Loader {
    /// 만든 폴더를 `insert`로 바로 보여주고, 다시 읽기는 기다리지 않는다.
    @discardableResult
    func createFolder(
        name: String,
        parentId: Folder.ID?,
        in repository: any PhotoRepository,
        insert: (inout Value, Folder) -> Void
    ) async throws -> Folder {
        let folder: Folder
        do {
            folder = try await repository.createFolder(name: name, parentId: parentId)
            update { insert(&$0, folder) }
        } catch PhotoRepositoryError.folderNameTaken {
            // 보이는 목록에 없는 폴더와 겹쳤을 수 있다. 안내가 늦어지지 않게 기다리지 않는다.
            Task { await load() }
            throw PhotoRepositoryError.folderNameTaken
        }
        Task { await load() }
        return folder
    }
}
