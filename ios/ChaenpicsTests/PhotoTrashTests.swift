import Foundation
import SwiftUI
import UIKit
import Testing
@testable import Chaenpics

/// 사진 화면에서 지울 대상, 지운 뒤에 볼 사진, 정보를 여닫는 스프링.
struct PhotoTrashTests {
    private let pages = ["a", "b", "c", "d"]

    @Test("보던 장이 빠졌을 때, 들어온 순서에서 뒤 장, 마지막이었으면 앞 장, 남은 장이 없으면 없음이어야 한다", arguments: [
        (current: "b", after: ["a", "c", "d"], next: "c" as String?),
        (current: "d", after: ["a", "b", "c"], next: "c"),
        (current: "a", after: ["b", "c", "d"], next: "b"),
        // 연달아 지워 뒤 장도 이미 없다.
        (current: "b", after: ["a", "d"], next: "d"),
        (current: "c", after: ["a"], next: "a"),
        (current: "a", after: [], next: nil),
        // 빠지지 않았으면 그대로다.
        (current: "b", after: ["a", "b"], next: "b"),
    ])
    func nextPage(current: String, after: [String], next: String?) {
        #expect(PageAfterRemoval.next(from: current, before: pages, after: after) == next)
    }

    @Test("앞의 삭제가 실패해 장이 돌아오고 보던 장은 사라졌을 때, 돌아온 장이어야 한다")
    func returnedPageAfterLastVanished() {
        #expect(PageAfterRemoval.next(from: "b", before: ["b"], after: ["a"]) == "a")
    }

    @Test("되돌려 앞 장이 돌아와도, 보던 장이 남아 있으면 그대로여야 한다")
    func undoKeepsCurrent() {
        #expect(PageAfterRemoval.next(from: "c", before: ["a", "c", "d"], after: pages) == "c")
    }

    @Test("한 장의 확인 창은 장 수와 30일을 말하고, 그 한 장만 대상이어야 한다")
    func singleRequest() throws {
        let photo = try #require(try MockLibrary.load().photos.first { $0.id == "photo-03" })
        let request = PhotoTrashRequest(pageId: photo.id, members: [photo], shown: photo)

        #expect(request.options == [.all])
        #expect(request.message == "사진 1장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
        #expect(request.title(.all) == "사진 1장 삭제")
        #expect(request.target(.all) == BatchTarget(action: .trash, photos: [photo]))
    }

    @Test("묶음의 확인 창은 고르는 것과 장 수 확인을 한 번에 해, 전체는 묶음의 사진 전부, 이것만은 보고 있는 한 장이어야 한다")
    @MainActor
    func bundleRequest() throws {
        let library = try PhotoBundleTests.bundledLibrary()
        let members = library.photos.filter { $0.bundleId == PhotoBundleTests.bundleId }
        #expect(members.map(\.id) == ["photo-06", "photo-06-raw"])
        let raw = try #require(members.last)
        let request = PhotoTrashRequest(pageId: "photo-06", members: members, shown: raw)

        #expect(request.options == [.all, .shownOnly])
        #expect(request.message.contains("2장"))
        #expect(request.title(.all) == "사진 2장 삭제")
        #expect(request.title(.shownOnly) == "RAW 1장만 삭제")
        #expect(request.target(.all) == BatchTarget(action: .trash, photos: members))
        #expect(request.target(.shownOnly) == BatchTarget(action: .trash, photos: [raw]))
    }

    // MARK: 정보 여닫기

    @Test("스프링은 시작 자리와 놓은 빠르기에서 시작해, 끝 자리에 멈춰야 한다")
    func springStartsWithVelocity() {
        let spring = InfoSpring(from: 0.4, to: 1, velocity: 2)
        let start = spring.state(at: 0)
        #expect(abs(start.value - 0.4) < 0.000_1)
        #expect(abs(start.velocity - 2) < 0.000_1)
        #expect(!spring.isSettled(at: 0.05))
        #expect(spring.isSettled(at: 1))
        #expect(abs(spring.state(at: 1).value - 1) < 0.001)
    }

    @Test("목표 쪽으로 아무리 빠르게 튕겨도, 목표를 지나쳤다 돌아오지 않아야 한다")
    func springDoesNotOvershoot() {
        let spring = InfoSpring(from: 1, to: 0, velocity: -1_000)
        for step in 0...100 {
            #expect(spring.state(at: Double(step) / 100).value >= -0.000_1)
        }
    }

