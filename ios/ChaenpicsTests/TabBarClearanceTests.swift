import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

/// 탭 막대는 화면 위에 얹혀 있어, 화면 맨 아래 알림이 스스로 비키지 않으면 그 밑에 깔려 누를 수 없다.
@MainActor
struct TabBarClearanceTests {
    /// 화면 맨 아래에서 버튼 아래쪽 끝까지의 거리.
    private func gap(below label: String, in view: some View) async throws -> CGFloat {
        let screen = try HostedScreen(view)
        let button = try await screen.find(label)
        try await Task.sleep(for: .milliseconds(100))
        return screen.window.bounds.maxY - screen.window.safeAreaInsets.bottom - button.accessibilityFrame.maxY
    }

    private func bottomNotices(_ titles: [String]) -> some View {
        VStack(spacing: 0) {
            Color.clear
            ForEach(titles, id: \.self) { SaveNotice(message: "알림", buttonTitle: $0) {} }
        }
    }

    @Test func noticeRisesAboveTabBar() async throws {
        let onTab = try await gap(below: "확인", in: bottomNotices(["확인"]).environment(\.tabBarHeight, 50))
        let alone = try await gap(below: "확인", in: bottomNotices(["확인"]))
        #expect(onTab - alone == 50)
    }

    /// 알림 묶음에 붙이면 묶음 아래만 비우고, 알림 사이는 벌리지 않는다.
    @Test func groupedNoticesRiseOnce() async throws {
        let view = VStack(spacing: 0) {
            Color.clear
            VStack(spacing: 0) {
                SaveNotice(message: "위", buttonTitle: "위 알림") {}
                SaveNotice(message: "아래", buttonTitle: "아래 알림") {}
            }
            .clearsTabBar()
        }
        .environment(\.tabBarHeight, 50)
        let screen = try HostedScreen(view)
        let upper = try await screen.find("위 알림")
        let lower = try await screen.find("아래 알림")
        try await Task.sleep(for: .milliseconds(100))
        let bottom = screen.window.bounds.maxY - screen.window.safeAreaInsets.bottom
        #expect(bottom - lower.accessibilityFrame.maxY >= 50)
        #expect(lower.accessibilityFrame.minY - upper.accessibilityFrame.maxY < 50)
    }

    /// 홈 표시줄이 있으면 막대가 그 영역에 걸쳐 표시줄 바로 위에 서고, 홈 버튼 기기에서도 화면 끝에 붙지 않는다.
    @Test func floatingGapFromScreenEdge() {
        #expect(AppTabBar.gapFromScreenEdge(homeIndicator: 34) == 22)
        #expect(AppTabBar.gapFromScreenEdge(homeIndicator: 0) == 12)
    }
}
