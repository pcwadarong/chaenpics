import SwiftUI

/// 새 폴더의 이름을 적고 만드는 줄. 만들지 못하면 아래에 이유를 적는다.
struct NewFolderField: View {
    @Bindable var form: NewFolderForm
    var focusesOnAppear = false
    var isDisabled = false
    let create: (_ name: String) async throws -> Void
    var created: () -> Void = {}

    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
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
            .disabled(isDisabled)
            if let errorMessage = form.errorMessage {
                Text(errorMessage)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
        }
        .onAppear { if focusesOnAppear { isNameFocused = true } }
    }

    private func save() {
        guard !isDisabled else { return }
        Task {
            if await form.save(with: create) {
                isNameFocused = false
                created()
            } else if let errorMessage = form.errorMessage {
                isNameFocused = true
                // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
                AccessibilityNotification.Announcement(errorMessage).post()
            }
        }
    }
}