    @Test("손을 떼면 그 빠르기를 이어받아, 같은 자리에서 놓아도 빠르게 놓은 쪽이 먼저 닿아야 한다")
    func releaseKeepsVelocity() {
        func progress(afterReleasing velocity: CGFloat) -> CGFloat {
            var panel = InfoPanel()
            panel.drag(lift: 240, over: 400)
            panel.release(velocity: velocity, over: 400, at: 10)
            #expect(panel.isOpen)
            panel.tick(at: 10.05)
            return panel.progress
        }
        #expect(progress(afterReleasing: 1_200) > progress(afterReleasing: 0))
    }

    @Test("움직이는 중에 다시 잡으면, 그 순간의 자리에서 손가락을 따라야 한다")
    func grabsMidMotion() {
        var panel = InfoPanel()
        panel.move(open: true, at: 0)
        #expect(panel.isMoving)
        panel.tick(at: 0.08)
        let caught = panel.progress
        #expect(caught > 0 && caught < 1)

        panel.drag(lift: 0, over: 400)
        #expect(!panel.isMoving)
        #expect(panel.progress == caught)
        panel.drag(lift: -40, over: 400)
        #expect(abs(panel.progress - (caught - 0.1)) < 0.000_1)
    }

    @Test("움직이는 중에 i를 다시 누르면, 그 자리와 빠르기에서 반대로 돌아가야 한다")
    func retargetsMidMotion() {
        var panel = InfoPanel()
        panel.move(open: true, at: 0)
        panel.tick(at: 0.08)
        let caught = panel.progress
        panel.move(open: false, at: 0.08)
        #expect(!panel.isOpen)
        panel.tick(at: 0.08)
        #expect(abs(panel.progress - caught) < 0.000_1)
        // 올라가던 빠르기가 남아 잠깐 더 올라갔다가 내려온다.
        panel.tick(at: 0.09)
        #expect(panel.progress > caught)
        panel.tick(at: 2)
        #expect(!panel.isMoving)
        #expect(panel.progress == 0)
    }

    @Test("스크롤한 채 닫을 때, 옮겨 그린 거리가 닫히는 만큼 줄어 다 닫히면 0이어야 한다")
    func shiftShrinksWhileClosing() {
        var panel = InfoPanel(isOpen: true)
        panel.keepPlace(scrolledBack: 300)
        #expect(panel.shift == 300)
        panel.move(open: false, at: 0)
        panel.tick(at: 0.1)
        #expect(panel.shift > 0 && panel.shift < 300)
        #expect(abs(panel.shift - 300 * panel.progress) < 0.000_1)
        panel.tick(at: 2)
        #expect(panel.shift == 0)
    }
}

/// 사진 화면에서 지운 뒤 어느 사진이 보이는지. 장의 자리는 VoiceOver가 읽는 "10장 중 3번째"로 본다.
@MainActor
struct PhotoTrashScreenTests {
    private let library: MockLibrary
    private let inbox = (1...10).map { String(format: "photo-%02d", $0) }

    init() throws {
        library = try .load()
    }

    private func screen(_ photoId: Photo.ID, repository: any PhotoRepository, editor: PhotoEditor) throws -> HostedScreen {
        try HostedScreen(PhotoScreen(
            photoId: photoId, photoIds: inbox, origin: "받은 편지함", repository: repository, editor: editor, showsInfo: false
        ), pushed: true)
    }

