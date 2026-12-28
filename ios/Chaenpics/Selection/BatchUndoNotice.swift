import SwiftUI

/// 고른 사진을 한꺼번에 바꾼 뒤 탭 아래에 잠깐 나오는 되돌리기 알림. 사진을 한꺼번에 바꾸는 탭마다 둔다.
/// 뒤에서 보내는 옮기기와 삭제(`BatchSender`)도 여기서 알린다. 늦어지면 "옮기는 중"이 같은 자리에 떴다가 되돌리기로 바뀌고,
/// 보내지 못하면 닫을 때까지 이유와 다시 시도가 남는다.
struct BatchUndoNotice: View {
    let editor: PhotoEditor
    /// 고르는 동안. 되돌리기와 "옮기는 중"은 가리고, 보내지 못한 것은 고르는 중에도 남긴다.
    var isHidden = false

    var body: some View {
        let sender = editor.batchSender
        VStack(spacing: 0) {
            ForEach(sender.failures) { sending in
                SaveNotice(
                    message: sending.failureMessage, buttonTitle: sender.canRetry(sending) ? "다시 시도" : "닫기",
                    action: { sender.canRetry(sending) ? sender.retry(sending) : sender.close(sending) },
                    close: sender.canRetry(sending) ? { sender.close(sending) } : nil
                )
            }
            if !isHidden {
                if let change = editor.batchChanges.last {
                    UndoNotice(
                        editor: editor, id: change.id, kind: change.noticeKind, message: change.summary,
                        prompt: change.undoPrompt(in: editor)
                    ) { editor.expireBatchChange(change.id) }
                    // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 주고, 처음부터 다시 센다.
                    .id(change.id)
                }
                if sender.isSlow, let sending = sender.waiting.first {
                    SaveNotice(working: sending.progressMessage)
                }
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
