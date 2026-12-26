import SwiftUI

/// 화면 아래에 띄운다. 저장하거나 다시 읽지 못한 것, 방금 바꾼 것과, 그때 할 수 있는 일.
struct SaveNotice: View {
    let message: String
    let buttonTitle: String
    let action: () -> Void
    /// 하지 않고 넘길 수 있을 때만 정한다.
    var close: (() -> Void)?

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Text(message)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(buttonTitle, action: action)
                .buttonStyle(OutlineButtonStyle(height: 36))
            if let close {
                // 36pt 버튼 옆에서 높이가 어긋나지 않게 막대는 36pt로 두고, 터치만 위아래로 4pt씩 넓혀 44pt를 지킨다.
                Button(action: close) { CloseIcon(title: "알림 닫기") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(width: Theme.Spacing.minTouchTarget, height: 36)
                    .contentShape(Rectangle().inset(by: -4))
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, 8)
        .background(Theme.Colors.white)
        .overlay(alignment: .top) { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
        // 밀어 넣은 화면 맨 아래에 두어도 탭 막대에 깔리지 않는다. 탭 막대 묶음과 시트 안에서는 0이라 그대로다.
        .clearsTabBar()
    }
}
