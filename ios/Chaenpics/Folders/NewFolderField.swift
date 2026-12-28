import SwiftUI

/// 폴더 이름을 적고 만들거나 바꾸는 줄. 글은 `form.wording`을 따른다. 저장하지 못하면 아래에 이유를 적는다.
struct NewFolderField: View {
    @Bindable var form: NewFolderForm
    var focusesOnAppear = false
    /// 화면을 그린 때가 아니라 누른 때의 값을 봐야 해서 부를 때마다 묻는다.
    var canCreate: () -> Bool = { true }
    let create: (_ name: String) async throws -> Void
    var created: () -> Void = {}
    /// 이름 칸에서 손을 뗐을 때. 빈 칸을 닫는 데 쓴다.
    var focusLost: () -> Void = {}
    /// 어디에 만들어지는지. 화면에는 자리로 보이니 VoiceOver에만 읽힌다.
    var placeHint: String?
    /// 있으면 만들기 옆에 작은 닫기를 둔다.
    var close: (() -> Void)?

    @FocusState private var isNameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveStack(spacing: 6) {
                OutlineTextField(label: form.wording.field, text: $form.name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .accessibilityHint(placeHint ?? "")
                Button(action: save) {
                    Text(form.isSaving ? form.wording.busyAction : form.wording.action)
                        .accessibilityLabel(form.isSaving ? form.wording.busyAction : form.wording.spokenAction)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, horizontalPadding: 14))
                .disabled(!form.canSave)
                if let close {
                    Button(action: close) { CloseIcon(title: "새 폴더 닫기", size: 17) }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.Colors.pencil)
                        .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                        .disabled(form.isSaving)
                }
            }
            .disabled(!canCreate())
            if let errorMessage = form.errorMessage {
                Text(errorMessage)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
        }
        .onAppear { if focusesOnAppear { isNameFocused = true } }
        .onChange(of: isNameFocused) { _, isFocused in if !isFocused { focusLost() } }
    }

    private func save() {
        guard canCreate(), let saving = form.startSaving(with: create) else { return }
        Task {
            if await saving.value {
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
