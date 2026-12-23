import SwiftUI

/// 비슷한 사진 묶음을 바꾼 뒤 탭 아래에 나오는 알림. 저장하지 못했으면 그 이유와 다시 보내기, 저장했으면 되돌리기다.
/// 묶음 바꾸기는 장 수를 묻지 않고 바로 해서 시트가 없다. 실패는 여기서만 알린다.
struct SimilarNotices: View {
    let editor: PhotoEditor
    /// 고르는 동안에는 되돌리기를 숨긴다. 저장하지 못한 알림은 고르는 중에도 보인다.
    var isSelecting = false

    @State private var undone: SimilarChange?

    @ViewBuilder
    private func failure(_ failed: FailedSimilarEdit) -> some View {
        if failed.canRetry {
            SaveNotice(
                message: failed.message, buttonTitle: editor.isSavingSimilar ? "보내는 중" : "다시 시도",
                action: { editor.retrySimilar() }, close: { editor.dismissFailedSimilar() }
            )
            .id(failed.id)
        } else {
            SaveNotice(message: failed.message, buttonTitle: "닫기", action: { editor.dismissFailedSimilar() })
                .id(failed.id)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let failed = editor.failedSimilar {
                failure(failed)
            } else if let change = editor.similarChanges.last, !isSelecting {
                SaveNotice(
                    message: change.summary, buttonTitle: "되돌리기",
                    action: { undone = change }, close: editor.dismissSimilarChanges
                )
                // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 준다.
                .id(change.id)
            }
        }
        .sheet(item: $undone) { change in
            UndoSheet(
                title: change.undoTitle, detail: change.undoDetail, count: change.photoCount,
                laterChange: SimilarChange.laterChange, fileName: { _ in nil }
            ) {
                try await editor.undo(change)
            }
        }
    }
}

extension SimilarChange: Identifiable {}

extension SimilarChange {
    /// 되돌리기 시트의 장 수. 직접 묶기만 고른 사진 수이고, 나머지는 묶음 하나를 바꾼 것이라 한 번으로 센다.
    var photoCount: Int {
        if case .group(let photoIds, _) = edit { photoIds.count } else { 1 }
    }
}
