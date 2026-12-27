import SwiftUI

/// 고른 사진을 한꺼번에 바꾼 뒤 탭 아래에 잠깐 나오는 되돌리기 알림. 사진을 한꺼번에 바꾸는 탭마다 둔다.
struct BatchUndoNotice: View {
    let editor: PhotoEditor
    var isHidden = false

    var body: some View {
        VStack(spacing: 0) {
            if let change = editor.batchChanges.last, !isHidden {
                UndoNotice(
                    editor: editor, id: change.id, kind: change.noticeKind, message: change.summary,
                    prompt: change.undoPrompt(in: editor)
                ) { editor.expireBatchChange(change.id) }
                // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 주고, 처음부터 다시 센다.
                .id(change.id)
            }
        }
    }
}

extension BatchChange {
    var noticeKind: NoticeLifetime.Kind {
        switch action {
        case .batch(let action): .batch(action)
        case .edit: .edit
        }
    }

    /// 되돌리기 확인 창에 보일 것과 되돌리는 일.
    @MainActor
    func undoPrompt(in editor: PhotoEditor) -> UndoPrompt {
        UndoPrompt(
            title: undoTitle, detail: undoDetail, count: count,
            laterChange: laterChange, fileName: { fileNames[$0] }
        ) { try await editor.undo(self) }
    }
}
