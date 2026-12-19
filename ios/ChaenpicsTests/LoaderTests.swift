import Foundation
import Testing
import UIKit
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

    @Test("홈을 읽는 중에 폴더를 만들었을 때, 앞서 시작한 읽기가 늦게 끝나도 새 폴더가 목록에 있어야 한다")
    func createdFolderSurvivesSlowRead() async throws {
        let repository = SlowFirstReadRepository(base: MockPhotoRepository(library: try .load()))
        let model = FolderHomeModel(repository: repository)
        let firstRead = Task { await model.loader.load() }
        await repository.gate.waitForCalls(1)

        try await model.createFolder(name: "새 폴더")
        await repository.gate.open(1)
        await firstRead.value

        #expect(model.loader.value?.cards.contains { $0.folder.name == "새 폴더" } == true)
    }

    @Test("이미 있는 이름이었을 때, 에러를 알리면서 홈도 다시 읽어야 한다")
    func duplicateNameReloadsHome() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let model = FolderHomeModel(repository: repository)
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

    @Test("네트워크 요청이 취소되었을 때, 실패로 보이지 않아야 한다")
    func urlCancellationIsNotFailure() async {
        let loader = Loader<Int> { throw URLError(.cancelled) }
        await loader.load()

        #expect(!loader.isFailed)
    }

    @Test("다시 읽기에 실패했을 때, 보이던 값은 남아야 한다")
    func failedReloadKeepsValue() async {
        let calls = Counter()
        let loader = Loader {
            let call = await calls.next()
            if call > 1 { throw URLError(.notConnectedToInternet) }
            return call
        }
        await loader.load()
        await loader.load()

        #expect(loader.value == 1)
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
    @Test("저장 중에 다시 저장했을 때, 폴더는 한 번만 만들고 그동안 저장 중으로 보여야 한다")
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

private extension Loader {
    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}

/// 부른 순서대로 번호를 받고, 그 번호가 열릴 때까지 기다린다.
private actor Gate {
    private(set) var calls = 0
    private var opened: Set<Int> = []

    func enter() async -> Int {
        calls += 1
        let call = calls
        while !opened.contains(call) { try? await Task.sleep(for: .milliseconds(1)) }
        return call
    }

    func open(_ call: Int) { opened.insert(call) }

    func waitForCalls(_ count: Int) async {
        while calls < count { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

private actor Counter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

/// 첫 폴더 목록만 늦게 돌려준다. 값은 부른 순간의 것이라, 그 뒤에 만든 폴더가 들어 있지 않다.
private struct SlowFirstReadRepository: PhotoRepository {
    let base: MockPhotoRepository
    let gate = Gate()
    private let reads = Counter()

    init(base: MockPhotoRepository) { self.base = base }

    func folders() async throws -> [Folder] {
        let folders = try await base.folders()
        if await reads.next() == 1 { _ = await gate.enter() }
        return folders
    }

    func inboxFolderId() async throws -> Folder.ID { try await base.inboxFolderId() }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await base.createFolder(name: name, parentId: parentId)
    }
    func allPhotos() async throws -> [Photo] { try await base.allPhotos() }
    func photos(in folderId: Folder.ID) async throws -> [Photo] { try await base.photos(in: folderId) }
    func photo(id: Photo.ID) async throws -> Photo { try await base.photo(id: id) }
    func memos() async throws -> [Memo] { try await base.memos() }
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        try await base.thumbnail(for: photoId, size: size)
    }
}

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<2_000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("2초 안에 조건이 맞지 않았다")
}
