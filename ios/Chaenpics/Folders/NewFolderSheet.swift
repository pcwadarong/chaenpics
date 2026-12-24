import SwiftUI

struct NewFolderSheet: View {
    let create: (_ name: String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form = NewFolderForm()

    var body: some View {
        // 저장 중에 닫으면 실패를 알릴 곳이 없고, 다시 연 시트가 앞 저장 때문에 닫힌다.
        SheetScaffold(title: "새 폴더", isCloseDisabled: form.isSaving, height: .half) {
            NewFolderField(form: form, focusesOnAppear: true, create: create) { dismiss() }
        }
    }
}
