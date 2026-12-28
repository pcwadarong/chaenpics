import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 하단 탭의 날짜별. 날짜별 화면이 무엇을 보여주는지는 `DaysScreenTests`가 본다.
@MainActor
struct DaysTabTests {
    /// 앱을 열고 폴더 홈이 다 읽힌 뒤 전체 사진을 몇 번 읽었는지.
    private func photoReadsAtLaunch(of view: (ScriptedRepository) -> some View) async throws -> Int {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()))
        let screen = try HostedScreen(view(repository))
        try await screen.find("폴더 7 · 사진 60장 · 1.6GB")
        try await Task.sleep(for: .milliseconds(500))
        return await repository.photoReads.count
    }

    @Test("앱을 열었을 때, 날짜별 탭은 사진을 읽지 않고 처음 열 때 읽어야 한다", .timeLimit(.minutes(1)))
    func loadsOnFirstOpen() async throws {
        let folderHomeOnly = try await photoReadsAtLaunch { FolderHomeScreen(repository: $0, editor: PhotoEditor(repository: $0)) }
        let repository = ScriptedRepository(base: MockPhotoRepository(library: try .load()))
        let screen = try HostedScreen(RootView(repository: repository))
        try await screen.find("폴더 7 · 사진 60장 · 1.6GB")
        try await Task.sleep(for: .milliseconds(500))
        let atLaunch = await repository.photoReads.count
        #expect(atLaunch == folderHomeOnly, "앱을 열 때 폴더 홈 말고도 사진을 읽었다")

        try await screen.tap("날짜별")
        try await screen.find("2026.12.18 금, 사진 2장")
        #expect(await repository.photoReads.count > atLaunch)
    }

    @Test("날짜별 탭에서 보기와 달을 바꾸고 다른 탭에 갔다 왔을 때, 보던 보기와 달이 남아야 한다", .timeLimit(.minutes(1)))
    func keepsPlaceAcrossTabs() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let screen = try HostedScreen(RootView(repository: repository))
        try await screen.tap("날짜별")
        try await screen.find("2026.12.18 금, 사진 2장")
        try await screen.tap("월")
        try await screen.tap("이전 달")
        try await screen.find("2026.11")
        try await screen.tap("인물")
        try await waitUntil { !screen.exists("2026.11") }
        try await screen.tap("날짜별")
        try await screen.find("2026.11")
        #expect(screen.element("월")?.isSelected == true)
    }

    @Test("날짜별이 탭의 첫 화면일 때, 다른 탭과 같은 머리에 뒤로가기 없이 고르기가 되어야 한다", .timeLimit(.minutes(1)))
    func tabRootHeader() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let screen = try HostedScreen(
            DaysScreen(placement: .tab, repository: repository, editor: PhotoEditor(repository: repository)) { _, _ in },
            pushed: true
        )
        try await screen.find("2026.12.18 금, 사진 2장")
        #expect(screen.element("날짜별")?.accessibilityTraits.contains(.header) == true)
        #expect(screen.exists("chaenpics") && screen.exists("60장"))
        #expect(!screen.exists("뒤로") && !screen.exists("Back"))
        let select = try await screen.find("선택")
        #expect(select.accessibilityFrame.width.rounded() >= 44 && select.accessibilityFrame.height.rounded() >= 44)
        try await screen.tap("선택")
        try await screen.tap("사진, 2026.12.18")
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix("1장 선택 · ") == true } }
        try await screen.tap("선택 취소")
        try await waitUntil { screen.exists("선택") }
    }
}