    private func waitForPosition(_ position: String, on screen: HostedScreen) async throws {
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == position } }
    }

    private func trashedIds(_ repository: any PhotoRepository) async -> Set<Photo.ID> {
        Set((try? await repository.trashedPhotos().map(\.photo.id)) ?? [])
    }

    @Test("지우면 다음 사진으로 넘어가고, 사라지는 중에 다시 눌러도 열리지 않으며, 저장 중에 다음 사진을 지워도 각자 연 순간의 사진만 지워야 한다", .timeLimit(.minutes(1)))
    func trashesShownPhotoAndMovesOn() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let screen = try screen("photo-03", repository: repository, editor: PhotoEditor(repository: repository))
        try await waitForPosition("10장 중 3번째", on: screen)

        try await screen.tap("이 사진 삭제")
        try await screen.find("사진 1장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
        try await screen.tap("사진 1장 삭제")
        // 사라지는 중에 누른 삭제는 듣지 않는다.
        try await screen.tap("이 사진 삭제")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!screen.exists("사진 1장 삭제"))

        // 첫 저장이 끝나기 전에 다음 사진이 들어온다.
        try await waitForPosition("9장 중 3번째", on: screen)
        #expect(await trashedIds(repository).isEmpty)
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("8장 중 3번째", on: screen)
        // 둘째는 줄에서 첫째가 끝나기를 기다린다.
        try await Task.sleep(for: .milliseconds(200))
        #expect(await repository.editCalls.count == 1)

        await repository.editGate.open(1)
        try await waitUntil { await trashedIds(repository) == ["photo-03", "photo-04"] }
        try await waitForPosition("8장 중 3번째", on: screen)
        // 보이던 사진(photo-05)은 그대로다. 끝난 뒤 다시 읽거나 장이 튀지 않는다.
        try await Task.sleep(for: .milliseconds(300))
        try await waitForPosition("8장 중 3번째", on: screen)
    }

    @Test("빠르게 이어 지워도, 각자 누를 때 보이던 사진만 휴지통에 가고 다른 사진은 남아야 한다", .timeLimit(.minutes(1)))
    func rapidTrashesOnlyShownPhotos() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-05", repository: repository, editor: editor)
        try await waitForPosition("10장 중 5번째", on: screen)
        for count in [9, 8, 7] {
            try await screen.tap("이 사진 삭제")
            try await screen.tap("사진 1장 삭제")
            // 다음 사진이 다 들어오자마자 누른다.
            try await waitForPosition("\(count)장 중 5번째", on: screen)
            try await Task.sleep(for: .milliseconds(450))
        }
        await editor.batchSender.untilIdle()
        #expect(await trashedIds(repository) == ["photo-05", "photo-06", "photo-07"])
        #expect(editor.batchChanges.map(\.count) == [1, 1, 1])
    }

    @Test("마지막 사진을 지우면 앞 사진으로 가야 한다", .timeLimit(.minutes(1)))
    func lastMovesBack() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = try screen("photo-10", repository: repository, editor: PhotoEditor(repository: repository))
        try await waitForPosition("10장 중 10번째", on: screen)
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("9장 중 9번째", on: screen)
        #expect(await trashedIds(repository) == ["photo-10"])
    }

    @Test("저장에 실패하면 지운 사진이 제자리로 돌아와 보이고, 아래 알림에 다시 시도가 떠야 한다", .timeLimit(.minutes(1)))
    func failureBringsPhotoBack() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PushedPhotoScreen(screen: PhotoScreen(
            photoId: "photo-03", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: editor
        ), editor: editor))
        try await waitForPosition("10장 중 3번째", on: screen)

        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("9장 중 3번째", on: screen)
        await repository.editGate.open(1)

        // 응답을 받지 못해 다시 물었더니 그대로 있다. 보내지 못한 것이다.
        try await screen.find("사진 1장을 삭제하지 못했어요")
        try await waitForPosition("10장 중 3번째", on: screen)
        #expect(await trashedIds(repository).isEmpty)
        try await screen.tap("다시 시도")
        try await waitForPosition("9장 중 3번째", on: screen)
        try await waitUntil { await trashedIds(repository) == ["photo-03"] }
        #expect(editor.batchSender.failures.isEmpty)
    }

    @Test("답을 잃은 삭제가 돌아온 뒤 그 사진을 다른 폴더로 옮겼으면, 다시 시도해도 지우지 않아야 한다", .timeLimit(.minutes(1)))
    func staleRetryAfterMoveKeepsPhoto() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-03", repository: repository, editor: editor)
        try await waitForPosition("10장 중 3번째", on: screen)
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("9장 중 3번째", on: screen)
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        try await waitForPosition("10장 중 3번째", on: screen)
        let failure = try #require(editor.batchSender.failures.first)

        _ = try await base.editPhotos(["photo-03": PhotoEdits(folderId: "folder-blog")], confirmedCount: nil)
        editor.batchSender.retry(failure)
        await editor.batchSender.untilIdle()
        #expect(await trashedIds(repository).isEmpty, "다른 폴더로 옮긴 사진을 옛 다시 시도로 지우지 않는다")
        #expect(editor.batchSender.failures.first?.failureMessage == "그사이 사진이 바뀌어 아무것도 삭제하지 않았어요")
        try await waitForPosition("10장 중 3번째", on: screen)
    }

    @Test("이어 지운 두 장 중 앞의 것을 되돌리면, 그 사진만 돌아오고 뒤의 것은 휴지통에 남아야 한다", .timeLimit(.minutes(1)))
    func undoRestoresOnlyItsBatch() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-03", repository: repository, editor: editor)
        try await waitForPosition("10장 중 3번째", on: screen)
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("9장 중 3번째", on: screen)
        try await Task.sleep(for: .milliseconds(450))
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("8장 중 3번째", on: screen)
        await editor.batchSender.untilIdle()

        try await editor.undo(try #require(editor.batchChanges.first))
        #expect(await trashedIds(repository) == ["photo-04"])
        try await waitForPosition("9장 중 4번째", on: screen)
    }

    @Test("사진 화면은 모르는 새 폴더로 옮긴 사진이 생겼을 때만 다시 읽고, 그 사진이 보던 장이 아니어도 읽어야 한다", .timeLimit(.minutes(1)))
    func rereadsOnlyForShownPhoto() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-03", repository: repository, editor: editor)
        try await waitForPosition("10장 중 3번째", on: screen)
        try await Task.sleep(for: .milliseconds(300))
        let reads = await repository.photoReads.count
        let keep = try #require(library.folders.first { $0.id == "folder-keep" })
        func move(_ id: Photo.ID, to folder: Folder) -> BatchForm {
            BatchForm(target: BatchTarget(action: .move(to: folder), photos: library.photos.filter { $0.id == id }), editor: editor)
        }

        // 목 저장소는 보내기 전 확인(`currentPhotos`)도 전체 읽기로 센다. 옮기기 하나에 한 번이다.
        // 이미 아는 폴더로 옮기면 저장된 수정만으로 폴더 줄이 바뀌어 다시 읽지 않는다. 보던 장이어도 같다.
        editor.batchSender.send(move("photo-03", to: keep))
        await editor.batchSender.untilIdle()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await repository.photoReads.count == reads + 1)

        // 사진 정보의 옮기기 시트에서 새 폴더를 만들고, 답이 오기 전에 다른 장으로 넘긴 것과 같다.
        let created = try await repository.createFolder(name: "새 여행", parentId: nil)
        editor.batchSender.send(move("photo-07", to: created))
        await editor.batchSender.untilIdle()
        try await waitUntil { await repository.photoReads.count == reads + 3 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await repository.photoReads.count == reads + 3, "다시 읽은 뒤에는 폴더를 알아 또 읽지 않는다")
        // 옮겨도 보던 장은 그대로다.
        try await waitForPosition("10장 중 3번째", on: screen)
    }

    @Test("되돌리면 지운 사진이 원래 자리로 돌아오고, 보던 사진은 그대로여야 한다", .timeLimit(.minutes(1)))
    func undoKeepsShownPhoto() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-03", repository: repository, editor: editor)
        try await waitForPosition("10장 중 3번째", on: screen)

        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitForPosition("9장 중 3번째", on: screen)
        try await waitUntil { await trashedIds(repository) == ["photo-03"] }
        // 한 장 더 넘겨 photo-05를 본다.
        try #require(screen.elements.first { $0.accessibilityValue == "9장 중 3번째" }).accessibilityIncrement()
        try await waitForPosition("9장 중 4번째", on: screen)

        let change = try #require(editor.batchChanges.last)
        try await editor.undo(change)
        // photo-03이 앞에 돌아와 photo-05는 다섯 번째다.
        try await waitForPosition("10장 중 5번째", on: screen)
    }

    @Test("지운 사진이 사라지고 다음 사진이 들어오는 동안 편집을 눌러도 지운 사진의 편집 화면이 열리지 않고, 들어온 뒤에는 그 사진의 편집 화면이 열려야 한다",
          .timeLimit(.minutes(1)))
    func editWaitsForNextPhoto() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base)
        let screen = try screen("photo-02", repository: repository, editor: PhotoEditor(repository: repository))
        try await waitForPosition("10장 중 2번째", on: screen)

        try await screen.tap("이 사진 삭제")
        // 지우기를 확인한 바로 뒤, 장이 사라지기 시작한 순간에 편집을 누른다. 지운 photo-02의 편집 화면이 열리면 안 된다.
        // 막대가 꺼진 모양으로 바뀌기 전이라 버튼은 아직 눌린다.
        var pressedWhileVanishing: Bool?
        try await screen.tap("사진 1장 삭제") {
            pressedWhileVanishing = screen.element("편집")?.activate()
        }
        try await waitUntil { pressedWhileVanishing != nil }
        #expect(pressedWhileVanishing == true)
        // 다음 사진이 밀려 들어오는 동안에도 누른다. 다 들어온 뒤에 눌린 것은 보이는 photo-03의 편집 화면을 연다.
        let until = ContinuousClock.now + .milliseconds(700)
        while ContinuousClock.now < until, await repository.largeThumbnailIds.ids.isEmpty {
            if let edit = screen.element("편집"), edit.isEnabled { _ = edit.activate() }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await !repository.largeThumbnailIds.ids.contains("photo-02"))

        try await waitForPosition("9장 중 2번째", on: screen)
        if await repository.largeThumbnailIds.ids.isEmpty { try await screen.tap("편집") }
        for _ in 0..<300 where await repository.largeThumbnailIds.ids.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await repository.largeThumbnailIds.ids == ["photo-03"])
        // 띄운 편집 화면을 닫아 다른 테스트에 남기지 않는다.
        try await screen.tap("취소")
        try await waitUntil { !screen.exists("취소") }
    }
}

