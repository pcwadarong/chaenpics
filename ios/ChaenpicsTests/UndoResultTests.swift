import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 알림에서 되돌린 결과가 알림이 사라지거나 바뀌어도 남는지. 되돌리기 알림이 말없이 사라졌다면 되돌린 것이어야 한다.
@MainActor
struct UndoResultTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private struct Unreachable: Error {}

    @Test("라이브 끄기를 되돌리려는데 영상이 지워졌을 때, 되돌리기 알림은 빠져도 지워졌다는 알림이 닫을 때까지 남아야 한다")
    func erasedLiveVideoFailureStays() async throws {
        let editor = PhotoEditor(repository: base)
        let live = try await base.photo(id: "photo-03")
        try await editor.apply(BatchTarget(action: .liveVideo(false), photos: [live]), changeId: "live-off")
        let change = try #require(editor.batchChanges.last)
        await base.eraseLiveVideos(["photo-03"])
        let screen = try HostedScreen(VStack {
            SaveNotices(editor: editor)
            BatchUndoNotice(editor: editor)
        })

        #expect(await !editor.runUndo(change.id, prompt: change.undoPrompt(in: editor)))

        // 편집기는 다시 해도 같다고 보고 되돌리기 알림을 없앤다. 결과는 편집기에 남는다.
        #expect(editor.batchChanges.isEmpty)
        let failure = try #require(editor.undoFailures.first)
        #expect(failure.message == "영상이 이미 지워졌어요. 라이브를 다시 켤 수 없어 되돌리지 않았어요")
        #expect(!failure.form.canUndo)
        try await screen.find(failure.message)
        #expect(!screen.exists("다시 시도"))

        try await screen.tap("닫기")
        #expect(editor.undoFailures.isEmpty)
    }

    @Test("되돌리는 사이 고르기를 시작하고 새 알림이 왔을 때, 되돌리지 못한 결과는 가려진 알림과 상관없이 남아야 한다")
    func failureOutlivesHiddenAndReplacedNotice() async throws {
        let editor = PhotoEditor(repository: base)
        try await editor.apply(
            BatchTarget(action: .trash, photos: [try await base.photo(id: "photo-40")]), changeId: "first"
        )
        let first = try #require(editor.batchChanges.last)
        let gate = Gate()
        let prompt = UndoPrompt(
            title: first.undoTitle, detail: first.undoDetail, count: first.count,
            laterChange: first.laterChange, fileName: { _ in nil }
        ) {
            _ = await gate.enter()
            throw Unreachable()
        }
        // 고르는 중이라 되돌리기 알림은 가려져 있다.
        let screen = try HostedScreen(VStack {
            SaveNotices(editor: editor)
            BatchUndoNotice(editor: editor, isHidden: true)
        })

        let undo = Task { await editor.runUndo(first.id, prompt: prompt) }
        await gate.waitForCalls(1)
        #expect(editor.undoingIds == [first.id])
        // 되돌리는 동안 같은 변경을 다시 보내지 않는다.
        #expect(await !editor.runUndo(first.id, prompt: prompt))

        // 다른 사진을 버려 새 알림이 온다.
        try await editor.apply(
            BatchTarget(action: .trash, photos: [try await base.photo(id: "photo-52")]), changeId: "second"
        )
        await gate.open(1)
        #expect(await !undo.value)

        #expect(editor.undoingIds.isEmpty)
        let failure = try #require(editor.undoFailures.first)
        #expect(failure.id == first.id && failure.message == "되돌리지 못했어요. 다시 시도해 주세요")
        try await screen.find(failure.message)
        #expect(screen.exists("다시 시도"))
        // 새 알림이 와도 실패는 앞 변경의 것으로 남고, 앞 변경은 되돌리지 않았으니 기록에도 남는다.
        #expect(editor.batchChanges.map(\.id) == ["first", "second"])
    }

    @Test("실패 알림에서 다시 시도해 되돌렸을 때, 실패 알림이 사라지고 사진이 돌아와야 한다")
    func retryClearsFailure() async throws {
        let editor = PhotoEditor(repository: base)
        let photo = try await base.photo(id: "photo-40")
        try await editor.apply(BatchTarget(action: .trash, photos: [photo]), changeId: "trash")
        let change = try #require(editor.batchChanges.last)
        var fails = true
        let real = change.undoPrompt(in: editor)
        let prompt = UndoPrompt(
            title: real.title, detail: real.detail, count: real.count, laterChange: real.laterChange, fileName: real.fileName
        ) {
            if fails { throw Unreachable() }
            try await real.undo()
        }

        #expect(await !editor.runUndo(change.id, prompt: prompt))
        #expect(editor.undoFailures.count == 1)
        fails = false
        #expect(await editor.runUndo(change.id, prompt: prompt))
        #expect(editor.undoFailures.isEmpty && editor.batchChanges.isEmpty)
        #expect(try await base.photo(id: "photo-40").deletedAt == nil)
    }
}
