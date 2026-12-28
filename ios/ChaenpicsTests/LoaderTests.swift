import Foundation
import Testing
@testable import Chaenpics

@MainActor
struct LoaderTests {
    @Test("먼저 시작한 읽기가 늦게 끝났을 때, 나중에 시작한 읽기의 값이 남아야 한다")
    func latestRunWins() async {
        let gate = Gate()
        let loader = Loader { await gate.enter() }
        let first = Task { await loader.load() }
        await gate.waitForCalls(1)
        let second = Task { await loader.load() }
        await gate.waitForCalls(2)

        await gate.open(2)
        await second.value
        #expect(loader.value == 2)
        #expect(!loader.isLoading)

        await gate.open(1)
        await first.value
        #expect(loader.value == 2)
    }

    @Test("읽는 중에 값을 바꿨을 때, 앞서 시작한 읽기가 늦게 끝나도 바꾼 값이 남아야 한다", .timeLimit(.minutes(1)))
    func updateDiscardsEarlierRead() async {
        let gate = Gate()
        let loader = Loader { await gate.enter() }
        await gate.open(1)
        await loader.load()
        let reading = Task { await loader.load() }
        await gate.waitForCalls(2)

        loader.update { $0 = 100 }
        #expect(loader.value == 100)
        #expect(!loader.isLoading)

        await gate.open(2)
        await reading.value
        #expect(loader.value == 100)
    }

    @Test("읽는 중에 다시 계산한 값만 바꿨을 때, 앞서 시작한 읽기를 버리지 않고 그 값이 보여야 한다", .timeLimit(.minutes(1)))
    func refreshKeepsEarlierRead() async {
        let gate = Gate()
        let loader = Loader { await gate.enter() }
        await gate.open(1)
        await loader.load()
        let reading = Task { await loader.load() }
        await gate.waitForCalls(2)

        loader.refresh { $0 = 100 }
        #expect(loader.value == 100)
        #expect(loader.isLoading)

        await gate.open(2)
        await reading.value
        #expect(loader.value == 2)
    }

    @Test(
        "다시 읽기가 오래 걸릴 때, 만든 폴더는 기다리지 않고 바로 보이고 앞서 시작한 읽기가 늦게 끝나도 남아야 한다",
        .timeLimit(.minutes(1))
    )
    func createdFolderAppearsBeforeSlowRead() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) { $0 == 1 ? .normal : .wait }
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let staleRead = Task { await model.loader.load() }
        await repository.gate.waitForCalls(1)

        try await model.createFolder(name: "새 폴더")
        #expect(model.hasFolder("새 폴더"))
        #expect(model.loader.value?.folderCount == 8)

        await repository.gate.open(1)
        await staleRead.value
        #expect(model.hasFolder("새 폴더"))

        // 만든 뒤의 읽기가 끝나면 두 번 들어가지 않고 서버의 값으로 바뀐다.
        await repository.gate.waitForCalls(2)
        await repository.gate.open(2)
        try await waitUntil { !model.loader.isLoading }
        #expect(model.loader.value?.folderCount == 8)
        #expect(model.loader.value?.cards.count == 5)
    }

    @Test("만든 뒤 다시 읽기만 실패했을 때, 만든 폴더는 목록에 있어야 한다", .timeLimit(.minutes(1)))
    func createdFolderSurvivesFailedRead() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) { $0 == 1 ? .normal : .fail }
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()

        try await model.createFolder(name: "새 폴더")
        try await waitUntil { await repository.reads.count == 2 && !model.loader.isLoading }

        #expect(model.hasFolder("새 폴더"))
    }

    @Test("이미 있는 이름이었을 때, 에러를 알리면서 홈도 다시 읽어야 한다")
    func duplicateNameReloadsHome() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let model = FolderHomeModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        // 홈이 모르는 사이에 만들어진 폴더.
        _ = try await repository.createFolder(name: "전시", parentId: nil)

        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await model.createFolder(name: "전시")
        }
        try await waitUntil { model.loader.value?.folderCount == 8 }
    }

    @Test("읽기가 취소되었을 때, 보이던 값도 불러오는 중인 상태도 실패로 바뀌지 않아야 한다", arguments: [true, false])
    func cancellationKeepsState(hasValue: Bool) async {
        let calls = Counter()
        let loader = Loader {
            if await calls.next() == 1, hasValue { return 1 }
            try await Task.sleep(for: .seconds(60))
            return 2
        }
        if hasValue { await loader.load() }
        let reading = Task { await loader.load() }
        await Task.yield()
        reading.cancel()
        await reading.value

        #expect(loader.value == (hasValue ? 1 : nil))
        #expect(!loader.isFailed)
        #expect(!loader.isLoading)
    }

    @Test("읽기를 취소해 네트워크 에러가 났을 때, 실패로 보이지 않아야 한다")
    func cancelledRequestIsNotFailure() async {
        let loader = Loader<Int> {
            try? await Task.sleep(for: .seconds(60))
            throw URLError(.cancelled)
        }
        let reading = Task { await loader.load() }
        reading.cancel()
        await reading.value

        #expect(!loader.isFailed)
    }

    @Test("읽기를 취소하지 않았는데 요청만 끊겼을 때, 불러오는 중에 멈추지 않고 실패로 보여야 한다")
    func droppedRequestIsFailure() async {
        let loader = Loader<Int> { throw URLError(.cancelled) }
        await loader.load()

        #expect(loader.isFailed)
    }

    @Test("다시 읽기에 실패했을 때, 보이던 값은 남고 예전 값일 수 있다고 알리며 다음에 성공하면 사라져야 한다")
    func failedReloadKeepsValue() async {
        let calls = Counter()
        let loader = Loader {
            let call = await calls.next()
            if call == 2 { throw URLError(.notConnectedToInternet) }
            return call
        }
        await loader.load()
        #expect(!loader.isReloadFailed)
        await loader.load()
        #expect(loader.value == 1 && loader.isReloadFailed)

        await loader.retry()
        #expect(loader.value == 3 && !loader.isReloadFailed)
    }

    @Test("다시 시도를 잇달아 눌렀을 때, 한 번만 읽고 성공하면 값이 보여야 한다")
    func retryRunsOnce() async throws {
        let calls = Counter()
        let loader = Loader {
            let call = await calls.next()
            if call == 1 { throw URLError(.notConnectedToInternet) }
            try await Task.sleep(for: .milliseconds(50))
            return call
        }
        await loader.load()
        #expect(loader.isFailed)

        async let first: Void = loader.retry()
        async let second: Void = loader.retry()
        try await waitUntil { loader.isLoading }
        #expect(loader.isFailed)
        _ = await (first, second)

        #expect(loader.value == 2)
        #expect(await calls.count == 2)
    }
}

