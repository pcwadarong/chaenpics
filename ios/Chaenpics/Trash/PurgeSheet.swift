import SwiftUI

/// 완전히 지우기 전에 확인받고, 지운 뒤에 무엇이 남았는지 알리는 시트.
struct PurgeSheet: View {
    let form: PurgeForm
    let purged: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "지금 비우기", isCloseDisabled: form.isSaving, height: .half) {
            if let result = form.result {
                ForEach(result.messages, id: \.self, content: text)
                    .onAppear { AccessibilityNotification.Announcement(result.messages.joined(separator: "\n")).post() }
            } else if form.hasPhotos {
                text(form.target.detail)
                text(PurgeTarget.lockNote)
            }
        }
        // 반 높이에서 글이 넘쳐도 지우기 버튼이 스크롤 아래로 숨지 않게 시트 바닥에 붙인다.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if form.result != nil {
                    Button { dismiss() } label: { Text("확인").frame(maxWidth: .infinity) }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                } else {
                    if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
                    if form.isConfirming {
                        Button {
                            Task { if await form.purge() { purged() } }
                        } label: {
                            Text(form.isSaving ? "지우는 중" : form.target.confirmTitle).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
                        .disabled(!form.isReady)
                    } else if form.hasPhotos {
                        // 지우기 버튼이 있던 곳이라, 이어서 눌러도 바뀐 장 수를 보지 않고 지우지 않는다.
                        Button(action: form.confirmAgain) {
                            Text("\(form.target.photos.count.photoCountText)으로 다시 확인하기").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    }
                }
            }
            .sheetBarStyle()
        }
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
    }
}
