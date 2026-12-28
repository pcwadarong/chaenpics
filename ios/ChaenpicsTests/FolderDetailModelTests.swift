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
        #expect(try await base.folders().last?.parentId == "folder-jeju")

        await repository.gate.open(1)
        await staleRead.value
        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])

        await repository.gate.waitForCalls(2)
        await repository.gate.open(2)
        try await waitUntil { !model.loader.isLoading }
        #expect(model.subfolderNames == ["1일차", "2일차", "3일차"])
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

@MainActor
struct FolderRenameTests {
    @Test("이 폴더의 이름을 바꿨을 때, 서버의 답을 기다리기 전에 제목이 바뀌고 답이 오면 저장소에도 들어가야 한다", .timeLimit(.minutes(1)))
    func renamedTitleShowsBeforeTheAnswer() async throws {
        let repository = MockPhotoRepository(library: try .load(), trouble: .init(delay: .milliseconds(300)))
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let jeju = try #require(model.loader.value?.folder)

        let renaming = Task { try await model.renameFolder(jeju, to: " 2026.10 제주도 ") }
        try await waitUntil { model.loader.value?.folder.name == "2026.10 제주도" }
        #expect(try await repository.folders().first { $0.id == "folder-jeju" }?.name == "2026.10 제주")

        try await renaming.value
        #expect(try await repository.folders().first { $0.id == "folder-jeju" }?.name == "2026.10 제주도")
        try await waitUntil { !model.loader.isLoading }
        #expect(model.loader.value?.folder.name == "2026.10 제주도")
    }

