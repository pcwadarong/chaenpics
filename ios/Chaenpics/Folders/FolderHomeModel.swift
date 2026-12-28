/// 폴더 홈이 읽는 값과 폴더 만들기, 이름 바꾸기.
@MainActor
struct FolderHomeModel {
    let loader: Loader<FolderHome>
    private let repository: any PhotoRepository

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        // 답을 못 받은 채 닫은 폴더 지우기는 서버에서 새 목록을 받았을 때만 정리한다(`FolderDeleter.settle`).
        loader = Loader(editor: editor) { [deleter = editor.folderDeleter] in
            let home = try await Self.fetchHome(from: repository)
            await deleter.settle()
            return home
        }
    }

    /// `parent`가 nil이면 맨 위 폴더를 만든다.
    func createFolder(name: String, in parent: Folder? = nil) async throws {
        try await loader.createFolder(name: name, parentId: parent?.id, in: repository) { $0.addFolder($1) }
    }

    func renameFolder(_ folder: Folder, to name: String) async throws {
        try await loader.renameFolder(folder, to: name, in: repository)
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
