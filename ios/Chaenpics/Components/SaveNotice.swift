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
                Button(action: close) {
                    Text("×").accessibilityLabel("알림 닫기")
                }
                .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.symbol)))
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, 8)
        .background(Theme.Colors.white)
        .overlay(alignment: .top) { Theme.Colors.ink.frame(height: Theme.Shape.outline) }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}
