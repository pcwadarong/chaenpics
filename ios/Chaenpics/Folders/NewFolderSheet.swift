import SwiftUI

/// 폴더 이름을 적는 시트. 새 폴더와 이름 바꾸기가 같이 쓴다.
struct NewFolderSheet: View {
    let title: String
    /// 이름 칸 아래의 한 줄. 이름을 바꾸면 멈추는 것을 알린다(`Folder.renameNote`).
    let note: String?
    let create: (_ name: String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: NewFolderForm

    init(
        title: String = "새 폴더",
        note: String? = nil,
        form: NewFolderForm = NewFolderForm(),
        create: @escaping (_ name: String) async throws -> Void
    ) {
        self.title = title
        self.note = note
        self.create = create
        _form = State(initialValue: form)
    }

    var body: some View {
        // 저장 중에 닫으면 실패를 알릴 곳이 없고, 다시 연 시트가 앞 저장 때문에 닫힌다.
        SheetScaffold(title: title, isCloseDisabled: form.isSaving, height: .half) {
            VStack(alignment: .leading, spacing: 10) {
                NewFolderField(form: form, focusesOnAppear: true, create: create) { dismiss() }
                if let note {
                    Text(note)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.pencil)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
