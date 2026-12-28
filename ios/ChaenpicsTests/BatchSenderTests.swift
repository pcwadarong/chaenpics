import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 백그라운드 시간을 받고 돌려준 횟수만 센다.
@MainActor
private final class CountingLifecycle: UploadCenter.Lifecycle {
    private(set) var begun = 0
    private(set) var ended = 0
    var state: UIApplication.State { .background }

    func beginBackgroundTask(expiration: @escaping @MainActor () -> Void) -> UIBackgroundTaskIdentifier {
        begun += 1
        return UIBackgroundTaskIdentifier(rawValue: begun)
    }

    func endBackgroundTask(_ id: UIBackgroundTaskIdentifier) { ended += 1 }
}

/// 옮기기와 삭제를 기다리지 않고 뒤에서 차례로 보내는 큐.
@MainActor
struct BatchSenderTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func trashedIds() async throws -> Set<Photo.ID> { Set(try await base.trashedPhotos().map(\.id)) }

    private func photos(_ ids: Set<Photo.ID>) -> [Photo] { library.photos.filter { ids.contains($0.id) } }

    private func folder(_ id: Folder.ID) throws -> Folder { try #require(library.folders.first { $0.id == id }) }

    private func trash(_ ids: Set<Photo.ID>, _ editor: PhotoEditor) -> BatchForm {
        BatchForm(target: BatchTarget(action: .trash, photos: photos(ids)), editor: editor)
    }

    private func move(_ ids: Set<Photo.ID>, to folderId: Folder.ID, _ editor: PhotoEditor) throws -> BatchForm {
        BatchForm(target: BatchTarget(action: .move(to: try folder(folderId)), photos: photos(ids)), editor: editor)
    }

    @Test("삭제와 옮기기를 이어서 눌렀을 때, 누른 순서대로 하나씩 보내고 보내는 동안 두 사진 모두 그리드에서 빠져야 한다", .timeLimit(.minutes(1)))
    func sendsInOrder() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let model = FolderDetailModel(folderId: "folder-inbox", repository: repository, editor: editor)
        await model.loader.load()
        let sender = editor.batchSender

        sender.send(trash(["photo-01"], editor))
        sender.send(try move(["photo-02"], to: "folder-keep", editor))
        #expect(sender.hiddenIds(shownEditCount: model.loader.appliedEditCount) == ["photo-01", "photo-02"])
        await repository.editGate.waitForCalls(1)
        #expect(await repository.editCalls.count == 1, "앞의 것이 끝나기 전에 다음 것을 보내지 않는다")

        await repository.editGate.open(1)
        await repository.editGate.waitForCalls(2)
        #expect(editor.batchChanges.map(\.summary) == ["사진 1장을 휴지통으로 보냈어요"], "되돌리기는 서버에 들어간 것부터 생긴다")
        await repository.editGate.open(2)
        await sender.untilIdle()
        #expect(editor.batchChanges.map(\.summary) == ["사진 1장을 휴지통으로 보냈어요", "사진 1장을 간직 폴더로 옮겼어요"])
        #expect(try await base.photo(id: "photo-02").folderId == "folder-keep")
        #expect(sender.failures.isEmpty && sender.waiting.isEmpty)
    }

    @Test("보내기가 끝났어도 화면이 결과를 넣기 전에는 숨긴 채 두어, 지운 사진이 한 번 다시 보이지 않아야 한다")
    func keepsHiddenUntilShown() async throws {
        let editor = PhotoEditor(repository: base)
        let model = FolderDetailModel(folderId: "folder-inbox", repository: base, editor: editor)
        await model.loader.load()
        let sender = editor.batchSender
        sender.send(trash(["photo-01"], editor))
        await sender.untilIdle()

        #expect(sender.hiddenIds(shownEditCount: model.loader.appliedEditCount) == ["photo-01"])
        #expect(model.loader.value?.items.contains { $0.photo.id == "photo-01" } == true, "화면은 아직 옛 값이다")
        model.loader.applySavedEdits()
        #expect(sender.hiddenIds(shownEditCount: model.loader.appliedEditCount).isEmpty)
        #expect(model.loader.value?.items.contains { $0.photo.id == "photo-01" } == false)
        let shown = try #require(model.loader.value?.hiding(sender.hiddenIds(shownEditCount: model.loader.appliedEditCount)))
        #expect(shown.photoCount == 9)
    }

    @Test("휴지통으로 보내는 사진만 사진 화면에서 빼고, 옮기는 사진은 빼지 않아야 한다", .timeLimit(.minutes(1)))
    func trashingIdsLeaveMovesOut() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let sender = editor.batchSender
        sender.send(try move(["photo-02"], to: "folder-keep", editor))
        sender.send(trash(["photo-01"], editor))
        #expect(sender.trashingIds(shownEditCount: 0) == ["photo-01"], "사진 정보에서 옮긴 사진은 보던 장에 남는다")
        #expect(sender.hiddenIds(shownEditCount: 0) == ["photo-01", "photo-02"])

        await repository.editGate.open(1)
        await repository.editGate.open(2)
        await sender.untilIdle()
        #expect(sender.trashingIds(shownEditCount: editor.savedEdits.count).isEmpty)
    }

    @Test("보내는 사진은 제목 옆 장 수와 그리드에서 같이 빠져야 한다")
    func hidingCountsDown() async throws {
        let model = FolderDetailModel(folderId: "folder-inbox", repository: base, editor: PhotoEditor(repository: base))
        await model.loader.load()
        let detail = try #require(model.loader.value)
        let shown = detail.hiding(["photo-01", "photo-02"])
        #expect(shown.photoCount == detail.photoCount - 2)
        #expect(!shown.grid(filter: .init(), expandedStackIds: []).photoIds.contains("photo-01"))
        #expect(detail.hiding([]).photoCount == detail.photoCount)
    }

    @Test("거절된 삭제는 사진을 돌려놓고, 다시 시도하면 같은 변경으로 한 번만 보내야 한다")
    func refusedTrashCanRetry() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .refuseUnverified : .normal })
        let editor = PhotoEditor(repository: repository)
        let sender = editor.batchSender
        let form = trash(["photo-01", "photo-02"], editor)
        sender.send(form)
        await sender.untilIdle()

        let failure = try #require(sender.failures.first)
        #expect(failure.failureMessage == "사진 2장을 삭제하지 못했어요" && sender.canRetry(failure))
        #expect(sender.hiddenIds(shownEditCount: editor.savedEdits.count).isEmpty, "사진이 제자리에 돌아온다")
        #expect(try await trashedIds().isEmpty)

        sender.retry(failure)
        sender.retry(failure)
        #expect(sender.waiting.count == 1, "같은 것을 두 번 넣지 않는다")
        #expect(await form.sent())
        #expect(try await trashedIds() == ["photo-01", "photo-02"])
        #expect(editor.batchChanges.map(\.count) == [2] && sender.failures.isEmpty)
    }

    @Test("늦어질 때만 '옮기는 중'을 보이고 큐가 빌 때까지 남겨야 하며, 빨리 끝나면 보이지 않아야 한다", .timeLimit(.minutes(1)))
    func showsProgressOnlyWhenSlow() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let slow = BatchSender(editor: editor, progressDelay: .zero, lifecycle: CountingLifecycle())
        slow.send(try move(["photo-01", "photo-02"], to: "folder-keep", editor))
        slow.send(trash(["photo-03"], editor))
        try await waitUntil { slow.isSlow }
        #expect(slow.waiting.first?.progressMessage == "사진 2장 옮기는 중")
        await repository.editGate.open(1)
        await repository.editGate.waitForCalls(2)
        #expect(slow.isSlow && slow.waiting.first?.progressMessage == "사진 1장 삭제하는 중", "이어서 보내는 동안 깜빡이지 않는다")
        await repository.editGate.open(2)
        await slow.untilIdle()
        #expect(!slow.isSlow)

        let fastEditor = PhotoEditor(repository: base)
        let fast = BatchSender(editor: fastEditor, progressDelay: .seconds(60), lifecycle: CountingLifecycle())
        fast.send(trash(["photo-04"], fastEditor))
        await fast.untilIdle()
        #expect(!fast.isSlow && fast.failures.isEmpty)
    }

    @Test("보내는 동안 앱이 뒤로 가도 이어 보내도록 백그라운드 시간을 한 번 받고, 다 보내면 돌려줘야 한다", .timeLimit(.minutes(1)))
    func holdsBackgroundTime() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let lifecycle = CountingLifecycle()
        let sender = BatchSender(editor: editor, lifecycle: lifecycle)
        sender.send(trash(["photo-01"], editor))
        sender.send(trash(["photo-02"], editor))
        await repository.editGate.waitForCalls(1)
        #expect(lifecycle.begun == 1 && lifecycle.ended == 0)
        await repository.editGate.open(1)
        await repository.editGate.waitForCalls(2)
        await repository.editGate.open(2)
        await sender.untilIdle()
        #expect(lifecycle.begun == 1 && lifecycle.ended == 1)
        #expect(try await trashedIds() == ["photo-01", "photo-02"])
    }

    @Test("보내는 중에 그 화면을 떠나도 끝까지 보내고 결과가 편집기에 남아야 한다", .timeLimit(.minutes(1)))
    func outlivesScreen() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenRefuse : .normal })
        let editor = PhotoEditor(repository: repository)
        do {
            let model = FolderDetailModel(folderId: "folder-inbox", repository: repository, editor: editor)
            await model.loader.load()
            editor.batchSender.send(try move(["photo-01"], to: "folder-keep", editor))
        }
        await repository.editGate.waitForCalls(1)
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        #expect(editor.batchSender.failures.map(\.failureMessage) == ["사진 1장을 옮기지 못했어요"])

        // 다시 들어온 화면은 서버의 값(받은 편지함)을 그대로 보인다.
        let model = FolderDetailModel(folderId: "folder-inbox", repository: repository, editor: editor)
        await model.loader.load()
        let shown = model.loader.value?.hiding(editor.batchSender.hiddenIds(shownEditCount: model.loader.appliedEditCount))
        #expect(shown?.items.contains { $0.photo.id == "photo-01" } == true)
    }

    @Test("늦어지면 도는 표시와 할 일이, 보내지 못하면 이유와 다시 시도가 탭 아래 알림에 보여야 한다", .timeLimit(.minutes(1)))
    func noticeShowsProgressAndFailure() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenRefuse : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(BatchUndoNotice(editor: editor))
        editor.batchSender.send(trash(["photo-01"], editor))
        try await screen.find("사진 1장 삭제하는 중")

        await repository.editGate.open(1)
        try await screen.find("사진 1장을 삭제하지 못했어요")
        #expect(!screen.exists("사진 1장 삭제하는 중"))
        try await screen.tap("다시 시도")
        try await screen.find("사진 1장을 휴지통으로 보냈어요")
        #expect(!screen.exists("사진 1장을 삭제하지 못했어요"))
    }

    // MARK: - 답을 잃었을 때

    /// 줄에 넣고 끝날 때까지 기다린다. 저장했으면 true.
    private func queued(_ form: BatchForm) async -> Bool {
        form.editor.batchSender.send(form)
        return await form.sent()
    }

    @Test("답을 잃은 삭제가 서버에 들어갔을 때, 같은 변경으로 기록을 받아 되돌리기가 나와야 한다", .timeLimit(.minutes(1)))
    func lostTrashThatLandedSucceeds() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = trash(["photo-01"], editor)
        #expect(await queued(form))
        #expect(editor.batchChanges.map(\.count) == [1] && editor.batchSender.failures.isEmpty)
        try await editor.undo(try #require(editor.batchChanges.last))
        #expect(try await trashedIds().isEmpty, "기록이 하나라 한 번에 되돌아간다")
    }

    @Test("답을 잃은 옮기기가 서버에 들어갔을 때, 같은 변경으로 기록을 받아 되돌리기가 나와야 한다", .timeLimit(.minutes(1)))
    func lostMoveThatLandedSucceeds() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = try move(["photo-01"], to: "folder-keep", editor)
        #expect(await queued(form))
        #expect(editor.batchChanges.map(\.count) == [1] && editor.batchSender.failures.isEmpty)
        #expect(await repository.editCalls.count == 2, "들어간 것을 다시 보낸 한 번뿐이다")
    }

    /// 실패한 뒤 그 사진을 다른 길로 `folder-blog`에 옮기고, 남아 있던 다시 시도를 누른다.
    private func retryAfterMovedElsewhere(_ make: (PhotoEditor) throws -> BatchForm) async throws -> BatchSender.Sending {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let failed = try make(editor)
        #expect(await !queued(failed))
        let failure = try #require(editor.batchSender.failures.first)
        #expect(!failure.form.isUncertain && editor.batchSender.canRetry(failure), "다시 읽어 안 들어간 것을 알았다")
        _ = try await base.editPhotos(["photo-01": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        editor.batchSender.retry(failure)
        await editor.batchSender.untilIdle()
        #expect(try await base.photo(id: "photo-01").folderId == "folder-blog")
        return try #require(editor.batchSender.failures.first)
    }

    @Test("지우기에 실패한 사진을 다른 폴더로 옮긴 뒤 옛 다시 시도를 누르면, 다시 확인해 아무것도 지우지 않아야 한다", .timeLimit(.minutes(1)))
    func staleTrashRetryStops() async throws {
        let failure = try await retryAfterMovedElsewhere { trash(["photo-01"], $0) }
        #expect(try await trashedIds().isEmpty)
        #expect(failure.failureMessage == "그사이 사진이 바뀌어 아무것도 삭제하지 않았어요")
    }

    @Test("옮기기에 실패한 사진을 다른 폴더로 옮긴 뒤 옛 다시 시도를 누르면, 다시 확인해 아무것도 옮기지 않아야 한다", .timeLimit(.minutes(1)))
    func staleMoveRetryStops() async throws {
        let failure = try await retryAfterMovedElsewhere { try move(["photo-01"], to: "folder-keep", $0) }
        #expect(failure.failureMessage == "그사이 사진이 바뀌어 아무것도 옮기지 않았어요")
    }

    @Test("실패한 사진에 뒤의 옮기기나 삭제가 들어가면, 남아 있던 옛 다시 시도는 없어져야 한다",
          .timeLimit(.minutes(1)), arguments: [true, false])
    func laterWriteClearsStaleRetry(failedTrash: Bool) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let failed = failedTrash ? trash(["photo-01"], editor) : try move(["photo-01"], to: "folder-keep", editor)
        #expect(await !queued(failed))
        #expect(editor.batchSender.failures.count == 1)
        let later = failedTrash ? try move(["photo-01", "photo-02"], to: "folder-blog", editor) : trash(["photo-01"], editor)
        #expect(await queued(later))
        #expect(editor.batchSender.failures.isEmpty)
    }

    @Test("답을 잃은 뒤 다시 읽어 보니 일부만 바뀌어 있을 때, 더 보내지 않고 닫기만 남겨야 한다", .timeLimit(.minutes(1)))
    func partlyChangedStops() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.batchSender.send(trash(["photo-01", "photo-02"], editor))
        await repository.editGate.waitForCalls(1)
        _ = try await base.trashPhotos(["photo-02"], confirmedCount: nil, changeId: PhotoChange.newId())
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        let failure = try #require(editor.batchSender.failures.first)
        #expect(failure.failureMessage == "사진 일부가 이미 바뀌어 있어 더 삭제하지 않았어요")
        #expect(!editor.batchSender.canRetry(failure))
        #expect(try await trashedIds() == ["photo-02"])
        #expect(await repository.editCalls.count == 1)
    }

    @Test("답을 잃고 다시 읽지도 못했을 때, 확인하지 못했다고 알리고 다시 시도는 먼저 읽어 바뀐 사진에 보내지 않아야 한다",
          .timeLimit(.minutes(1)))
    func unreadRetryReadsFirst() async throws {
        // 확인 읽기는 되고, 보내기와 다시 읽기는 닿지 못한다.
        let repository = MockPhotoRepository(library: library, trouble: .init(readsBeforeFailure: 1, failedReadCount: 1, failedEditCount: 1))
        let editor = PhotoEditor(repository: repository)
        #expect(await !queued(trash(["photo-01"], editor)))
        let failure = try #require(editor.batchSender.failures.first)
        #expect(failure.failureMessage == "삭제됐는지 확인하지 못했어요" && editor.batchSender.canRetry(failure))

        _ = try await repository.editPhotos(["photo-01": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        editor.batchSender.retry(failure)
        await editor.batchSender.untilIdle()
        #expect(try await repository.photo(id: "photo-01").deletedAt == nil, "다른 폴더로 옮긴 사진을 지우지 않는다")
        #expect(editor.batchSender.failures.first?.failureMessage == "그사이 사진이 바뀌어 아무것도 삭제하지 않았어요")
    }

    // MARK: - 로그아웃

    @Test("로그아웃하면 줄에 남은 것은 보내지 않고 알림도 지워야 한다", .timeLimit(.minutes(1)))
    func stopDropsQueue() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let sender = editor.batchSender
        sender.send(trash(["photo-01"], editor))
        sender.send(try move(["photo-02"], to: "folder-keep", editor))
        await repository.editGate.waitForCalls(1)
        sender.stop()
        await repository.editGate.open(1)
        await sender.untilIdle()
        #expect(await repository.editCalls.count == 1, "보내던 하나는 끝까지 가고 나머지는 보내지 않는다")
        #expect(sender.waiting.isEmpty && sender.failures.isEmpty)
        #expect(try await base.photo(id: "photo-02").folderId == "folder-inbox")
        sender.send(trash(["photo-03"], editor))
        #expect(sender.waiting.isEmpty, "멈춘 뒤에는 받지 않는다")
    }

    // MARK: - 하위 폴더

    @Test("하위 폴더의 사진을 보내는 동안, 그 카드 장 수도 제목 옆 수와 같이 줄어야 한다")
    func hidingCountsSubfolders() async throws {
        let day1 = try #require(library.folders.first { $0.name == "1일차" })
        let photoId = try #require(library.photos.first { $0.folderId == day1.id && $0.deletedAt == nil }).id
        let model = FolderDetailModel(folderId: "folder-jeju", repository: base, editor: PhotoEditor(repository: base))
        await model.loader.load()
        let shown = try #require(model.loader.value?.hiding([photoId]))
        #expect(shown.photoCount == 26)
        #expect(shown.subfolders.map { "\($0.folder.name) \($0.photoCount)" } == ["1일차 11", "2일차 11"])
    }
}