    @Test("하위 폴더의 이름을 바꾸다 서버가 거절했을 때, 원래 이름으로 돌아가고 까닭을 던져야 한다", .timeLimit(.minutes(1)))
    func rejectedRenameRestoresTheName() async throws {
        let repository = MockPhotoRepository(library: try .load(), trouble: .init(failedEditCount: 1))
        let model = FolderDetailModel(folderId: "folder-jeju", repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let day1 = try #require(model.loader.value?.subfolders.first?.folder)

        await #expect(throws: URLError.self) { try await model.renameFolder(day1, to: "첫날") }
        #expect(model.loader.value?.subfolders.map(\.folder.name) == ["1일차", "2일차"])
        try await waitUntil { !model.loader.isLoading }
        #expect(model.loader.value?.subfolders.map(\.folder.name) == ["1일차", "2일차"])
    }

    @Test("폴더 홈에서 이름을 바꿨을 때, 카드의 이름이 바뀌고 정렬과 장 수는 그대로여야 한다", .timeLimit(.minutes(1)))
    func homeCardShowsTheNewName() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let before = try #require(model.loader.value?.cards)
        let keep = try #require(before.first { $0.folder.id == "folder-keep" })

        try await model.renameFolder(keep.folder, to: "오래 간직")

        let after = try #require(model.loader.value?.cards)
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.first { $0.id == "folder-keep" }?.folder.name == "오래 간직")
        #expect(after.first { $0.id == "folder-keep" }?.photoCount == keep.photoCount)
    }

    @Test("이름을 보내는 중에 목록을 다시 읽었을 때, 옛 이름으로 돌아가지 않아야 한다", .timeLimit(.minutes(1)))
    func reloadWhileSendingKeepsTheNewName() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), editStep: { _ in .wait })
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let keep = try #require(model.keepFolder)

        let renaming = Task { try await model.renameFolder(keep, to: "오래 간직") }
        await repository.editGate.waitForCalls(1)
        await model.loader.load()
        #expect(model.keepFolder?.name == "오래 간직")

        await repository.editGate.open(1)
        try await renaming.value
        await model.loader.load()
        #expect(model.keepFolder?.name == "오래 간직")
    }

    @Test(
        "같은 폴더를 잇달아 두 번 바꿨을 때, 첫 요청의 답이나 실패가 두 번째 이름을 덮지 않아야 한다",
        .timeLimit(.minutes(1)),
        arguments: [ScriptedRepository.Step.wait, .waitThenFail]
    )
    func laterRenameWins(first: ScriptedRepository.Step) async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), editStep: { $0 == 1 ? first : .wait })
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let keep = try #require(model.keepFolder)

        let firstRename = Task { try await model.renameFolder(keep, to: "오래 간직") }
        await repository.editGate.waitForCalls(1)
        let shown = try #require(model.keepFolder)
        let secondRename = Task { try await model.renameFolder(shown, to: "늘 간직") }
        await repository.editGate.waitForCalls(2)

        await repository.editGate.open(1)
        // 뒤의 바꾸기가 가는 중이라, 앞의 실패는 알리지 않는다.
        await #expect(throws: Never.self) { try await firstRename.value }
        #expect(model.keepFolder?.name == "늘 간직")
        await model.loader.load()
        #expect(model.keepFolder?.name == "늘 간직")

        await repository.editGate.open(2)
        try await secondRename.value
        await model.loader.load()
        #expect(model.keepFolder?.name == "늘 간직")
        #expect(try await repository.folders().first { $0.id == "folder-keep" }?.name == "늘 간직")
    }

    @Test("잇달아 두 번 바꾸고 둘 다 실패했을 때, 맨 처음 이름으로 돌아가고 마지막 실패만 알려야 한다", .timeLimit(.minutes(1)))
    func bothRenamesFailRestoreTheFirstName() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), editStep: { _ in .waitThenFail })
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let keep = try #require(model.keepFolder)

        let firstRename = Task { try await model.renameFolder(keep, to: "오래 간직") }
        await repository.editGate.waitForCalls(1)
        let secondRename = Task { try await model.renameFolder(try #require(model.keepFolder), to: "늘 간직") }
        await repository.editGate.waitForCalls(2)

        await repository.editGate.open(1)
        await #expect(throws: Never.self) { try await firstRename.value }
        await repository.editGate.open(2)
        await #expect(throws: URLError.self) { try await secondRename.value }
        #expect(model.keepFolder?.name == "간직")
        await model.loader.load()
        #expect(model.keepFolder?.name == "간직")
    }

    @Test("답 전에 폴더 안으로 들어간 뒤 실패했을 때, 폴더 안 제목도 원래 이름으로 돌아와야 한다", .timeLimit(.minutes(1)))
    func failureAfterOpeningTheFolderRestoresItsTitle() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()), editStep: { _ in .waitThenFail })
        let editor = PhotoEditor(repository: repository)
        let home = FolderHomeModel(repository: repository, editor: editor)
        await home.loader.load()
        let keep = try #require(home.keepFolder)

        let renaming = Task { try await home.renameFolder(keep, to: "오래 간직") }
        await repository.editGate.waitForCalls(1)
        let detail = FolderDetailModel(folderId: "folder-keep", repository: repository, editor: editor)
        await detail.loader.load()
        #expect(detail.loader.value?.folder.name == "오래 간직")

        let before = detail.loader.unsavedFolderNames
        await repository.editGate.open(1)
        await #expect(throws: URLError.self) { try await renaming.value }
        // 화면은 `LoadsModifier`가 `unsavedFolderNames`가 바뀔 때 부른다.
        await detail.loader.folderNamesChanged(from: before)
        #expect(detail.loader.value?.folder.name == "간직")
    }

    @Test("앱이 이름으로 찾는 맨 위 폴더일 때만, 이름을 바꾸면 멈추는 것을 알려야 한다")
    func renameNoteOnlyForNamedTopFolders() throws {
        let folders = try MockLibrary.load().folders
        let notes = Dictionary(uniqueKeysWithValues: folders.compactMap { folder in folder.renameNote.map { (folder.id, $0) } })
        #expect(Set(notes.keys) == ["folder-blog", "folder-travel", "folder-archive"])
        #expect(notes["folder-blog"] == "이름을 바꾸면 정리 탭과 알림이 이 폴더를 찾지 못해요")
        let travel = try #require(folders.first { $0.id == "folder-travel" })
        #expect(Folder(id: "f-sub", parentId: "folder-jeju", name: "여행", sortOrder: 0, coverPhotoId: nil, offlinePinned: false, updatedAt: travel.updatedAt).renameNote == nil)
    }

    @Test("목데이터 저장소도 서버처럼, 같은 위치의 이름은 막고 다른 위치와 지금 이름은 받아야 한다")
    func mockFollowsTheServerRules() async throws {
        let repository = MockPhotoRepository(library: try .load())

        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await repository.renameFolder("folder-keep", to: "아카이브".decomposedStringWithCanonicalMapping)
        }
        await #expect(throws: PhotoRepositoryError.folderNameEmpty) { try await repository.renameFolder("folder-keep", to: " ") }
        await #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) {
            try await repository.renameFolder("folder-none", to: "새 이름")
        }
        let unchanged = try await repository.renameFolder("folder-keep", to: " 간직 ")
        #expect(unchanged == (try await repository.folders()).first { $0.id == "folder-keep" })
        #expect(try await repository.renameFolder("folder-jeju-day1", to: "간직").name == "간직")
    }
}

private extension FolderHomeModel {
    var keepFolder: Folder? { loader.value?.cards.first { $0.id == "folder-keep" }?.folder }
}

private extension FolderDetailModel {
    var subfolderNames: [String] { loader.value?.subfolders.map(\.folder.name) ?? [] }
}
