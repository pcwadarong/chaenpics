import SwiftUI

struct DateUndoSheet: View {
    let change: DateChange
    let fileName: (Photo.ID) -> String?
    let store: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form = DateUndoForm()

    private var countText: String { change.photoIds.count.photoCountText }

    var body: some View {
        SheetScaffold(title: change.undoTitle, isCloseDisabled: form.isSaving) {
            Text(change.undoDetail)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
            if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
            Button {
                Task { if await form.undo(with: store, fileName: fileName) { dismiss() } }
            } label: {
                Text(form.isSaving ? "되돌리는 중" : change.photoIds.count == 1 ? "되돌리기" : "\(countText) 모두 되돌리기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canUndo)
        }
    }
}
