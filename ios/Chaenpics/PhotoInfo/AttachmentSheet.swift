import SwiftUI

/// 시트를 열 때의 사진이나 하루와 고칠 것. 뒤의 화면이 바뀌어도 여기에 저장한다.
struct AttachmentTarget<Item: PhotoAttachment>: Identifiable {
    let owner: AttachmentOwner
    /// 새로 쓰면 nil이다.
    let item: Item?
    /// 지금 같은 곳에 딸린 것 전부.
    let items: [Item]

    var id: String { "\(owner) \(item?.id ?? "")" }
}

struct MemoSheet: View {
    let target: AttachmentTarget<Memo>
    let editor: PhotoEditor
    let reload: () -> Void

    var body: some View {
        AttachmentSheet(
            target: target, reload: reload,
            store: { try await editor.saveMemo($0, of: target.owner, changeId: $1) },
            current: { try await editor.readMemos(of: target.owner) },
            fields: { (draft: Binding<MemoDraft>, isFocused) in
                // 시트가 달력을 가려서, 쓰는 동안에도 어느 날의 메모인지 보이게 한다.
                if case .day(let day) = target.owner {
                    Text(DayText.withWeekday(day))
                        .font(Theme.Fonts.meta())
                        .foregroundStyle(Theme.Colors.pencil)
                }
                OutlineTextField(label: "메모", text: draft.text, lines: 5...10)
                    .focused(isFocused)
            }
        )
    }
}

struct LinkSheet: View {
    let target: AttachmentTarget<PhotoLink>
    let editor: PhotoEditor
    let reload: () -> Void

    var body: some View {
        AttachmentSheet(
            target: target, reload: reload,
            store: { try await editor.saveLink($0, of: target.owner, changeId: $1) },
            current: { try await editor.readLinks(of: target.owner) },
            fields: { (draft: Binding<LinkDraft>, isFocused) in
                OutlineTextField(label: "주소", text: draft.address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused(isFocused)
                OutlineTextField(label: "라벨 (안 적으면 주소로 보여요)", text: draft.label)
            }
        )
    }
}

/// 메모와 링크 시트의 저장, 지우기, 쓰던 글이 있을 때의 닫기.
private struct AttachmentSheet<Draft: AttachmentDraft, Fields: View>: View {
    /// 쓰던 글을 버리게 되는 일.
    private enum Leaving {
        case close, remove

        var question: String {
            switch self {
            case .close: "저장하지 않은 글이 있어요. 닫으면 사라져요"
            case .remove: "저장하지 않은 글이 있어요. 지우기는 되돌릴 수 있지만 이 글은 사라져요"
            }
        }

        var title: String {
            switch self {
            case .close: "저장하지 않고 닫기"
            case .remove: "저장하지 않고 지우기"
            }
        }
    }

    let reload: () -> Void
    let store: AttachmentForm<Draft>.Store
    let fields: (Binding<Draft>, FocusState<Bool>.Binding) -> Fields

    @Environment(\.dismiss) private var dismiss
    @State private var form: AttachmentForm<Draft>
    @State private var leaving: Leaving?
    @FocusState private var isFocused: Bool

    private let title: String
    private var name: String { Draft.kind.name }

    init(
        target: AttachmentTarget<Draft.Item>, reload: @escaping () -> Void, store: @escaping AttachmentForm<Draft>.Store,
        current: @escaping AttachmentForm<Draft>.Current,
        @ViewBuilder fields: @escaping (Binding<Draft>, FocusState<Bool>.Binding) -> Fields
    ) {
        self.reload = reload
        self.store = store
        self.fields = fields
        title = "\(Draft.kind.name) \(target.item == nil ? "추가" : "고치기")"
        _form = State(initialValue: AttachmentForm(target.item, of: target.owner, among: target.items, current: current))
    }

    var body: some View {
        SheetScaffold(
            title: title, isCloseDisabled: form.isSaving,
            askBeforeClosing: form.hasUnsavedText ? { leaving = .close } : nil,
            height: .half
        ) {
            if let leaving { confirmation(leaving) } else { editing }
        }
        // 저장됐는지 모르는 채로 닫았으면 저장된 값을 다시 읽어 보여준다.
        .onDisappear { if form.isUncertain { reload() } }
    }

    @ViewBuilder
    private var editing: some View {
        fields($form.draft, $isFocused)
            .disabled(form.isSaving)
            .onAppear { isFocused = true }
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        Button {
            Task { if await form.save(with: store) { dismiss() } }
        } label: {
            Text(form.isSaving ? "저장하는 중" : "저장").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canSave)
        if form.itemId != nil {
            Button {
                if form.hasUnsavedText { leaving = .remove } else { remove() }
            } label: {
                Text("\(name) 지우기")
                    .foregroundStyle(Theme.Colors.red)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
            .disabled(!form.canRemove)
        }
    }

    /// 쓰던 글은 폼에 남아 있어 계속 쓰기를 누르면 그대로 나온다.
    @ViewBuilder
    private func confirmation(_ leaving: Leaving) -> some View {
        Text(leaving.question)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
        Button {
            self.leaving = nil
        } label: {
            Text("계속 쓰기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        Button {
            switch leaving {
            case .close: dismiss()
            case .remove:
                self.leaving = nil
                remove()
            }
        } label: {
            Text(leaving.title)
                .foregroundStyle(Theme.Colors.red)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
    }

    private func remove() {
        Task { if await form.remove(with: store) { dismiss() } }
    }
}
