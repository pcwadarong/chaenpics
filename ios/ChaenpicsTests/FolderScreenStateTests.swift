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
            "검색", "가져오기", Self.inbox, "메모, 3장 · 하루 1개", "즐겨찾기, 7장", "폴더 정렬", "새 폴더",
            "여행, 폴더 3 · 27장", "간직, 6장", "블로그 대기, 9장", "아카이브, 8장", "휴지통, 버린 사진을 30일 동안 보관해요", "날짜별", "정리", "인물",
        ], in: screen)
    }

    @Test("사진을 열었을 때, 사진 앱처럼 탭 막대가 숨고 아래 막대에 사진의 버튼이 있으며 돌아가면 탭 막대가 다시 보여야 한다", .timeLimit(.minutes(1)))
    func photoHidesTabBar() async throws {
        let screen = try HostedScreen(RootView(repository: MockPhotoRepository(library: library)))
        try await screen.tap(Self.inbox)
        try await screen.tap("사진, 2026.12.18 · 서울")
        try await waitUntil { !screen.exists("인물") }
        for label in ["이 사진 내보내기", "즐겨찾기", "정보 보기", "이 사진 삭제"] {
            try await waitUntil { screen.barElement(label) != nil }
        }
        try await screen.back(to: "받은 편지함")
        try await screen.find("인물")
    }

    @Test("폴더에 들어갔을 때, 누르는 요소는 44pt 이상이고 받은 편지함에서만 더 보기(하위 폴더 만들기)가 없어야 한다", .timeLimit(.minutes(1)))
    func folderControls() async throws {
        let repository = MockPhotoRepository(library: library)
        func screen(_ id: Folder.ID, parents: [Folder.ID] = []) throws -> HostedScreen {
            func folder(_ id: Folder.ID) throws -> Folder { try #require(library.folders.first { $0.id == id }) }
            return try HostedScreen(FolderScreen(
                folder: folder(id), parents: parents.map(folder), repository: repository,
                editor: PhotoEditor(repository: repository), open: { _ in }
            ), pushed: true)
        }
        let jeju = try screen("folder-jeju", parents: ["folder-travel"])
        try await expectTouchable(["전체", "즐겨찾기", "콩이", "1일차, 12장"], in: jeju)
        // 막대의 버튼은 크기를 시스템이 정한다.
        try await waitUntil { jeju.barElement("검색") != nil && jeju.barElement("선택") != nil && jeju.barElement("더 보기") != nil }
        // 장 수는 제목 옆에 하위 폴더까지 센 수만 두고, 바로 든 사진의 수와 보관 배지는 화면에 적지 않는다.
        try await jeju.find("2026.10 제주, 27장")
        #expect(!jeju.exists("이 폴더에 바로 든 사진 · 4장"))
        #expect(!jeju.exists("기기에 보관 ON"))
        let inbox = try screen("folder-inbox")
        try await inbox.find("동영상, 2026.12.16 · 여의도, 12분 34초")
        #expect(inbox.barElement("더 보기") == nil)
        // 바로 든 사진 없이 하위 폴더에만 있으면 안내 문장을 두지 않는다. 칩은 하위 폴더까지 거르니 남기고, 누르면 하위 폴더의 사진이 나온다.
        let travel = try screen("folder-travel")
        try await travel.find("여행, 27장")
        #expect(!travel.exists("사진 27장은 모두 하위 폴더에 있어요"))
        let isCell: (NSObject) -> Bool = { ($0.accessibilityLabel ?? "").hasPrefix("사진, ") }
        #expect(!travel.elements.contains(where: isCell))
        try await travel.tap("콩이")
        try await waitUntil { travel.elements.contains(where: isCell) }
        // 거를 태그도 즐겨찾기도 없는 폴더에는 칩 줄이 없다.
        let archive = try screen("folder-archive")
        try await archive.find("아카이브, 8장")
        #expect(!archive.exists("전체"))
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
        try await screen.tap("정보 보기")
        try await screen.find("정보")
        // 넘어가는 동안에는 폴더 안의 즐겨찾기 칩도 남아 있다.
        try await waitUntil { !screen.exists("받은 편지함, 10장") }
        try await screen.tap("즐겨찾기")
        let notice = "즐겨찾기 1장을 저장하지 못했어요"
        try await screen.find(notice)
        #expect(screen.exists("즐겨찾기 해제"))
        try await expectTouchable(["다시 저장"], in: screen)

        try await screen.back(to: "받은 편지함")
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
        try await screen.tap("정보 보기")
        try await screen.find("정보")
        // 넘어가는 동안에는 폴더 안의 즐겨찾기 칩도 남아 있다.
        try await waitUntil { !screen.exists("받은 편지함, 10장") }
        try await screen.tap("즐겨찾기")
        let notice = "완전히 지우는 중인 사진이라 즐겨찾기를 바꿀 수 없어요"
        try await screen.find(notice)
        // 알림과 꺼진 별은 같은 차례에 바뀌지만, 막대의 버튼 이름은 한 박자 늦게 바뀐다(20번 중 2번은 알림이 보일 때 아직 "해제"였다).
        try await waitUntil { screen.exists("즐겨찾기") && !screen.exists("즐겨찾기 해제") }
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
