import SwiftUI

/// 고른 사진을 한꺼번에 바꾼 뒤 탭 아래에 나오는 되돌리기 알림과 확인 시트. 사진을 한꺼번에 바꾸는 탭마다 둔다.
struct BatchUndoNotice: View {
    let editor: PhotoEditor
    var isHidden = false

    @State private var undoneBatch: BatchChange?

    var body: some View {
        VStack(spacing: 0) {
            if let change = editor.batchChanges.last, !isHidden {
                SaveNotice(
                    message: change.summary,
                    buttonTitle: "되돌리기",
                    action: { undoneBatch = change },
                    close: editor.dismissBatchChanges
                )
                // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 준다.
                .id(change.id)
            }
        }
        .sheet(item: $undoneBatch) { change in
            UndoSheet(
                title: change.undoTitle, detail: change.undoDetail, count: change.count,
                laterChange: change.laterChange, fileName: { change.fileNames[$0] }
            ) {
                try await editor.undo(change)
            }
        }
    }
}
