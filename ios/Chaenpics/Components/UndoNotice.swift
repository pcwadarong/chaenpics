import SwiftUI

/// 되돌리기 확인 창에 보일 것과 되돌리는 일.
struct UndoPrompt {
    /// 막혔을 때 여는 시트의 제목. 한 장이면 확인 버튼의 글자로도 쓴다. "옮기기 되돌리기"
    let title: String
    /// 확인 창의 글. 장 수가 들어 있다. "사진 5장을 모두 원래 있던 폴더로 되돌려요"
    let detail: String
    /// 서버가 맞춰 보는 장 수(AGENTS.md 0번 6항).
    let count: Int
    /// 되돌리지 못하게 막은 사진에 무슨 일이 있었는지(`UndoForm`).
    let laterChange: String
    /// 폴더 때문에 막혔을 때(`folderChangedLater`) 그 폴더에 무슨 일이 있었는지. 없으면 "폴더가 바뀌어"로 말한다.
    var laterFolderChange: String?
    let fileName: (Photo.ID) -> String?
    let undo: () async throws -> Void

    /// "5장 모두 되돌리기". 한 장이나 장 수가 없는 것은 `fallback`이다.
    static func buttonTitle(count: Int, fallback: String) -> String {
        count < 2 ? fallback : "\(count.photoCountText) 모두 되돌리기"
    }

    var confirmTitle: String { Self.buttonTitle(count: count, fallback: title) }
}

/// 방금 바꾼 것을 잠깐 알리고 저절로 사라진다(`NoticeLifetime`). 되돌리기를 누르면 버튼 위에 작은 확인 창을 띄워 장 수를 확인받는다.
/// 되돌리기는 편집기(`PhotoEditor.runUndo`)가 돌리고, 되돌리지 못하면 `SaveNotices`가 닫을 때까지 이유를 남긴다.
/// 바뀐 것마다 상태를 새로 가지도록 부르는 쪽에서 `.id(change.id)`를 붙인다.
struct UndoNotice: View {
    let message: String
    let prompt: UndoPrompt
    /// 이 알림만 치운다. 그사이 새로 바꾼 것이 있으면 남겨야 한다(`PhotoEditor.expireBatchChange`).
    let expire: () -> Void
    /// 타이머가 새 알림으로 다시 세는 기준.
    let id: PhotoChange.ID
    /// 저절로 사라지지 않고 닫을 때까지 남는다(`NoticeLifetime.staysUntilClosed`).
    let stays: Bool

    let editor: PhotoEditor

    @State private var isConfirming = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    init(
        editor: PhotoEditor, id: PhotoChange.ID, kind: NoticeLifetime.Kind, message: String, prompt: UndoPrompt,
        expire: @escaping () -> Void
    ) {
        self.editor = editor
        self.id = id
        self.stays = NoticeLifetime.staysUntilClosed(kind)
        self.message = message
        self.prompt = prompt
        self.expire = expire
    }

    /// 이 알림이 가려졌다 다시 나와도 편집기가 들고 있어 그대로다.
    private var isUndoing: Bool { editor.undoingIds.contains(id) }

    var body: some View {
        SaveNotice(
            message: message,
            buttonTitle: isUndoing ? "되돌리는 중" : "되돌리기",
            buttonDialog: UndoConfirmation(
                isPresented: $isConfirming, detail: prompt.detail, buttonTitle: prompt.confirmTitle, confirm: run
            ),
            action: { isConfirming = true },
            // 저절로 사라지지 않을 때만 닫기를 둔다. 그 밖에는 기다리거나 아래로 쓸면 된다.
            close: stays || voiceOver || switchControl ? expire : nil
        )
        .disabled(isUndoing)
        // 확인하는 동안, 되돌리는 동안에는 세지 않는다. 되돌리지 못하면 그 결과는 `SaveNotices`가 따로 남긴다.
        .expires(id: id, isPaused: stays || isConfirming || isUndoing, dismiss: expire)
    }

    /// 뷰와 상관없이 끝까지 돈다. 알림이 가려지거나 바뀌어도 결과는 편집기에 남는다.
    private func run() {
        Task { [editor, id, prompt] in await editor.runUndo(id, prompt: prompt) }
    }
}

/// 알림에서 되돌리지 못한 것. `PhotoEditor.undoFailures`에 남는다.
@MainActor
struct UndoFailure: Identifiable {
    let id: PhotoChange.ID
    let prompt: UndoPrompt
    /// 실패한 이유와 다시 할 수 있는지. 막은 사진 이름이면 같은 상태로 시트를 연다.
    let form: UndoForm

    /// 알림 한 줄. 막은 사진의 이름은 길어 시트에서 본다.
    var message: String {
        form.listsPhotos ? "그 뒤에 바뀐 사진이 있어 되돌리지 않았어요" : form.errorMessage ?? "되돌리지 못했어요"
    }
}

/// 되돌리기 버튼에 붙는 iOS 확인 창. 짧은 글 한 줄과 버튼 하나이고, 바깥을 누르면 닫힌다.
private struct UndoConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let detail: String
    let buttonTitle: String
    let confirm: () -> Void

    func body(content: Content) -> some View {
        content.dialogs { anchor in
            anchor.confirmationDialog(detail, isPresented: $isPresented, titleVisibility: .hidden) {
                Button(buttonTitle, action: confirm)
            } message: {
                Text(detail)
            }
        }
    }
}
