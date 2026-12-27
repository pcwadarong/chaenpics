import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 되돌리기 알림이 잠깐 떴다 저절로 사라지는 때. 기다림은 `Gate`로 정하고, 화면은 `HostedScreen`으로 짧은 시간을 줘서 본다.
@MainActor
struct NoticeLifetimeTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func trash(_ photoId: Photo.ID, in editor: PhotoEditor, changeId: PhotoChange.ID) async throws {
        let photo = try #require(library.photos.first { $0.id == photoId })
        try await editor.apply(BatchTarget(action: .trash, photos: [photo]), changeId: changeId)
    }

    // MARK: - 기다리는 시간

    @Test("평소에는 5초 뒤에 사라지고, 확인하는 중이거나 VoiceOver, 스위치 제어를 켰으면 저절로 사라지지 않아야 한다")
    func durationStopsWhenPausedOrAssisted() {
        #expect(NoticeLifetime.success == .seconds(5))
        #expect(NoticeLifetime.duration(isPaused: false, usesAssistiveTech: false, base: .seconds(5)) == .seconds(5))
        #expect(NoticeLifetime.duration(isPaused: true, usesAssistiveTech: false, base: .seconds(5)) == nil)
        #expect(NoticeLifetime.duration(isPaused: false, usesAssistiveTech: true, base: .seconds(5)) == nil)
    }

    @Test("기다림이 끝났을 때, 그때에야 알림을 치워야 한다")
    func dismissesWhenWaitEnds() async {
        let gate = Gate()
        var dismissed = 0
        let timer = Task { @MainActor in
            await NoticeLifetime.expire(after: .seconds(5), sleep: { _ in _ = await gate.enter() }) { dismissed += 1 }
        }
        await gate.waitForCalls(1)
        #expect(dismissed == 0)
        await gate.open(1)
        await timer.value
        #expect(dismissed == 1)
    }

    @Test("새 알림이 와서 앞의 기다림이 취소됐을 때, 기다림이 끝나도 아무것도 치우지 않아야 한다")
    func cancelledWaitKeepsNotice() async {
        let gate = Gate()
        var dismissed = 0
        let timer = Task { @MainActor in
            await NoticeLifetime.expire(after: .seconds(5), sleep: { _ in _ = await gate.enter() }) { dismissed += 1 }
        }
        await gate.waitForCalls(1)
        timer.cancel()
        await gate.open(1)
        await timer.value
        #expect(dismissed == 0)
    }

    @Test("기다리는 시간이 없을 때, 기다리지도 치우지도 않아야 한다")
    func noDurationNeverDismisses() async {
        var slept = false
        var dismissed = false
        await NoticeLifetime.expire(after: nil, sleep: { _ in slept = true }) { dismissed = true }
        #expect(!slept && !dismissed)
    }

    @Test("알림이 사라지면 되돌릴 다른 길이 없는 변경일 때, 그 알림만 닫을 때까지 남아야 한다")
    func onlyUnrecoverableChangesStay() async throws {
        let base = MockPhotoRepository(library: library)
        let borrowed = try #require(
            PlaceBorrowing.suggestions(for: try await base.photo(id: "photo-42"), among: try await base.allPhotos()).first
        )
        let folder = try #require(library.folders.first)
        let staying: [NoticeLifetime.Kind] = [
            .batch(.place(borrowed)), .tagDeletion, .person,
        ]
        let leaving: [NoticeLifetime.Kind] = [
            .batch(.trash), .batch(.restore), .batch(.move(to: folder)), .batch(.favorite(true)), .batch(.tags(adding: [], removing: [])),
            .batch(.shift(minutes: 30)), .batch(.liveVideo(false)), .similar, .edit,
        ]
        #expect(staying.allSatisfy(NoticeLifetime.staysUntilClosed))
        #expect(!leaving.contains(where: NoticeLifetime.staysUntilClosed))
    }

    // MARK: - 다른 알림을 지우지 않기

    @Test("앞 알림의 시간이 다 됐을 때, 그사이 새로 바꾼 것의 알림은 남아야 한다")
    func oldTimerKeepsNewChange() async throws {
        let editor = PhotoEditor(repository: MockPhotoRepository(library: library))
        try await trash("photo-40", in: editor, changeId: "first")
        try await trash("photo-52", in: editor, changeId: "second")

        editor.expireBatchChange("first")
        #expect(editor.batchChanges.map(\.id) == ["first", "second"])

        editor.expireBatchChange("second")
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("날짜를 한꺼번에 바꾼 알림이 사라졌을 때, 사진 정보의 날짜 되돌리기는 남아야 한다")
    func expiringKeepsDateUndo() async throws {
        let editor = PhotoEditor(repository: MockPhotoRepository(library: library))
        let photo = try #require(library.photos.first { $0.id == "photo-40" })
        try await editor.apply(BatchTarget(action: .shift(minutes: 30), photos: [photo]), changeId: "shift")
        editor.expireBatchChange("shift")
        #expect(editor.batchChanges.isEmpty)
        #expect(editor.lastDateChange(of: "photo-40")?.id == "shift")
    }

    // MARK: - 화면

    @Test("휴지통으로 보낸 알림은 정한 시간 뒤 사라지고, 새로 보내면 그 알림의 시간을 처음부터 다시 세야 한다")
    func hostedNoticeExpiresAndRestarts() async throws {
        let editor = PhotoEditor(repository: MockPhotoRepository(library: library))
        let screen = try HostedScreen(BatchUndoNotice(editor: editor).environment(\.noticeLifetime, .seconds(1)))

        try await trash("photo-40", in: editor, changeId: "first")
        try await screen.find("사진 1장을 휴지통으로 보냈어요")
        // X 없이 사라진다. VoiceOver가 꺼진 동안은 닫기가 없다.
        #expect(!screen.exists("알림 닫기"))

        try await Task.sleep(for: .milliseconds(500))
        try await trash("photo-52", in: editor, changeId: "second")
        // 앞 알림의 1초가 지난 뒤에도 새 알림은 남는다.
        try await Task.sleep(for: .milliseconds(800))
        #expect(editor.batchChanges.last?.id == "second")
        #expect(screen.exists("되돌리기"))

        for _ in 0..<300 where !editor.batchChanges.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("장소를 빌려 온 알림은 시간이 지나도 남고, 닫기를 누르면 사라져야 한다")
    func placeNoticeStaysUntilClosed() async throws {
        let base = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: base)
        let screen = try HostedScreen(BatchUndoNotice(editor: editor).environment(\.noticeLifetime, .milliseconds(100)))
        let photo = try await base.photo(id: "photo-42")
        let place = try #require(PlaceBorrowing.suggestions(for: photo, among: try await base.allPhotos()).first)
        try await editor.apply(BatchTarget(action: .place(place), photos: [photo]), changeId: "place")

        try await screen.find("사진 1장에 같은 날 사진의 장소를 넣었어요")
        try await Task.sleep(for: .milliseconds(600))
        #expect(editor.batchChanges.last?.id == "place")
        try await screen.tap("알림 닫기")
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("묶음 바꾸기를 저장하지 못했을 때, 그 알림은 시간이 지나도 남아야 한다")
    func failureStays() async throws {
        var trashedLibrary = library
        let index = try #require(trashedLibrary.photos.firstIndex { $0.id == "photo-48" })
        trashedLibrary.photos[index].deletedAt = .now
        let editor = PhotoEditor(repository: MockPhotoRepository(library: trashedLibrary))
        let screen = try HostedScreen(SimilarNotices(editor: editor).environment(\.noticeLifetime, .milliseconds(100)))

        #expect(await !editor.editSimilar(.cover("group-1", "photo-48")))
        let message = try #require(editor.failedSimilar?.message)
        try await screen.find(message)

        try await Task.sleep(for: .milliseconds(600))
        #expect(editor.failedSimilar != nil)
        #expect(screen.exists(message) && screen.exists("닫기"))
    }
}