/// 로그인이 끝날 때만 줄을 멈춘다(`LoginGate`의 `SessionEnding`).
@MainActor
struct SessionEndingTests {
    @Test("로그인이 끝나면 등록한 편집기의 줄을 멈추고, 다시 로그인한 새 편집기는 보낼 수 있어야 한다", .timeLimit(.minutes(1)))
    func stopsOnlyTheEndedLogin() async throws {
        let library = try MockLibrary.load()
        let base = MockPhotoRepository(library: library)
        let session = SessionEnding()
        let trash = { (editor: PhotoEditor) in
            BatchForm(target: BatchTarget(action: .trash, photos: library.photos.filter { $0.id == "photo-01" }), editor: editor)
        }

        let ended = PhotoEditor(repository: base)
        session.onEnd(of: ended) { ended.batchSender.stop() }
        session.onEnd(of: ended) { ended.batchSender.stop() }
        session.end()
        ended.batchSender.send(trash(ended))
        await ended.batchSender.untilIdle()
        #expect(ended.batchSender.waiting.isEmpty && ended.batchChanges.isEmpty, "멈춘 줄은 새로 받지 않는다")
        #expect(try await base.trashedPhotos().isEmpty)

        let signedIn = PhotoEditor(repository: base)
        session.onEnd(of: signedIn) { signedIn.batchSender.stop() }
        signedIn.batchSender.send(trash(signedIn))
        await signedIn.batchSender.untilIdle()
        #expect(signedIn.batchChanges.map(\.summary) == ["사진 1장을 휴지통으로 보냈어요"])
        #expect(try await base.trashedPhotos().map(\.id) == ["photo-01"])
    }
}
