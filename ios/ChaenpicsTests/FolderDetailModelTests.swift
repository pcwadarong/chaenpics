import Foundation
import Testing
@testable import Chaenpics

@MainActor
struct FolderDetailModelTests {
    @Test(
        "하위 폴더를 만들었을 때, 다시 읽기를 기다리지 않고 바로 보이고 앞서 시작한 읽기가 늦게 끝나도 남아야 한다",
        .timeLimit(.minutes(1))
    )
    func createdSubfolderAppearsBeforeSlowRead() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base) { $0 == 1 ? .normal : .wait }
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let staleRead = Task { await model.loader.load() }
        await repository.gate.waitForCalls(1)

        try await model.createSubfolder(name: "3일차")
        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])
        #expect(model.loader.value?.subfolderCount == 3)
        #expect(try await base.folders().last?.parentId == "folder-jeju")

        await repository.gate.open(1)
        await staleRead.value
        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])

        await repository.gate.waitForCalls(2)
        await repository.gate.open(2)
        try await waitUntil { !model.loader.isLoading }
        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])
        #expect(model.loader.value?.subfolderCount == 3)
    }

    @Test("만든 뒤 다시 읽기만 실패했을 때, 실패 화면으로 바뀌지 않고 만든 폴더와 사진이 보여야 한다", .timeLimit(.minutes(1)))
    func createdSubfolderSurvivesFailedRead() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) { $0 == 1 ? .normal : .fail }
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()

        try await model.createSubfolder(name: "3일차")
        try await waitUntil { await repository.reads.count == 2 && !model.loader.isLoading }

        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])
        #expect(model.loader.value?.items.count == 27)
    }

    @Test("화면을 떠나며 읽기가 취소되었을 때, 보이던 폴더가 실패 화면으로 바뀌지 않아야 한다", .timeLimit(.minutes(1)))
    func cancelledReadKeepsDetail() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) { $0 == 1 ? .normal : .wait }
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let reading = Task { await model.loader.load() }
        await repository.gate.waitForCalls(1)
        reading.cancel()
        await reading.value

        #expect(model.loader.value?.items.count == 27)
        #expect(!model.loader.isLoading)
    }

    @Test("같은 위치에 이미 있는 이름이었을 때만, 만들지 않고 알리면서 다시 읽어야 한다")
    func duplicateNameReloads() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        // 화면이 모르는 사이에 만들어진 폴더.
        _ = try await repository.createFolder(name: "3일차", parentId: "folder-jeju")

        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await model.createSubfolder(name: " 3일차 ")
        }
        try await waitUntil { model.subfolderNames == ["1일차", "2일차", "3일차"] }

        // 다른 폴더에 있는 이름은 쓸 수 있다.
        try await model.createSubfolder(name: "간직")
        #expect(model.subfolderNames.contains("간직"))
    }
}

private extension FolderDetailModel {
    var subfolderNames: [String] { loader.value?.subfolders.map(\.folder.name) ?? [] }
}
