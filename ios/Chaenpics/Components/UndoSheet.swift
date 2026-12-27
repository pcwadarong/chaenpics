import SwiftUI

/// 한꺼번에 바꾼 것을 장 수를 확인받고 되돌리는 시트.
struct UndoSheet: View {
    let title: String
    let detail: String
    let count: Int
    let fileName: (Photo.ID) -> String?
    let store: () async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: UndoForm

    init(
        title: String, detail: String, count: Int, laterChange: String,
        fileName: @escaping (Photo.ID) -> String?, store: @escaping () async throws -> Void
    ) {
        self.title = title
        self.detail = detail
        self.count = count
        self.fileName = fileName
        self.store = store
        _form = State(initialValue: UndoForm(laterChange: laterChange))
    }

    /// 알림의 확인 창에서 되돌리다 막혔을 때 그 결과(`form.errorMessage`)를 이어서 보여준다.
    init(
        title: String, detail: String, count: Int, form: UndoForm,
        fileName: @escaping (Photo.ID) -> String?, store: @escaping () async throws -> Void
    ) {
        self.title = title
        self.detail = detail
        self.count = count
        self.fileName = fileName
        self.store = store
        _form = State(initialValue: form)
    }

    var body: some View {
        SheetScaffold(title: title, isCloseDisabled: form.isSaving, height: .half) {
            Text(detail)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
        }
        // 반 높이에서 글이 넘쳐도 되돌리기 버튼이 스크롤 아래로 숨지 않게 시트 바닥에 붙인다.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
                Button {
                    Task { if await form.undo(with: store, fileName: fileName) { dismiss() } }
                } label: {
                    Text(form.isSaving ? "되돌리는 중" : UndoPrompt.buttonTitle(count: count, fallback: "되돌리기")).frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                .disabled(!form.canUndo)
            }
            .sheetBarStyle()
        }
    }
}
