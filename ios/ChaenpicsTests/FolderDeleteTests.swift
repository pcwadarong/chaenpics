import Foundation
import Testing
@testable import Chaenpics

/// 폴더 지우기(api/README "폴더만 지우기", "안의 것까지 휴지통으로와 복구")의 계획, 글, 보내기, 되돌리기.
/// 목데이터: 여행 / 2026.10 제주(바로 든 사진 4장, 1일차 12장, 2일차 11장).
@MainActor
struct FolderDeleteTests {
    private static func folder(_ id: Folder.ID, in repository: any PhotoRepository) async throws -> Folder {
        try #require(try await repository.folders().first { $0.id == id })
    }

    private static func plan(_ id: Folder.ID, in repository: any PhotoRepository) async throws -> FolderDeletePlan {
        let folders = try await repository.folders()
        return FolderDeletePlan(
            folder: try #require(folders.first { $0.id == id }), folders: folders, photos: try await repository.allPhotos()
        )
    }

    // MARK: 계획과 글

    @Test("고르기 시트의 수는 폴더만 지우기면 바로 든 것, 휴지통으로면 하위 폴더까지와 자기를 센 것이어야 한다")
    func planCountsDirectAndWhole() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let jeju = try await Self.plan("folder-jeju", in: repository)

        #expect(jeju.removing == FolderCounts(photoCount: 4, folderCount: 2))
        #expect(jeju.trashing == FolderCounts(photoCount: 27, folderCount: 3))
        #expect(jeju.parent?.name == "여행")
        #expect(!jeju.isEmpty)
        #expect(jeju.trashedFolderIds == ["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"])
    }

    @Test("버튼 아래 글은 갈 곳과 수를, 휴지통 확인 창은 수와 되돌릴 수 있는 기간을 말해야 한다")
    func sheetWording() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let jeju = try await Self.plan("folder-jeju", in: repository)
        #expect(jeju.removeDetail == "안의 사진 4장과 폴더 2개는 여행 폴더로 옮겨요")
        #expect(jeju.trashDetail == "사진 27장과 하위 폴더 2개도 휴지통으로 가요")
        #expect(jeju.trashConfirmation == "2026.10 제주 폴더와 하위 폴더 2개, 사진 27장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")

        // 맨 위 폴더면 사진은 받은 편지함, 폴더는 맨 위로 간다.
        let keep = try await Self.plan("folder-keep", in: repository)
        #expect(keep.removeDetail == "안의 사진 6장은 받은 편지함으로 옮겨요")
        #expect(keep.trashDetail == "사진 6장도 휴지통으로 가요")
        #expect(keep.trashConfirmation == "간직 폴더와 사진 6장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")

        let travel = try await Self.plan("folder-travel", in: repository)
        #expect(travel.removeDetail == "안의 폴더 1개는 맨 위로 옮겨요")
        #expect(travel.trashConfirmation == "여행 폴더와 하위 폴더 3개, 사진 27장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
    }

    @Test("앱이 이름으로 찾는 맨 위 폴더만, 지우면 멈추는 것을 한 줄로 알려야 한다")
    func deleteNoteOnlyForLookedUpFolders() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(try await Self.folder("folder-blog", in: repository).deleteNote == "지우면 정리 탭과 알림이 이 폴더를 찾지 못해요")
        #expect(try await Self.folder("folder-travel", in: repository).deleteNote?.hasPrefix("지우면 여행 목록과") == true)
        #expect(try await Self.folder("folder-archive", in: repository).deleteNote?.hasPrefix("지우면 캡처를") == true)
        #expect(try await Self.folder("folder-keep", in: repository).deleteNote == nil)
    }

    // MARK: 보내기

    @Test("사진도 하위 폴더도 없는 폴더는 시트 없이 바로 지우고 되돌리기 알림이 저절로 사라져야 한다", .timeLimit(.minutes(1)))
    func emptyFolderIsDeletedWithoutAsking() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let empty = try await repository.createFolder(name: "빈 폴더", parentId: nil)
        let deleter = FolderDeleter(repository: repository)

        await deleter.choose(empty)
        #expect(deleter.choosing == nil)
        await deleter.untilIdle()

        #expect(try await repository.folders().contains { $0.id == empty.id } == false)
        let done = try #require(deleter.deletions.last)
        #expect(done.deletion.mode == .remove)
        #expect(!done.staysOpen)
        #expect(done.summary == "빈 폴더 폴더를 지웠어요")
    }

    @Test("폴더만 지우면 바로 든 사진과 하위 폴더가 위 폴더로 가고, 그 안에 있던 화면을 닫을 폴더로 알려야 한다", .timeLimit(.minutes(1)))
    func removeLiftsContents() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        let before = deleter.changeCount

        await deleter.choose(try await Self.folder("folder-jeju", in: repository))
        let plan = try #require(deleter.choosing)
        deleter.send(plan, mode: .remove)
        #expect(deleter.choosing == nil)
        await deleter.untilIdle()

        let folders = try await repository.folders()
        #expect(!folders.contains { $0.id == "folder-jeju" })
        #expect(folders.filter { $0.parentId == "folder-travel" }.map(\.name).sorted() == ["1일차", "2일차"])
        #expect(try await repository.photos(in: "folder-travel").count == 4)
        #expect(deleter.justGone.folderIds == ["folder-jeju"])
        #expect(deleter.changeCount > before)
        let done = try #require(deleter.deletions.last)
        #expect(done.deletion.photoCount == 4)
        // 알림이 사라지면 되돌릴 길이 없어 닫을 때까지 남는다.
        #expect(done.staysOpen)
    }

    @Test("안의 것까지 휴지통으로 보내면 하위 폴더까지 사진이 휴지통에 가고 폴더가 모두 빠져야 한다", .timeLimit(.minutes(1)))
    func trashSendsWholeSubtree() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)

        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .trash)
        await deleter.untilIdle()

        let folders = try await repository.folders()
        #expect(!folders.contains { ["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"].contains($0.id) })
        #expect(try await repository.allPhotos().count == 60 - 27)
        #expect(try await repository.trashedPhotos().count == 27)
        #expect(deleter.justGone.folderIds == ["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"])
        #expect(deleter.deletions.last?.summary == "2026.10 제주 폴더를 휴지통으로 보냈어요")
        #expect(deleter.deletions.last?.staysOpen == false)
    }

    @Test("고르기 버튼을 두 번 눌렀을 때 한 번만 지워야 한다", .timeLimit(.minutes(1)))
    func doublePressSendsOnce() async throws {
        let base = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: base)
        let plan = try await Self.plan("folder-keep", in: base)

        deleter.send(plan, mode: .remove)
        deleter.send(plan, mode: .remove)
        deleter.send(plan, mode: .trash)
        #expect(deleter.waiting.count == 1)
        await deleter.untilIdle()

        #expect(deleter.deletions.count == 1)
        #expect(deleter.failures.isEmpty)
        #expect(try await base.trashedPhotos().isEmpty)
    }

    @Test("인터넷이 없을 때 지우지 않았거나 모른다고 알리고, 다시 시도는 같은 변경 id로 한 번만 지워야 한다", .timeLimit(.minutes(1)))
    func offlineFailsThenRetriesWithSameChange() async throws {
        var trouble = MockPhotoRepository.Trouble()
        trouble.failedEditCount = 1
        let repository = MockPhotoRepository(library: try .load(), trouble: trouble)
        let deleter = FolderDeleter(repository: repository)

        deleter.send(try await Self.plan("folder-keep", in: repository), mode: .remove)
        await deleter.untilIdle()
        let failure = try #require(deleter.failures.first)
        #expect(failure.reason == .unknown)
        #expect(failure.message == "간직 폴더를 지웠는지 확인하지 못했어요")
        #expect(deleter.justGone.serial == 0)
        #expect(try await repository.folders().contains { $0.id == "folder-keep" })

        deleter.retry(failure)
        await deleter.untilIdle()
        #expect(deleter.failures.isEmpty)
        #expect(deleter.deletions.map(\.id) == [failure.request.changeId])
        #expect(!(try await repository.folders().contains { $0.id == "folder-keep" }))
    }

    @Test("지워졌는데 답을 받지 못했을 때, 다시 시도가 같은 변경 id로 두 번 지우지 않고 되돌리기를 받아야 한다", .timeLimit(.minutes(1)))
    func lostAnswerRetryReplays() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let deleter = FolderDeleter(repository: repository)

        deleter.send(try await Self.plan("folder-jeju", in: base), mode: .remove)
        await deleter.untilIdle()
        let failure = try #require(deleter.failures.first)
        #expect(failure.reason == .unknown)
        #expect(!(try await base.folders().contains { $0.id == "folder-jeju" }))

        deleter.retry(failure)
        await deleter.untilIdle()
        #expect(deleter.failures.isEmpty)
        #expect(deleter.deletions.map(\.id) == [failure.request.changeId])
        #expect(try await base.photos(in: "folder-travel").count == 4)
    }

    @Test("시트를 본 뒤 폴더 안이 바뀌었을 때, 지우지 않고 다시 보기로 지금 수의 시트를 띄워야 한다", .timeLimit(.minutes(1)))
    func changedCountsAskAgain() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        await deleter.choose(try await Self.folder("folder-keep", in: repository))
        let stale = try #require(deleter.choosing)
        // 다른 기기가 받은 편지함의 사진 하나를 간직으로 옮겼다.
        let moved = try #require(try await repository.photos(in: "folder-inbox").first)
        _ = try await repository.editPhotos([moved.id: PhotoEdits(folderId: "folder-keep")], confirmedCount: nil)

        deleter.send(stale, mode: .remove)
        await deleter.untilIdle()
        let failure = try #require(deleter.failures.first)
        #expect(failure.reason == .countsChanged)
        #expect(failure.message == "그사이 간직 폴더 안이 바뀌어 지우지 않았어요")
        #expect(try await repository.photos(in: "folder-keep").count == 7)

        await deleter.reopen(failure)
        #expect(deleter.failures.isEmpty)
        #expect(deleter.choosing?.removing == FolderCounts(photoCount: 7, folderCount: 0))
    }

    @Test("지우는 동안 화면을 떠나도 끝까지 지우고, 이미 나온 화면은 더 닫지 않아야 한다", .timeLimit(.minutes(1)))
    func leavingWhileDeletingStillFinishes() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let travel = try await Self.folder("folder-travel", in: base)
        let jeju = try await Self.folder("folder-jeju", in: base)

        editor.folderDeleter.send(try await Self.plan("folder-jeju", in: base), mode: .remove)
        await repository.editGate.waitForCalls(1)
        // 기다리는 동안 뒤로 갔다. 길에는 여행만 남았다.
        let path: [FolderRoute] = [.folder(travel)]
        #expect(editor.folderDeleter.isSending("folder-jeju"))
        await repository.editGate.open(1)
        await editor.folderDeleter.untilIdle()

        #expect(editor.folderDeleter.justGone.folderIds == ["folder-jeju"])
        #expect(FolderRoute.closing(editor.folderDeleter.justGone.folderIds, in: path) == path)
        // 그대로 안에 있었다면 제주와 그 안의 화면이 닫힌다.
        let inside: [FolderRoute] = [
            .folder(travel), .folder(jeju, parents: [travel]), .folder(try await Self.folder("folder-jeju-day1", in: base), parents: [travel, jeju]),
            .photo("p", in: ["p"], from: "1일차"), .search(in: jeju),
        ]
        #expect(FolderRoute.closing(["folder-jeju"], in: inside) == [.folder(travel)])
        #expect(FolderRoute.closing(["folder-jeju-day2"], in: inside) == inside)
    }

    // MARK: 되돌리기

    @Test("폴더만 지운 것을 되돌리면 폴더와 사진이 원래 자리로 돌아오고 닫을 폴더에서 빠져야 한다", .timeLimit(.minutes(1)))
    func undoRemoveRestores() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .remove)
        await deleter.untilIdle()
        let done = try #require(deleter.deletions.last)
        let prompt = done.undoPrompt(in: deleter)
        #expect(prompt.detail == "2026.10 제주 폴더와 사진 4장을 원래대로 되돌려요")
        #expect(prompt.confirmTitle == "4장 모두 되돌리기")

        try await deleter.undo(done)

        let folders = try await repository.folders()
        #expect(folders.first { $0.id == "folder-jeju" }?.parentId == "folder-travel")
        #expect(folders.filter { $0.parentId == "folder-jeju" }.count == 2)
        #expect(try await repository.photos(in: "folder-jeju").count == 4)
        #expect(deleter.deletions.isEmpty)
    }

    @Test("휴지통으로 보낸 것을 되돌리면 사진이 휴지통에서 나와 하위 폴더까지 돌아와야 한다", .timeLimit(.minutes(1)))
    func undoTrashRestores() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .trash)
        await deleter.untilIdle()
        let done = try #require(deleter.deletions.last)
        #expect(done.undoPrompt(in: deleter).detail == "2026.10 제주 폴더와 사진 27장을 휴지통에서 꺼내요")

        try await deleter.undo(done)

        #expect(try await repository.trashedPhotos().isEmpty)
        #expect(try await repository.folders().filter { $0.parentId == "folder-jeju" }.count == 2)
        #expect(try await repository.photos(in: "folder-jeju-day1").count == 12)
    }

    @Test("올라간 하위 폴더 이름을 그 뒤에 바꿨을 때, 되돌리지 않고 사진 0장이 아니라 폴더가 바뀌었다고 알려야 한다", .timeLimit(.minutes(1)))
    func undoBlockedByLaterFolderChange() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let deleter = editor.folderDeleter
        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .remove)
        await deleter.untilIdle()
        _ = try await repository.renameFolder("folder-jeju-day1", to: "첫날")
        let done = try #require(deleter.deletions.last)

        let didUndo = await editor.runUndo(done.id, prompt: done.undoPrompt(in: deleter))

        #expect(!didUndo)
        let failure = try #require(editor.undoFailures.first)
        #expect(failure.message == "그 뒤에 폴더가 바뀌어 하나도 되돌리지 않았어요")
        #expect(try await repository.folders().contains { $0.id == "folder-jeju" } == false)
    }

    @Test("올라간 자리에 같은 이름이 있으면 묻지 않고 번호가 붙어야 한다", .timeLimit(.minutes(1)))
    func liftedNameGetsNumber() async throws {
        let repository = MockPhotoRepository(library: try .load())
        _ = try await repository.createFolder(name: "1일차", parentId: "folder-travel")
        let deleter = FolderDeleter(repository: repository)

        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .remove)
        await deleter.untilIdle()

        let names = try await repository.folders().filter { $0.parentId == "folder-travel" }.map(\.name).sorted()
        #expect(names == ["1일차", "1일차 (2)", "2일차"])
    }

    @Test("앞서 지운 폴더가 다른 곳에서 되살아났을 때, 다음 지우기는 이번에 지운 폴더의 화면만 닫아야 한다", .timeLimit(.minutes(1)))
    func closesOnlyJustDeleted() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-keep", in: repository), mode: .remove)
        await deleter.untilIdle()
        // 다른 기기가 되돌려 간직이 다시 있다. 이 앱의 되돌리기 알림은 그대로다.
        _ = try await repository.undoChange(id: try #require(deleter.deletions.last).id, confirmedCount: 6)

        deleter.send(try await Self.plan("folder-blog", in: repository), mode: .remove)
        await deleter.untilIdle()

        #expect(deleter.justGone == FolderDeleter.Gone(serial: 2, folderIds: ["folder-blog"]))
    }

    @Test("두 폴더 지우기가 한 줄에서 연달아 끝났을 때, 화면이 마지막 바뀜만 봐도 앞에 지운 폴더의 화면까지 닫아야 한다", .timeLimit(.minutes(1)))
    func backToBackClosesBoth() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        let keep = try await Self.plan("folder-keep", in: repository)
        let blog = try await Self.plan("folder-blog", in: repository)

        deleter.send(keep, mode: .remove)
        deleter.send(blog, mode: .remove)
        await deleter.untilIdle()

        #expect(deleter.justGone == FolderDeleter.Gone(serial: 2, folderIds: ["folder-keep", "folder-blog"]))
        // 간직을 열었다가 블로그 대기 안을 검색한 길이다. 둘 다 지웠으니 모두 닫는다.
        let path: [FolderRoute] = [.folder(keep.folder), .search(in: blog.folder)]
        #expect(FolderRoute.closing(deleter.justGone.folderIds, in: path).isEmpty)
    }

    @Test("앞 폴더를 지우고 줄이 끝나기 전에 되돌렸을 때, 뒤 폴더가 지워져도 되돌린 폴더의 화면은 닫지 않아야 한다", .timeLimit(.minutes(1)))
    func undoneBeforeLineEndsStaysOpen() async throws {
        let base = MockPhotoRepository(library: try .load())
        // 두 번째 지우기(블로그 대기)는 문이 열릴 때까지 기다린다.
        let repository = ScriptedRepository(base: base, editStep: { $0 == 2 ? .wait : .normal })
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-keep", in: base), mode: .remove)
        deleter.send(try await Self.plan("folder-blog", in: base), mode: .remove)
        await repository.editGate.waitForCalls(1)
        let keep = try #require(deleter.deletions.last)
        #expect(deleter.justGone.folderIds == ["folder-keep"])

        // 되돌린 간직을 다시 열어 본다. 블로그 대기가 끝날 때 이 화면이 닫히면 안 된다.
        try await deleter.undo(keep)
        await repository.editGate.open(1)
        await deleter.untilIdle()

        #expect(deleter.justGone.folderIds == ["folder-blog"])
        #expect(FolderRoute.closing(deleter.justGone.folderIds, in: [.folder(keep.plan.folder)]) == [.folder(keep.plan.folder)])
    }

    @Test("되돌린 뒤 답만 잃고 다시 눌렀을 때, 이미 되돌렸다는 답을 성공으로 받아 알림을 치우고 다시 읽어야 한다", .timeLimit(.minutes(1)))
    func undoAgainAfterLostAnswer() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-jeju", in: repository), mode: .remove)
        await deleter.untilIdle()
        let done = try #require(deleter.deletions.last)
        // 첫 되돌리기는 서버에 들어갔지만 답을 잃었다.
        _ = try await repository.undoChange(id: done.id, confirmedCount: 4)
        let before = deleter.changeCount

        try await deleter.undo(done)

        #expect(deleter.deletions.isEmpty)
        #expect(deleter.changeCount == before + 1)
        #expect(try await repository.folders().contains { $0.id == "folder-jeju" })
    }

    @Test("되돌리려는 사이 장 수가 달라졌을 때, 새 수를 알리고 다시 시도는 그 수로 되돌려야 한다", .timeLimit(.minutes(1)))
    func undoAsksAgainWithNewCount() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let deleter = editor.folderDeleter
        let plan = try await Self.plan("folder-keep", in: repository)
        deleter.send(plan, mode: .remove)
        await deleter.untilIdle()
        let real = try #require(deleter.deletions.last)
        // 화면이 아는 수가 서버와 다르다(5장).
        let stale = FolderDeleter.Done(
            deletion: FolderDeletion(id: real.id, folderId: "folder-keep", mode: .remove, photoCount: 5), plan: plan
        )

        let didUndo = await editor.runUndo(stale.id, prompt: stale.undoPrompt(in: deleter))
        #expect(!didUndo)
        let failure = try #require(editor.undoFailures.first)
        #expect(failure.message == "그사이 되돌릴 사진이 6장이 되었어요. 다시 시도하면 6장을 되돌려요")
        // 되돌리기 알림의 설명과 버튼도 새 수를 쓴다.
        #expect(stale.undoPrompt(in: deleter).detail == "간직 폴더와 사진 6장을 원래대로 되돌려요")
        #expect(stale.undoPrompt(in: deleter).confirmTitle == "6장 모두 되돌리기")
        #expect(failure.form.canUndo)
        #expect(!(try await repository.folders().contains { $0.id == "folder-keep" }))

        #expect(await editor.runUndo(failure.id, prompt: failure.prompt))
        #expect(try await repository.photos(in: "folder-keep").count == 6)
    }

    /// 첫 지우기는 저장됐는데 답을 잃고, 사용자가 그 알림을 닫았다. 서버 스위치로 인터넷이 없는 때를 만든다.
    private static func closedAfterLostAnswer(
        editStep: @escaping @Sendable (Int) -> ScriptedRepository.Step = { $0 == 1 ? .succeedThenFail : .normal }
    ) async throws -> (ScriptedRepository, PhotoEditor, FolderDeleter.Failure) {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base, editStep: editStep)
        let editor = PhotoEditor(repository: repository)
        editor.folderDeleter.send(try await Self.plan("folder-keep", in: base), mode: .remove)
        await editor.folderDeleter.untilIdle()
        let failure = try #require(editor.folderDeleter.failures.first)
        #expect(failure.reason == .unknown)
        #expect(failure.message == "간직 폴더를 지웠는지 확인하지 못했어요")
        editor.folderDeleter.close(failure)
        #expect(editor.folderDeleter.unsettled.map(\.id) == [failure.id])
        return (repository, editor, failure)
    }

    @Test("인터넷이 없을 때 폴더 홈을 여러 번 읽어도, 닫은 알림을 다시 보내지 않고 요청을 버리지 않아야 한다", .timeLimit(.minutes(1)))
    func offlineReadsDoNotResend() async throws {
        let (repository, editor, failure) = try await Self.closedAfterLostAnswer()
        await repository.server.set(false)
        let home = FolderHomeModel(repository: repository, editor: editor)
        let sent = await repository.editCalls.count
        let changes = editor.folderDeleter.changeCount

        for _ in 0..<5 {
            await home.loader.load()
            await editor.folderDeleter.untilIdle()
        }

        #expect(await repository.editCalls.count == sent)
        #expect(editor.folderDeleter.changeCount == changes)
        // 받아 둔 목록에는 간직이 아직 있지만 그것으로 "안 지워졌다"고 정하지 않는다.
        #expect(try await repository.base.folders().contains { $0.id == "folder-keep" } == false)
        #expect(editor.folderDeleter.unsettled.map(\.id) == [failure.id])
        #expect(editor.folderDeleter.failures.isEmpty)
    }

    @Test("서버에서 새 목록을 받으면 닫은 알림을 한 번만 다시 보내 되돌리기를 띄워야 한다", .timeLimit(.minutes(1)))
    func freshListResendsOnce() async throws {
        let (repository, editor, failure) = try await Self.closedAfterLostAnswer()
        await repository.server.set(false)
        let home = FolderHomeModel(repository: repository, editor: editor)
        await home.loader.load()
        let sent = await repository.editCalls.count

        await repository.server.set(true)
        await home.loader.load()
        await editor.folderDeleter.untilIdle()
        await home.loader.load()
        await editor.folderDeleter.untilIdle()

        #expect(await repository.editCalls.count == sent + 1)
        #expect(editor.folderDeleter.unsettled.isEmpty)
        #expect(editor.folderDeleter.failures.isEmpty)
        #expect(editor.folderDeleter.deletions.map(\.id) == [failure.id])
        #expect(editor.folderDeleter.justGone.folderIds == ["folder-keep"])
    }

    @Test("다시 보낸 것도 닿지 못했을 때, 다시 읽기와 지우는 중을 띄우지 않고 다음 새 목록을 기다려야 한다", .timeLimit(.minutes(1)))
    func quietResendFailureStaysQuiet() async throws {
        let (repository, editor, failure) = try await Self.closedAfterLostAnswer(editStep: { $0 == 1 ? .succeedThenFail : .fail })
        let deleter = editor.folderDeleter
        let changes = deleter.changeCount

        await deleter.settle()
        await deleter.untilIdle()

        #expect(await repository.editCalls.count == 2)
        #expect(deleter.changeCount == changes)
        #expect(!deleter.isSlow)
        #expect(deleter.failures.isEmpty)
        #expect(deleter.unsettled.map(\.id) == [failure.id])
    }

    @Test("지워지지 않은 채 닫은 알림은 새 목록에 폴더가 그대로라 보내지 않고 잊어야 한다", .timeLimit(.minutes(1)))
    func notDeletedIsForgotten() async throws {
        var trouble = MockPhotoRepository.Trouble()
        trouble.failedEditCount = 1
        let offline = MockPhotoRepository(library: try .load(), trouble: trouble)
        let deleter = FolderDeleter(repository: offline)
        deleter.send(try await Self.plan("folder-blog", in: offline), mode: .remove)
        await deleter.untilIdle()
        deleter.close(try #require(deleter.failures.first))

        await deleter.settle()
        await deleter.untilIdle()

        #expect(deleter.unsettled.isEmpty && deleter.deletions.isEmpty && deleter.failures.isEmpty)
        #expect(try await offline.folders().contains { $0.id == "folder-blog" })
    }

    @Test("옮길 폴더를 그사이 지웠을 때, 그 폴더는 이미 없다고 알리고 다시 시도 없이 화면이 다시 읽어야 한다", .timeLimit(.minutes(1)))
    func moveToDeletedFolder() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let keep = try #require(library.folders.first { $0.id == "folder-keep" })
        let photo = try #require(library.photos.first { $0.folderId == "folder-inbox" })
        let deleter = FolderDeleter(repository: repository)
        deleter.send(try await Self.plan("folder-keep", in: repository), mode: .remove)
        await deleter.untilIdle()
        let before = editor.folderDeleter.changeCount

        let form = BatchForm(target: BatchTarget(action: .move(to: keep), photos: [photo]), editor: editor)
        editor.batchSender.send(form)
        await editor.batchSender.untilIdle()

        let failure = try #require(editor.batchSender.failures.first)
        #expect(failure.failureMessage == "그 폴더는 이미 없어요")
        #expect(!editor.batchSender.canRetry(failure))
        #expect(editor.folderDeleter.changeCount == before + 1)
        #expect(try await repository.photo(id: photo.id).folderId == "folder-inbox")
    }

    // MARK: 서버 오류

    @Test("서버가 폴더 수로 거절하거나 폴더만 막힌 되돌리기를 주면, 화면이 아는 오류로 옮겨야 한다")
    func serverErrorsForFolders() {
        func decode(_ body: String) -> (any Error)? { ServerError.decode(status: 409, data: Data(body.utf8)) }
        #expect(decode(#"{"error":"confirmation_required","photo_count":7,"folder_count":0}"#) as? PhotoRepositoryError
            == .folderCountsChanged(FolderCounts(photoCount: 7, folderCount: 0)))
        #expect(decode(#"{"error":"changed_later","photo_ids":[],"folder_ids":["folder-jeju-day1"]}"#) as? PhotoRepositoryError
            == .folderChangedLater(["folder-jeju-day1"]))
        // 사진도 막혔으면 지금처럼 사진으로 알린다. 하루 메모(사진 없이 `day`)도 그대로다.
        #expect(decode(#"{"error":"changed_later","photo_ids":["p1"],"folder_ids":["f"]}"#) as? PhotoRepositoryError == .changedLater(["p1"]))
        #expect(decode(#"{"error":"changed_later","photo_ids":[],"day":"2026-10-02"}"#) as? PhotoRepositoryError == .changedLater([]))
        #expect(decode(#"{"error":"confirmation_required","target_count":3}"#) as? PhotoRepositoryError == .confirmationRequired(targetCount: 3))
        #expect(ServerError.decode(status: 400, data: Data(#"{"error":"folder_not_removable"}"#.utf8)) as? PhotoRepositoryError
            == .folderNotRemovable)
    }
}
