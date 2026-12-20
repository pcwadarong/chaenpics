import SwiftUI

struct NewFolderSheet: View {
    let create: (_ name: String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form = NewFolderForm()
    @FocusState private var isNameFocused: Bool

    var body: some View {
        // 저장 중에 닫으면 실패를 알릴 곳이 없고, 다시 연 시트가 앞 저장 때문에 닫힌다.
        SheetScaffold(title: "새 폴더", isCloseDisabled: form.isSaving) {
            AdaptiveStack(spacing: 6) {
                OutlineTextField(label: "새 폴더 이름", text: $form.name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Button(action: save) {
                    Text(form.isSaving ? "만드는 중" : "+ 만들기")
                        .accessibilityLabel(form.isSaving ? "만드는 중" : "만들기")
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, horizontalPadding: 14))
                .disabled(!form.canSave)
            }
            if let errorMessage = form.errorMessage {
                Text(errorMessage)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
        }
        .onAppear { isNameFocused = true }
    }

    private func save() {
        Task {
            if await form.save(with: create) {
                dismiss()
            } else if let errorMessage = form.errorMessage {
                isNameFocused = true
                // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
                AccessibilityNotification.Announcement(errorMessage).post()
            }
        }
    }
}
