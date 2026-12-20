import SwiftUI

struct RollUndoSheet: View {
    let change: RollDateChange
    let fileName: (Photo.ID) -> String?
    let store: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form = RollUndoForm()

    private var countText: String { change.photoIds.count.photoCountText }

    var body: some View {
        SheetScaffold(title: "롤 날짜 되돌리기", isCloseDisabled: form.isSaving) {
            Text("롤 \(change.rollNo)의 사진 \(countText)을 모두 \(change.dayText)로 바꾸기 전의 날짜로 되돌려요")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
            if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
            Button {
                Task { if await form.undo(with: store, fileName: fileName) { dismiss() } }
            } label: {
                Text(form.isSaving ? "되돌리는 중" : "\(countText) 모두 되돌리기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canUndo)
        }
    }
}
