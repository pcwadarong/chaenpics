import SwiftUI

/// 폴더 이름을 적는 시트. 새 폴더와 이름 바꾸기가 같이 쓴다.
struct NewFolderSheet: View {
    let title: String
    let create: (_ name: String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: NewFolderForm

    init(title: String = "새 폴더", form: NewFolderForm = NewFolderForm(), create: @escaping (_ name: String) async throws -> Void) {
        self.title = title
        self.create = create
        _form = State(initialValue: form)
    }

    var body: some View {
        // 저장 중에 닫으면 실패를 알릴 곳이 없고, 다시 연 시트가 앞 저장 때문에 닫힌다.
        SheetScaffold(title: title, isCloseDisabled: form.isSaving, height: .half) {
            NewFolderField(form: form, focusesOnAppear: true, create: create) { dismiss() }
        }
    }
}
