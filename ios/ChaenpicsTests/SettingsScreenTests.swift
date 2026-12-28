import Foundation
import Testing
@testable import Chaenpics

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SettingsScreenTests {
    private func screen(webURL: URL? = nil) throws -> HostedScreen {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        return try HostedScreen(SettingsScreen(
            notifier: PhoneNotifier(center: FakeNotificationCenter(), defaults: defaults),
            homes: HomeLocationStore(defaults: defaults),
            webURL: webURL
        ))
    }

    /// 폰과 서버 알림이 한 묶음에 있고, 모든 종류가 일주일에 한 번까지만 와서 줄마다 "주 1회"를 붙인다.
    @Test func notificationsAreOneGroupWithWeeklyNote() async throws {
        let screen = try screen()

        for kind in AppNotification.Kind.allCases {
            try await screen.find("\(kind.title), 주 1회")
        }
        #expect(!screen.exists("폰에서 보내는 알림"))
        #expect(!screen.exists("서버에서 보내는 알림"))
    }

    /// 웹은 여는 줄 하나다. 주소 글, 복사, 공유는 없다.
    @Test func webIsOneRow() async throws {
        let screen = try screen(webURL: WebViewer.staging)

        try await screen.find("웹으로 보기")
        #expect(!screen.exists("주소 복사"))
        #expect(!screen.exists("공유"))
        #expect(!screen.exists(WebViewer.staging.absoluteString))
    }

    /// 설명 줄은 화면에 없고 VoiceOver 힌트로만 남는다.
    @Test func explanationsAreHintsNotLines() async throws {
        let screen = try screen()

        let home = try await screen.find("집 위치 정하기")
        #expect(home.accessibilityHint == "집을 정하면 집과 자주 가는 곳에서 먼 사진에 여행 폴더를 추천해요")
        #expect(!screen.exists("집을 정하면 집과 자주 가는 곳에서 먼 사진에 여행 폴더를 추천해요"))
        #expect(!screen.exists("직접 묶거나 푼 건 두고, 다음에 앱을 열 때 다시 묶어요"))
        let similar = try await screen.find("비슷한 사진")
        #expect(similar.accessibilityHint == "직접 묶거나 푼 건 두고, 다음에 앱을 열 때 다시 묶어요")
    }

    @Test func buildsWithoutAWebHaveNoWebRow() async throws {
        let screen = try screen()

        try await screen.find("집 위치 정하기")
        #expect(!screen.exists("웹으로 보기"))
    }
}
