import SwiftUI

/// 사진의 즐겨찾기와 태그를 저장하지 못했거나 알림에서 되돌리지 못했을 때 탭 아래에 나오는 알림. 닫을 때까지 남는다.
struct SaveNotices: View {
    let editor: PhotoEditor
    /// 막은 사진의 이름을 보여주는 시트.
    @State private var listed: UndoFailure?

    var body: some View {
        // 시트는 묶음 바깥에 한 번만 붙인다. ForEach나 Group에 붙이면 알림마다 같은 시트가 생긴다.
        VStack(spacing: 0) { notices }
            .sheet(item: $listed, onDismiss: {
                // 시트에서 다시 시도해 되돌렸으면 실패 알림도 치운다.
                for failure in editor.undoFailures where failure.form.didUndo { editor.dismissUndoFailure(failure.id) }
            }) { failure in
                UndoSheet(
                    title: failure.prompt.title, detail: failure.prompt.detail, count: failure.prompt.count, form: failure.form,
                    fileName: failure.prompt.fileName, store: failure.prompt.undo
                )
            }
    }

    @ViewBuilder
    private var notices: some View {
        // 되돌리기 알림은 고르기를 시작하거나 새 알림이 오면 가려진다. 그 결과는 여기서 닫을 때까지 남긴다.
        ForEach(editor.undoFailures) { failure in
            undoFailure(failure)
        }
        // 저장이 실패하기 전에 사진 정보를 떠났을 수 있어 어느 화면에서든 보이게 한다.
        if !editor.failedFavoriteIds.isEmpty {
            SaveNotice(
                message: "즐겨찾기 \(editor.failedFavoriteIds.count.photoCountText)을 저장하지 못했어요",
                buttonTitle: "다시 저장",
                action: editor.retryFavorites
            )
        }
        if !editor.purgingFavoriteIds.isEmpty {
            SaveNotice(
                message: "완전히 지우는 중인 사진이라 즐겨찾기를 바꿀 수 없어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgingNotice
            )
        }
        if !editor.purgedFavoriteIds.isEmpty {
            SaveNotice(
                message: "완전히 지운 사진 \(editor.purgedFavoriteIds.count.photoCountText)의 즐겨찾기는 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgedFavoriteNotice
            )
        }
        if !editor.failedTagPhotoIds.isEmpty {
            SaveNotice(
                message: "사진 \(editor.failedTagPhotoIds.count.photoCountText)의 태그를 저장하지 못했어요",
                buttonTitle: "다시 저장",
                action: editor.retryTags
            )
        }
        if !editor.purgingTagPhotoIds.isEmpty {
            SaveNotice(
                message: "완전히 지우는 중인 사진이라 태그를 바꿀 수 없어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgingTagNotice
            )
        }
        if !editor.purgedTagPhotoIds.isEmpty {
            SaveNotice(
                message: "완전히 지운 사진 \(editor.purgedTagPhotoIds.count.photoCountText)의 태그는 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissPurgedTagNotice
            )
        }
        if !editor.missingTagPhotoIds.isEmpty {
            SaveNotice(
                message: "고른 태그가 없어져서 사진 \(editor.missingTagPhotoIds.count.photoCountText)에 저장하지 않았어요",
                buttonTitle: "닫기",
                action: editor.dismissMissingTagNotice
            )
        }
    }

    @ViewBuilder
    private func undoFailure(_ failure: UndoFailure) -> some View {
        let close = { editor.dismissUndoFailure(failure.id) }
        if failure.form.listsPhotos {
            SaveNotice(message: failure.message, buttonTitle: "보기", action: { listed = failure }, close: close)
        } else if failure.form.canUndo {
            let isUndoing = editor.undoingIds.contains(failure.id)
            SaveNotice(
                message: failure.message, buttonTitle: isUndoing ? "되돌리는 중" : "다시 시도",
                action: { Task { await editor.runUndo(failure.id, prompt: failure.prompt) } }, close: close
            )
            .disabled(isUndoing)
        } else {
            SaveNotice(message: failure.message, buttonTitle: "닫기", action: close)
        }
    }
}