@MainActor
struct NewFolderFormTests {
    @Test("저장 중에 다시 저장했을 때, 폴더는 한 번만 만들고 그동안 저장 중으로 보여야 한다", .timeLimit(.minutes(1)))
    func savesOnce() async {
        let gate = Gate()
        let form = NewFolderForm()
        form.name = "전시"
        let first = Task { await form.save { _ in _ = await gate.enter() } }
        await gate.waitForCalls(1)

        #expect(form.isSaving)
        #expect(!form.canSave)
        #expect(await form.save { _ in _ = await gate.enter() } == false)
        await gate.open(1)

        #expect(await first.value)
        #expect(!form.isSaving)
        #expect(await gate.calls == 1)
    }

    @Test("저장에 실패했을 때, 입력한 이름은 남고 이유를 알리며 이름을 고치면 안내가 사라져야 한다", arguments: [
        (PhotoRepositoryError.folderNameTaken, "이미 있는 폴더예요"),
        (.folderNotFound("folder-none"), "폴더를 만들지 못했어요. 다시 시도해 주세요"),
    ])
    func failureKeepsName(error: PhotoRepositoryError, message: String) async {
        let form = NewFolderForm()
        form.name = "전시"

        #expect(await form.save { _ in throw error } == false)
        #expect(form.name == "전시")
        #expect(form.errorMessage == message)
        #expect(form.canSave)

        form.name = "전시 2"
        #expect(form.errorMessage == nil)
    }
}

@MainActor
struct RenameFolderFormTests {
    @Test("이름 바꾸기 시트는 지금 이름이 채워진 채 열리고, 실패하면 바꾸기의 말로 알려야 한다", arguments: [
        (PhotoRepositoryError.folderNameTaken, "이미 있는 폴더예요"),
        (.folderNotFound("folder-none"), "이름을 바꾸지 못했어요. 다시 시도해 주세요"),
    ])
    func prefillsAndExplains(error: PhotoRepositoryError, message: String) async {
        let form = NewFolderForm(wording: .rename, name: "간직")
        #expect(form.name == "간직" && form.canSave && form.errorMessage == nil)

        #expect(await form.save { _ in throw error } == false)
        #expect(form.errorMessage == message)
        #expect(form.name == "간직")
    }
}

struct CountTextTests {
    @Test("천이 넘을 때, 개수와 장 수에는 쉼표가 있어야 한다")
    func groupsThousands() {
        #expect(86.photoCountText == "86장")
        #expect(1_842.countText == "1,842")
        #expect(8_412.photoCountText == "8,412장")
    }

    @Test("용량을 쓸 때, 알맞은 단위와 소수 한 자리로 나와야 한다", arguments: [
        (0, "0.0KB"), (186_400_000_000, "186.4GB"), (1_596_663_710, "1.6GB"), (2_000_000_000, "2.0GB"),
        (999_960_000, "1.0GB"), (319_900_000, "319.9MB"), (2_500_000_000_000_000, "2,500.0TB"),
    ])
    func formatsBytes(bytes: Int, text: String) {
        #expect(bytes.byteText == text)
    }
}

private extension FolderHomeModel {
    func hasFolder(_ name: String) -> Bool {
        loader.value?.cards.contains { $0.folder.name == name } == true
    }
}