/// 두 장을 이어 지워 저장이 겹칠 때. 뒤에 지운 장이 마지막이라 사라진 채 기다리는 동안, 두 저장이 어떤 순서와 결과로 끝나든
/// 모두 끝나고 정말 남은 장이 없을 때만 목록으로 돌아가고, 하나라도 돌아오면 그 장이 보이고 버튼이 들어야 한다.
@MainActor
struct OverlappingTrashTests {
    nonisolated enum Outcome: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case sent, refused, unknownButSent, unknownAndKept
        var testDescription: String { rawValue }

        var step: ScriptedRepository.Step {
            switch self {
            case .sent: .wait
            case .refused: .waitThenRefuse
            case .unknownButSent: .waitThenSucceedThenFail
            case .unknownAndKept: .waitThenFail
            }
        }

        /// 다시 읽어 보니 휴지통에 있으면 보낸 것과 같다.
        var isSent: Bool { self == .sent || self == .unknownButSent }
    }

    nonisolated private static let cases: [(Bool, Outcome, Outcome)] = [true, false].flatMap { firstFinishesFirst in
        Outcome.allCases.flatMap { first in
            [Outcome.sent, .refused, .unknownAndKept].map { (firstFinishesFirst, first, $0) }
        }
    }

    @Test("두 장을 이어 지워 저장이 겹칠 때, 모두 끝나고 남은 장이 없을 때만 나가고 돌아온 장은 보이며 알려야 한다",
          .timeLimit(.minutes(1)), arguments: cases)
    func overlapping(firstFinishesFirst: Bool, first: Outcome, second: Outcome) async throws {
        let base = MockPhotoRepository(library: try MockLibrary.load())
        // 답을 잃었지만 들어간 첫째는 같은 변경으로 한 번 더 보내 기록을 받는다. 그 뒤가 둘째다.
        let secondCall = first == .unknownButSent ? 3 : 2
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? first.step : $0 == secondCall ? second.step : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PushedPhotoScreen(screen: PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01", "photo-02"], origin: "받은 편지함",
            repository: repository, editor: editor, showsInfo: false
        ), editor: editor))
        func positions() -> [String] { screen.elements.compactMap(\.accessibilityValue).filter { $0.contains("장 중") } }
        try await waitUntil { positions() == ["2장 중 1번째"] }

        // photo-01을 지우면 photo-02가 들어온다. 저장은 문이 열릴 때까지 걸려 있다.
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitUntil { positions() == ["1장 중 1번째"] }
        try await Task.sleep(for: .milliseconds(600))
        // photo-02가 마지막 장이라 사라진 채 두 저장을 기다린다.
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await Task.sleep(for: .milliseconds(500))
        #expect(!screen.exists("목록"))

        // 줄에서 차례로 보내 둘째는 첫째가 끝난 뒤에 간다. 문을 먼저 열어 두어도 같다.
        let order = firstFinishesFirst ? [1, 2] : [2, 1]
        await repository.editGate.open(order[0])
        try await Task.sleep(for: .milliseconds(300))
        // 하나만 끝났을 때는 다른 하나를 기다려야 해서 나가지 않는다.
        #expect(!screen.exists("목록"))
        await repository.editGate.open(order[1])

        let kept = [("photo-01", first), ("photo-02", second)].filter { !$0.1.isSent }.map(\.0)
        await editor.batchSender.untilIdle()
        if kept.isEmpty {
            try await screen.find("목록")
            #expect(editor.batchSender.failures.isEmpty)
        } else {
            // 돌아온 장이 보이고, 실패는 아래 알림으로 남는다.
            try await waitUntil { positions().contains { $0.hasPrefix("\(kept.count)장 중 ") } }
            #expect(editor.batchSender.failures.count == kept.count)
            try await Task.sleep(for: .milliseconds(300))
            #expect(!screen.exists("목록"))
            #expect(positions().allSatisfy { $0.hasPrefix("\(kept.count)장 중 ") }, "\(positions())")
            // 화면이 멈추지 않아 다시 지울 수 있다.
            try await screen.tap("이 사진 삭제")
            try await screen.find("사진 1장 삭제")
            try await screen.cancelDialog()
        }
        let trashed = Set((try? await repository.trashedPhotos().map(\.photo.id)) ?? [])
        #expect(trashed == Set(["photo-01", "photo-02"]).subtracting(kept))
    }

    @Test("다음 장의 삭제 확인 창을 연 채 앞 장의 삭제가 실패해 화면이 앞 장으로 돌아가면, 창이 닫히고 아무것도 더 지우지 않아야 한다",
          .timeLimit(.minutes(1)))
    func dialogClosesWhenPageReturns() async throws {
        let base = MockPhotoRepository(library: try MockLibrary.load())
        let repository = ScriptedRepository(base: base, editStep: { _ in .waitThenRefuse })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PushedPhotoScreen(screen: PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01", "photo-02", "photo-03"], origin: "받은 편지함",
            repository: repository, editor: editor, showsInfo: false
        ), editor: editor))
        func positions() -> [String] { screen.elements.compactMap(\.accessibilityValue).filter { $0.contains("장 중") } }
        try await waitUntil { positions() == ["3장 중 1번째"] }
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitUntil { positions() == ["2장 중 1번째"] }
        try await Task.sleep(for: .milliseconds(600))

        // photo-02의 확인 창을 연 채 photo-01의 삭제가 실패한다.
        try await screen.tap("이 사진 삭제")
        try await screen.find("사진 1장 삭제")
        await repository.editGate.open(1)
        await editor.batchSender.untilIdle()
        try await waitUntil { positions() == ["3장 중 1번째"] }
        try await waitUntil { !(HostedScreen.presented(from: screen.window.rootViewController) is UIAlertController) }
        #expect(!screen.exists("사진 1장 삭제"))
        #expect(await repository.editCalls.count == 1)
        #expect(await (try? repository.trashedPhotos())?.isEmpty == true)
    }

    @Test("두 장을 이어 지워 둘 다 거절되면, 두 장이 모두 돌아오고 아래 알림에 각각 다시 시도가 남아야 한다", .timeLimit(.minutes(1)))
    func bothRefusedStayAsNotices() async throws {
        let base = MockPhotoRepository(library: try MockLibrary.load())
        let repository = ScriptedRepository(base: base, editStep: { _ in .waitThenRefuse })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PushedPhotoScreen(screen: PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01", "photo-02", "photo-03"], origin: "받은 편지함",
            repository: repository, editor: editor, showsInfo: false
        ), editor: editor))
        func positions() -> [String] { screen.elements.compactMap(\.accessibilityValue).filter { $0.contains("장 중") } }
        try await waitUntil { positions() == ["3장 중 1번째"] }
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitUntil { positions() == ["2장 중 1번째"] }
        try await Task.sleep(for: .milliseconds(600))
        try await screen.tap("이 사진 삭제")
        try await screen.tap("사진 1장 삭제")
        try await waitUntil { positions() == ["1장 중 1번째"] }

        await repository.editGate.open(1)
        await repository.editGate.open(2)
        await editor.batchSender.untilIdle()
        try await waitUntil { positions().contains { $0.hasPrefix("3장 중 ") } }
        #expect(editor.batchSender.failures.map(\.failureMessage) == ["사진 1장을 삭제하지 못했어요", "사진 1장을 삭제하지 못했어요"])
        #expect(screen.elements.filter { $0.accessibilityLabel == "다시 시도" }.count == 2)
        #expect(await (try? repository.trashedPhotos())?.isEmpty == true)
    }
}

/// 목록에서 사진을 연 것처럼 내비게이션 스택에 밀어 넣고, 앱처럼 그 위에 아래 알림(`BatchUndoNotice`)을 띄운다.
/// 사진 화면이 닫히면 "목록"이 보인다.
struct PushedPhotoScreen: View {
    let screen: PhotoScreen
    let editor: PhotoEditor
    @State private var path = ["photo"]

    var body: some View {
        NavigationStack(path: $path) {
            Text("목록").navigationDestination(for: String.self) { _ in screen }
        }
        .floatingNotices { BatchUndoNotice(editor: editor) }
    }
}
