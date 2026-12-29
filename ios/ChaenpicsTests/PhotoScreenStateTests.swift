import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 사진 정보 화면이 상태에 따라 무엇을 보여주는지. 넘기는 손가락과 스크롤은 `PhotoScreenUITests`에서 본다.
@MainActor
struct PhotoScreenStateTests {
    private let library: MockLibrary
    private let inbox = (1...10).map { String(format: "photo-%02d", $0) }

    init() throws {
        library = try .load()
    }

    private func screen(
        _ photoId: Photo.ID, in photoIds: [Photo.ID]? = nil, repository: any PhotoRepository, editor: PhotoEditor? = nil,
        showsInfo: Bool = true
    ) throws -> HostedScreen {
        try HostedScreen(PhotoScreen(
            photoId: photoId, photoIds: photoIds ?? inbox, origin: "받은 편지함",
            repository: repository, editor: editor ?? PhotoEditor(repository: repository), showsInfo: showsInfo
        ), pushed: true)
    }

    @Test("사진을 열었을 때, 시안의 정보가 순서대로 보이고 누르는 요소는 44pt 이상이어야 한다", .timeLimit(.minutes(1)))
    func infoFollowsMockup() async throws {
        let screen = try screen("photo-40", in: ["photo-40"], repository: MockPhotoRepository(library: library))
        try await screen.find("정보")

        let order = [
            "정보", "찍은 날, 2026.10.02", "날짜 바꾸기", "엄마 얼굴", "메모", "링크", "링크 추가",
            "필름, Portra 400 · 롤 07", "폴더 여행, 2026.10 제주, 1일차", "출처, 필름 스캔", "크기, 3637 × 2433", "위치, 애월", "EXIF 원문, 없음",
        ]
        var previousY = -CGFloat.infinity
        for label in order {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.midY > previousY, "\(label)")
            previousY = frame.midY
        }
        for label in ["roll07_14.jpg · 4.8MB", "파일 날짜 2026.11.20"] {
            #expect(screen.exists(label), "\(label)")
        }
        // 막대의 버튼은 크기를 시스템이 정한다.
        try await waitUntil { screen.barElement("이 사진 내보내기") != nil }
        for label in [
            "날짜 바꾸기", "롤 7장 전부 바꾸기", "태그 추가", "링크 추가", "제주 글 2편 링크 고치기", "폴더 여행, 2026.10 제주, 1일차",
        ] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
        #expect(!screen.exists("롤 7장 되돌리기"))
        #expect(screen.element("링크 추가")?.isEnabled == true)
        // 시안처럼 메모가 있으면 추가 버튼이 없고, 메모를 눌러 고친다.
        #expect(!screen.exists("메모 추가"))
    }

    @Test("끝까지 넘겼을 때, 폴더 안의 순서대로 몇 번째인지 읽고 양 끝에서는 더 넘어가지 않아야 한다", .timeLimit(.minutes(1)))
    func pagesFollowGridOrder() async throws {
        let detail = try FolderDetail(
            folderId: "folder-jeju-day1", folders: library.folders, photos: library.photos, tags: library.tags,
            photoTags: library.photoTags, similarGroups: library.similarGroups, similarMembers: library.similarMembers,
            inboxId: "folder-inbox"
        )
        let photoIds = detail.grid(filter: .init(), expandedStackIds: []).photoIds
        let photosById = Dictionary(uniqueKeysWithValues: library.photos.map { ($0.id, $0) })
        let screen = try screen(photoIds[0], in: photoIds, repository: MockPhotoRepository(library: library))
        func page(_ number: Int) async throws -> NSObject {
            let photo = try #require(photosById[photoIds[number - 1]])
            let position = "12장 중 \(number)번째"
            try await waitUntil {
                screen.elements.contains {
                    $0.accessibilityValue == position && $0.accessibilityLabel?.hasPrefix(photo.spokenSummary) == true
                        && $0.accessibilityLabel?.hasSuffix("불러오는 중") == false
                }
            }
            try await screen.find("\(photo.fileName) · \(photo.bytes.byteText)")
            return try #require(screen.elements.first { $0.accessibilityValue == position })
        }

        #expect(photoIds.count == 12)
        try await page(1).accessibilityDecrement()
        for number in 1...12 { try await page(number).accessibilityIncrement() }
        try await page(12).accessibilityDecrement()
        _ = try await page(11)
    }

    @Test("사진만 보는 채로 별을 켜고 껐을 때, 저장된 뒤에도 고른 대로 보이고 옆 사진의 별은 그대로여야 한다", .timeLimit(.minutes(1)))
    func favoriteWithoutInfo() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-01", repository: repository, editor: editor, showsInfo: false)
        try await screen.find("사진, 2026.12.18 · 서울")
        #expect(!screen.exists("정보"))

        for (index, isOn) in [true, false, true].enumerated() {
            try await screen.tap(isOn ? "즐겨찾기" : "즐겨찾기 해제")
            try await waitUntil { editor.savedEdits.count == index + 1 && editor.unsavedFavorites.isEmpty }
            try await waitUntil { screen.exists(isOn ? "즐겨찾기 해제" : "즐겨찾기") }
            #expect(try await repository.photo(id: "photo-01").favorite == isOn)
        }
        try #require(screen.elements.first { $0.accessibilityValue == "10장 중 1번째" }).accessibilityIncrement()
        try await waitUntil { screen.exists("즐겨찾기") }
        #expect(!screen.exists("정보"))
    }

    @Test("저장하는 동안 별을 잇달아 눌렀을 때, 누를 때마다 바뀌어 보이고 마지막에 고른 상태로 저장되어야 한다", .timeLimit(.minutes(1)))
    func rapidFavoriteTaps() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-01", repository: repository, editor: editor)

        for isOn in [true, false, true, false, true] {
            try await screen.tap(isOn ? "즐겨찾기" : "즐겨찾기 해제")
            try await waitUntil { screen.exists(isOn ? "즐겨찾기 해제" : "즐겨찾기") }
        }
        await repository.editGate.waitForCalls(1)
        await repository.editGate.open(1)
        try await waitUntil { editor.unsavedFavorites.isEmpty }
        try await waitUntil { screen.exists("즐겨찾기 해제") }
        #expect(try await base.photo(id: "photo-01").favorite)
    }

    @Test("들어왔을 때, 사진만 보이고 i를 누르면 정보가 열리며 다시 누르거나 사진을 누르면 닫혀야 한다", .timeLimit(.minutes(1)))
    func infoOpensAndCloses() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library)) { _ in .wait }
        let screen = try screen("photo-01", repository: repository, showsInfo: false)
        await repository.gate.waitForCalls(1)
        // 정보를 읽기 전에도 i는 누를 수 있다. 읽지 못했을 때 열어서 다시 시도해야 한다. 별은 읽을 때까지 누를 수 없다.
        try await waitUntil { screen.barElement("정보 보기")?.isEnabled == true }
        #expect(screen.barElement("즐겨찾기")?.isEnabled == false)
        await repository.gate.open(1)
        try await waitUntil { screen.barElement("즐겨찾기")?.isEnabled == true }
        let photo = try await screen.find("사진, 2026.12.18 · 서울")
        #expect(!screen.exists("정보"))
        #expect(photo.accessibilityHint == "두 번 탭하면 정보를 열어요")

        try await screen.tap("정보 보기")
        try await screen.find("정보")
        try await waitUntil { screen.barElement("정보 닫기") != nil }
        try await waitUntil { screen.element("사진, 2026.12.18 · 서울")?.accessibilityHint == "두 번 탭하면 정보를 닫아요" }
        try await screen.tap("정보 닫기")
        try await waitUntil { !screen.exists("정보") && screen.barElement("정보 보기") != nil }

        try await screen.tap("정보 보기")
        try await screen.find("정보")
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await waitUntil { !screen.exists("정보") && screen.barElement("정보 보기") != nil }

        // VoiceOver에서는 닫혔을 때 사진을 두 번 탭하면 열린다. 눈으로 보고 한 번 누르는 일은 그대로 없다.
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await screen.find("정보")
    }

    @Test("정보가 열린 채 옆 사진으로 넘겼을 때, 열린 채로 넘긴 사진의 정보가 보여야 한다", .timeLimit(.minutes(1)))
    func infoStaysOpenAcrossPages() async throws {
        let screen = try screen("photo-01", repository: MockPhotoRepository(library: library))
        try await screen.find(fileText("photo-01"))
        try #require(screen.elements.first { $0.accessibilityValue == "10장 중 1번째" }).accessibilityIncrement()
        try await screen.find(fileText("photo-02"))
        #expect(screen.exists("정보"))
        #expect(!screen.exists(fileText("photo-01")))
        try await waitUntil { screen.barElement("정보 닫기") != nil }
    }

    @Test("장이 넘어가는 동안 아래 막대를 누르면 앞 사진에 적용되지 않고, 끝 알림이 없어도 멈추면 보이는 사진에 적용되어야 한다", .timeLimit(.minutes(1)))
    func barWaitsWhileTurning() async throws {
        let repository = MockPhotoRepository(library: library)
        var exported: [[Photo.ID]] = []
        let screen = try HostedScreen(
            PhotoScreen(
                photoId: "photo-01", photoIds: inbox, origin: "받은 편지함",
                repository: repository, editor: PhotoEditor(repository: repository), showsInfo: false
            )
            .environment(\.exportPhotos) { exported.append($0.map(\.id)) },
            pushed: true
        )
        try await waitUntil { screen.barElement("즐겨찾기")?.isEnabled == true }
        let pager = try #require(screen.window.rootViewController?.pager)
        let motion = try #require(pager.delegate as? any PagerMotion)
        let shown = try #require(pager.viewControllers?.first)
        let next = try #require(pager.dataSource?.pageViewController(pager, viewControllerAfter: shown))
        let nextId = try #require(Mirror(reflecting: next).descendant("id") as? Photo.ID)
        let favorites = Set(try await repository.allPhotos().filter(\.favorite).map(\.id))
        let position = try #require(screen.elements.first { $0.accessibilityValue?.hasPrefix("10장 중") == true }?.accessibilityValue)

        /// 넘어가는 동안 막대의 네 버튼을 모두 눌러도 아무 일이 없다. 막대는 꺼진 모양으로 바뀌지 않는다.
        func pressAllIgnored() async throws {
            for label in ["즐겨찾기", "이 사진 내보내기", "이 사진 삭제", "정보 보기"] {
                #expect(screen.barElement(label)?.isEnabled == true, "\(label)")
                try await screen.tap(label)
            }
            try await Task.sleep(for: .milliseconds(200))
            #expect(Set(try await repository.allPhotos().filter(\.favorite).map(\.id)) == favorites)
            #expect(exported.isEmpty)
            #expect(!screen.exists("사진 1장 삭제"))
            #expect(!screen.exists("정보"))
        }

        // 넘기다 손을 되돌렸다. 멈추면 다시 듣고, 그대로인 사진에 적용된다.
        motion.isMoving = { _ in true }
        pager.delegate?.pageViewController?(pager, willTransitionTo: [next])
        try await pressAllIgnored()
        motion.isMoving = { _ in false }
        pager.delegate?.pageViewController?(pager, didFinishAnimating: true, previousViewControllers: [shown], transitionCompleted: false)
        try await Task.sleep(for: .milliseconds(200))
        try await screen.tap("이 사진 내보내기")
        try await waitUntil { exported == [["photo-01"]] }
        exported = []

        // 손을 뗀 직후처럼 다음 장이 미끄러져 들어오는 중이다. 끝났다는 알림은 끝까지 오지 않는다.
        motion.isMoving = { _ in true }
        pager.delegate?.pageViewController?(pager, willTransitionTo: [next])
        pager.setViewControllers([next], direction: .forward, animated: false)
        try await pressAllIgnored()

        motion.isMoving = { _ in false }
        try await waitUntil { screen.elements.contains { $0.accessibilityValue?.hasPrefix("10장 중") == true && $0.accessibilityValue != position } }
        try await screen.tap("즐겨찾기")
        try await waitUntil {
            ((try? await repository.allPhotos().filter(\.favorite).map(\.id)).map(Set.init) ?? []) == favorites.union([nextId])
        }
        try await screen.tap("정보 보기")
        try await screen.find(fileText(nextId))
    }

    /// 정보 맨 위에 적힌 파일 이름과 용량.
    private func fileText(_ photoId: Photo.ID) -> String {
        let photo = library.photos.first { $0.id == photoId }!
        return "\(photo.fileName) · \(photo.bytes.byteText)"
    }

    @Test("정보와 큰 사진을 읽지 못했을 때, 돌아갈 수 있고 다시 시도하면 나와야 한다", .timeLimit(.minutes(1)))
    func loadFailuresRecover() async throws {
        let repository = MockPhotoRepository(
            library: library, trouble: .init(failedReadCount: 1, failedLargeThumbnailCount: 1)
        )
        let screen = try screen("photo-04", in: ["photo-04"], repository: repository)
        try await screen.find("사진 정보를 불러오지 못했어요")
        try await screen.find("사진을 불러오지 못했어요")
        #expect(screen.barElement("이 사진 삭제")?.isEnabled != true, "읽기 전에는 무엇을 지울지 모른다")

        try await screen.tap("다시 시도")
        try await screen.find("찍은 날, 2026.12.16")
        try await screen.tap("사진 다시 불러오기")
        try await screen.find("동영상, 2026.12.16 · 여의도, 12분 34초")
    }

    @Test("EXIF 원문을 눌렀을 때, 펼쳐져 원문이 나오고 다시 누르면 접혀야 한다", .timeLimit(.minutes(1)))
    func exifExpands() async throws {
        let screen = try screen("photo-04", in: ["photo-04"], repository: MockPhotoRepository(library: library))
        let showsText = { screen.elements.contains { $0.accessibilityLabel?.contains("DateTimeOriginal") == true } }
        #expect(try await screen.find("EXIF 원문").accessibilityValue == "접힘")
        try await screen.tap("EXIF 원문")
        try await waitUntil { showsText() }
        #expect(screen.element("EXIF 원문")?.accessibilityValue == "펼쳐짐")
        try await screen.tap("EXIF 원문")
        try await waitUntil { !showsText() }
    }

    @Test("폴더 줄에서 새 폴더를 만들어 옮겼을 때, 폴더 줄에 새 폴더 이름이 나와야 한다", .timeLimit(.minutes(1)))
    func movesIntoNewFolder() async throws {
        let screen = try screen("photo-01", repository: MockPhotoRepository(library: library))
        let sheet = { screen.window.rootViewController?.presentedViewController }
        try await screen.tap("폴더 받은 편지함")
        try await screen.tap("새 폴더")
        try await waitUntil { sheet()?.view.descendant(UITextField.self) != nil }
        try #require(sheet()?.view.descendant(UITextField.self)).insertText("연사")
        try await screen.tap("만들기")
        try await screen.tap("연사로 1장 옮기기")
        try await waitUntil { sheet() == nil }
        try await screen.find("폴더 연사")
    }

    /// 폴더 줄에서 새 폴더 "연사"를 만들고 옮기기를 누른다. 시트는 답을 기다리지 않고 닫힌다.
    private func moveIntoNewFolder(_ repository: ScriptedRepository) async throws -> (HostedScreen, PhotoEditor) {
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("photo-01", repository: repository, editor: editor)
        let sheet = { screen.window.rootViewController?.presentedViewController }
        try await screen.tap("폴더 받은 편지함")
        try await screen.tap("새 폴더")
        try await waitUntil { sheet()?.view.descendant(UITextField.self) != nil }
        try #require(sheet()?.view.descendant(UITextField.self)).insertText("연사")
        try await screen.tap("만들기")
        try await screen.tap("연사로 1장 옮기기")
        try await waitUntil { sheet() == nil }
        return (screen, editor)
    }

    @Test("폴더 줄에서 옮기고 답이 늦게 올 때, 시트는 바로 닫히고 폴더 줄은 서버가 답한 뒤에 새 폴더 이름으로 바뀌어야 한다", .timeLimit(.minutes(1)))
    func moveWaitsForServer() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), editStep: { _ in .wait })
        let (screen, editor) = try await moveIntoNewFolder(repository)
        await repository.editGate.waitForCalls(1)
        try await screen.find("폴더 받은 편지함")
        #expect(!screen.exists("폴더 연사"), "서버에 들어가기 전에는 옮긴 것처럼 보이지 않는다")
        await repository.editGate.open(1)
        try await screen.find("폴더 연사")
        #expect(editor.batchChanges.map(\.count) == [1])
    }

    @Test("폴더 줄에서 옮기다 실패했을 때, 폴더 줄은 원래대로 남고 알림에 다시 시도가 있어야 한다", .timeLimit(.minutes(1)))
    func moveFailureKeepsFolder() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), editStep: { $0 == 1 ? .refuseUnverified : .normal })
        let (screen, editor) = try await moveIntoNewFolder(repository)
        try await waitUntil { !editor.batchSender.failures.isEmpty }
        try await screen.find("폴더 받은 편지함")
        #expect(!screen.exists("폴더 연사"))
        let failure = try #require(editor.batchSender.failures.first)
        #expect(failure.failureMessage == "사진 1장을 옮기지 못했어요" && editor.batchSender.canRetry(failure))
        editor.batchSender.retry(failure)
        try await screen.find("폴더 연사")
    }
}

