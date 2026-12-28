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

    /// 탭 막대가 차지하는 자리(잰 높이)는 막대 위 끝에서 8pt 위까지다. 홈 표시줄 영역에 걸친 만큼은 빠져,
    /// 스크롤 끝 여백과 아래 알림이 막대 위 끝 + 8pt에 맞는다. 막대 아래 끝은 화면 끝에서 정한 만큼 떠 있다.
    @Test func measuredHeightEndsAboveFloatingBar() async throws {
        let screen = try HostedScreen(FloatingBarHost())
        let tab = try await screen.find("폴더")
        let end = try await screen.find("막대 자리 위")
        try await Task.sleep(for: .milliseconds(100))
        let window = screen.window
        #expect(tab.accessibilityFrame.minY - end.accessibilityFrame.maxY == 8)
        #expect(window.bounds.maxY - tab.accessibilityFrame.maxY
            == AppTabBar.gapFromScreenEdge(homeIndicator: window.safeAreaInsets.bottom))
    }
}

/// `RootView`처럼 안전 영역 아래 높이를 재서 막대에 넘긴다. 막대 위 빈 자리의 끝에 표식을 둔다.
private struct FloatingBarHost: View {
    @State private var homeIndicator: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.overlay(alignment: .bottom) {
                Color.clear.frame(height: 2)
                    .accessibilityElement()
                    .accessibilityLabel("막대 자리 위")
            }
            AppTabBar(selection: .constant(.folders), homeIndicator: homeIndicator)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { homeIndicator = $0 }
    }
}

/// SF Symbol 이름이 틀리면 에러 없이 빈 칸으로 그려진다. 고른 탭의 채운 모양도 같이 본다.
struct TabBarIconTests {
    @Test(arguments: AppTab.allCases)
    func iconExistsInBothStates(tab: AppTab) {
        #expect(UIImage(systemName: tab.icon) != nil)
        // 정리의 반짝이는 이미 채운 모양이고 날짜별의 달력은 채운 모양이 없다. 고른 탭은 회색 알약으로만 갈린다.
        if tab != .cleanup && tab != .days { #expect(UIImage(systemName: tab.icon + ".fill") != nil) }
    }
}
