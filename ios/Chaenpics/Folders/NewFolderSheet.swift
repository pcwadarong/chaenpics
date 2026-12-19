import SwiftUI

struct NewFolderSheet: View {
    let create: (_ name: String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var isNameFocused: Bool

    private var isNameEmpty: Bool {
        Folder.normalizedName(name).isEmpty
    }

    var body: some View {
        SheetScaffold(title: "새 폴더") {
            HStack(spacing: 6) {
                OutlineTextField(label: "새 폴더 이름", text: $name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                Button(action: save) {
                    Text("+ 만들기").accessibilityLabel("만들기")
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                .disabled(isNameEmpty || isSaving)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
        }
        .onAppear { isNameFocused = true }
        .onChange(of: name) { errorMessage = nil }
    }

    private func save() {
        guard !isNameEmpty, !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await create(name)
                dismiss()
            } catch PhotoRepositoryError.folderNameTaken {
                showError("이미 있는 폴더예요")
            } catch {
                showError("폴더를 만들지 못했어요. 다시 시도해 주세요")
            }
        }
    }

    private func showError(_ message: String) {
        errorMessage = message
        isNameFocused = true
        // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
        AccessibilityNotification.Announcement(message).post()
    }
}