@MainActor
struct TakenDateSheetTests {
    private let photo: Photo

    init() throws {
        photo = try #require(try MockLibrary.load().photos.first { $0.id == "photo-40" })
    }

    @Test("날짜를 저장하지 못했을 때, 이유를 보이고 다시 저장할 수 있어야 하며 지우는 중인 사진이면 더 누를 수 없어야 한다", .timeLimit(.minutes(1)))
    func showsFailure() async throws {
        var errors: [any Error] = [URLError(.timedOut), PhotoRepositoryError.photoPurging(["photo-40"])]
        let screen = try HostedScreen(TakenDateSheet(photo: photo, form: TakenDateForm(photo: photo), showShift: {}, repository: MockPhotoRepository(library: try MockLibrary.load())) { _ in throw errors.removeFirst() })
        #expect(try await !screen.find("이 날짜로 바꾸기").isEnabled)
        try await waitUntil { screen.window.descendant(UIDatePicker.self) != nil }
        let picker = try #require(screen.window.descendant(UIDatePicker.self))
        picker.date = try Date("2026-10-05T12:00:00Z", strategy: .iso8601)
        picker.sendActions(for: .valueChanged)
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == true }

        try await screen.tap("이 날짜로 바꾸기")
        try await screen.find("날짜를 바꾸지 못했어요. 다시 시도해 주세요")
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == true }
        try await screen.tap("이 날짜로 바꾸기")
        try await screen.find("완전히 지우는 중인 사진이라 날짜를 바꿀 수 없어요")
        try await waitUntil { screen.element("이 날짜로 바꾸기")?.isEnabled == false }
        #expect(screen.element("파일 날짜로 되돌리기 · 2026.11.20")?.isEnabled == false)
    }
}
