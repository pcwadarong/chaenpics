import SwiftUI

/// 화면 아래에 떠 있는 작은 캡슐 알림. 저장하거나 다시 읽지 못한 것, 방금 바꾼 것과, 그때 할 수 있는 일.
/// 방금 바꾼 것은 `UndoNotice`가 잠깐 띄우고, 저장하지 못했거나 결과를 모르는 것은 누를 때까지 남는다.
struct SaveNotice<ButtonDialog: ViewModifier>: View {
    let message: String
    /// 버튼 없이 도는 표시와 글만 두는 알림이면 nil이다(`init(working:)`).
    let buttonTitle: String?
    let action: () -> Void
    /// 하지 않고 넘길 수 있을 때만 정한다.
    var close: (() -> Void)?
    /// 버튼에 붙여 띄우는 확인 창. iOS 26은 누른 버튼 바로 위에 작은 창으로 뜬다.
    let buttonDialog: ButtonDialog

    init(
        message: String, buttonTitle: String?, buttonDialog: ButtonDialog,
        action: @escaping () -> Void, close: (() -> Void)? = nil
    ) {
        self.message = message
        self.buttonTitle = buttonTitle
        self.buttonDialog = buttonDialog
        self.action = action
        self.close = close
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        AdaptiveStack(spacing: 4) {
            HStack(spacing: 8) {
                if buttonTitle == nil {
                    // 민트는 종이 바탕에서 잘 보이지 않아 연필색으로 돈다.
                    ProgressView()
                        .controlSize(.small)
                        .tint(Theme.Colors.pencil)
                }
                // 두 줄이면 다 읽힌다. 실패 글이 더 길면 자르지 않고 더 늘어난다.
                Text(message)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
            }
            // 버튼이 없으면 캡슐 높이를 버튼이 있는 알림과 맞춘다.
            .frame(minHeight: Theme.Spacing.minTouchTarget)
            if let buttonTitle {
                Button(action: action) {
                    Text(buttonTitle)
                        .font(Theme.Fonts.label.bold())
                        .foregroundStyle(Theme.Colors.ink)
                        .padding(.horizontal, 10)
                        .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .modifier(buttonDialog)
            }
            if let close {
                Button(action: close) { CloseIcon(title: "알림 닫기") }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                    .contentShape(.rect)
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, buttonTitle == nil ? 18 : 6)
        // 떠 있는 하단 탭과 같은 재질이다. 한 줄이면 캡슐이고, 두 줄이면 같은 둥글기로 늘어난다.
        .background {
            let shape = RoundedRectangle(cornerRadius: Theme.Spacing.minTouchTarget / 2, style: .continuous)
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Theme.Colors.paper.opacity(0.35)))
                .shadow(color: Theme.Colors.ink.opacity(0.12), radius: 10, y: 2)
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, 4)
        .onAppear { AccessibilityNotification.Announcement(message).post() }
        // 아래에서 살짝 올라오며 나타나고, 내려가며 흐려진다. 상태를 바꾼 쪽이 애니메이션을 주지 않아도 움직인다.
        .transition(
            (reduceMotion ? AnyTransition.opacity : .opacity.combined(with: .offset(y: 16)))
                .animation(.easeOut(duration: 0.25))
        )
        // 밀어 넣은 화면 맨 아래에 두어도 탭 막대에 깔리지 않는다. 탭 막대 묶음과 `floatingNotices` 안에서는 0이라 그대로다.
        .clearsTabBar()
    }
}

extension SaveNotice where ButtonDialog == EmptyModifier {
    init(message: String, buttonTitle: String, action: @escaping () -> Void, close: (() -> Void)? = nil) {
        self.init(message: message, buttonTitle: buttonTitle, buttonDialog: EmptyModifier(), action: action, close: close)
    }

    /// 뒤에서 하는 일을 기다리는 동안. 누를 것은 없고, 그동안 다른 일을 할 수 있다.
    init(working message: String) {
        self.init(message: message, buttonTitle: nil, buttonDialog: EmptyModifier(), action: {})
    }
}
