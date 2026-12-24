import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 폴더 홈과 폴더 안이 상태에 따라 무엇을 보여주는지. 손가락과 스크롤은 `FolderUITests`에서 본다.
@MainActor
struct FolderScreenStateTests {
    private let library: MockLibrary
    private static let inbox = "받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요"

    init() throws {
        library = try .load()
    }

    private func expectTouchable(_ labels: [String], in screen: HostedScreen) async throws {
        for label in labels {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
    }

    @Test("앱을 열었을 때, 목데이터의 숫자와 폴더가 보이고 누르는 요소는 44pt 이상이어야 한다", .timeLimit(.minutes(1)))
    func homeShowsSummary() async throws {
        let screen = try HostedScreen(RootView(repository: MockPhotoRepository(library: library)))
        try await screen.find("폴더 7 · 사진 60장 · 1.6GB")
        try await expectTouchable([
            "검색", "가져오기", Self.inbox, "날짜별, 연·월·주·달력", "메모, 3장 · 하루 1개", "즐겨찾기, 7장", "폴더 정렬", "새 폴더",
            "여행, 폴더 3 · 27장", "간직, 6장", "블로그 대기, 9장", "아카이브, 8장", "휴지통, 버린 사진을 30일 동안 보관해요", "정리", "인물",
        ], in: screen)
    }

    @Test("폴더에 들어갔을 때, 누르는 요소는 44pt 이상이고 받은 편지함에서만 하위 폴더를 만들 수 없어야 한다", .timeLimit(.minutes(1)))
    func folderControls() async throws {
        let repository = MockPhotoRepository(library: library)
        func screen(_ id: Folder.ID, parents: [Folder.ID] = []) throws -> HostedScreen {
            func folder(_ id: Folder.ID) throws -> Folder { try #require(library.folders.first { $0.id == id }) }
            return try HostedScreen(FolderScreen(
                folder: folder(id), parents: parents.map(folder), repository: repository,
                editor: PhotoEditor(repository: repository), open: { _ in }
            ))
        }
        let jeju = try screen("folder-jeju", parents: ["folder-travel"])
        try await expectTouchable(
            ["선택", "전체", "즐겨찾기", "콩이", "하위 폴더 만들기", "1일차, 12장", "여행 폴더로 돌아가기"], in: jeju
        )
        let inbox = try screen("folder-inbox")
        try await inbox.find("동영상, 2026.12.16 · 여의도, 12분 34초")
        #expect(!inbox.exists("하위 폴더 만들기"))
    }

    @Test("깊이 들어갔을 때, 뒤로 버튼이 바로 앞 폴더로 화면 안에 보여야 한다", .timeLimit(.minutes(1)))
    func deepPathShowsNearestFolder() async throws {
        let parents = ["간직", "인물", "이름이 조금 긴 하위 폴더", "그 안의 하위 폴더"]
        let screen = try HostedScreen(SubScreen(title: "더 안쪽 폴더", parents: parents) { EmptyView() })
        let width = screen.window.bounds.width
        try await waitUntil {
            guard let frame = screen.element("그 안의 하위 폴더 폴더로 돌아가기")?.accessibilityFrame else { return false }
            return frame.width > 0 && frame.maxX <= width
        }
    }

    @Test("읽지 못했을 때, 다시 시도를 누르면 진행 중임을 보이고 내용이 나와야 한다", .timeLimit(.minutes(1)))
    func retryRecovers() async throws {
        let gate = Gate()
        let loader = Loader {
            if await gate.enter() == 1 { throw URLError(.notConnectedToInternet) }
            return "내용"
        }
        let screen = try HostedScreen(LoadableView(loader: loader, failureMessage: "읽지 못했어요") { Text($0) })
        await gate.open(1)
        try await screen.find("읽지 못했어요")
        try await screen.tap("다시 시도")
        #expect(try await !screen.find("불러오는 중").isEnabled)
        await gate.open(2)
        try await screen.find("내용")
    }

    @Test("저장한 뒤 다시 읽기가 실패해도, 보이는 화면과 돌아온 화면 모두 바꾼 값으로 보여야 한다", .timeLimit(.minutes(1)))
    func followsEditWhenReloadFails() async throws {
        let calls = Counter()
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let loader = Loader(editor: editor) {
            if await calls.next() > 1 { throw URLError(.notConnectedToInternet) }
            return try await FavoritePhotos(all: repository.allPhotos())
        }
        let content = { LoadableView(loader: loader, failureMessage: "") { Text("\($0.photos.count)장") } }
        var screen: HostedScreen? = try HostedScreen(content())
        try await screen?.find("7장")
        try await editor.save(PhotoEdits(favorite: true), for: "photo-01")
        try await screen?.find("8장")

        screen = nil
        try await editor.save(PhotoEdits(favorite: true), for: "photo-03")
        screen = try HostedScreen(content())
        try await screen?.find("9장")
        #expect(await calls.count == 2)
    }

    @Test("즐겨찾기를 저장하지 못했을 때, 화면을 떠나도 알리고 다시 저장하면 사라져야 한다", .timeLimit(.minutes(1)))
    func failedFavoriteNotice() async throws {
        let repository = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let screen = try HostedScreen(FolderHomeScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap(Self.inbox)
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await screen.find("정보")
        // 넘어가는 동안에는 폴더 안의 즐겨찾기 칩도 남아 있다.
        try await waitUntil { !screen.exists("선택") }
        try await screen.tap("즐겨찾기")
        let notice = "즐겨찾기 1장을 저장하지 못했어요"
        try await screen.find(notice)
        #expect(screen.element("즐겨찾기")?.isSelected == true)
        try await expectTouchable(["다시 저장"], in: screen)

        try await screen.tap("받은 편지함 화면으로 돌아가기")
        try await screen.find("선택")
        #expect(screen.exists(notice))
        #expect(!screen.exists("사진, 2026.12.18 · 서울, 즐겨찾기"))
        try await screen.tap("다시 저장")
        try await screen.find("사진, 2026.12.18 · 서울, 즐겨찾기")
        #expect(!screen.exists(notice))
    }

    @Test("완전히 지우는 중인 사진의 별을 눌렀을 때, 이유를 알리고 다시 저장하라고 하지 않아야 한다", .timeLimit(.minutes(1)))
    func purgingFavoriteNotice() async throws {
        let repository = MockPhotoRepository(library: library, trouble: .init(purgingPhotoIds: ["photo-01"]))
        let screen = try HostedScreen(FolderHomeScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap(Self.inbox)
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await screen.find("정보")
        // 넘어가는 동안에는 폴더 안의 즐겨찾기 칩도 남아 있다.
        try await waitUntil { !screen.exists("선택") }
        try await screen.tap("즐겨찾기")
        let notice = "완전히 지우는 중인 사진이라 즐겨찾기를 바꿀 수 없어요"
        try await screen.find(notice)
        #expect(screen.element("즐겨찾기")?.isSelected == false)
        #expect(!screen.exists("다시 저장"))
        try await screen.tap("닫기")
        try await waitUntil { !screen.exists(notice) }
    }

    @Test("새 폴더를 저장하는 동안, 닫기 버튼과 끌어 내리기로 시트를 닫을 수 없고 끝나면 닫혀야 한다", .timeLimit(.minutes(1)))
    func sheetStaysOpenWhileSaving() async throws {
        let gate = Gate()
        var isShown = true
        let screen = try HostedScreen(Color.clear.sheet(isPresented: Binding { isShown } set: { isShown = $0 }) {
            NewFolderSheet { _ in
                if await gate.enter() == 1 { throw PhotoRepositoryError.folderNameTaken }
            }
        })
        #expect(try await !screen.find("만들기").isEnabled)
        let sheet = try #require(screen.window.rootViewController?.presentedViewController)
        #expect(!sheet.isModalInPresentation)
        // 짧은 시트라 반 높이로 열고, 끌어 올릴 수 있으며 손잡이가 보인다.
        let presentation = try #require(sheet.sheetPresentationController)
        #expect(Set(presentation.detents.map(\.identifier)) == [.medium, .large])
        #expect(presentation.selectedDetentIdentifier == .medium)
        #expect(presentation.prefersGrabberVisible)
        try #require(sheet.view.descendant(UITextField.self)).insertText("느린 폴더")
        try await waitUntil { screen.element("만들기")?.isEnabled == true }

        try await screen.tap("만들기")
        await gate.waitForCalls(1)
        #expect(try await !screen.find("만드는 중").isEnabled)
        #expect(screen.element("닫기")?.isEnabled == false)
        #expect(sheet.isModalInPresentation)
        await gate.open(1)
        try await screen.find("이미 있는 폴더예요")
        #expect(screen.element("닫기")?.isEnabled == true)
        #expect(!sheet.isModalInPresentation)

        try await screen.tap("만들기")
        await gate.open(2)
        try await waitUntil { !isShown }
    }
}
