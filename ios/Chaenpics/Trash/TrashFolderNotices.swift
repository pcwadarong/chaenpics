import SwiftUI

/// 폴더 칸 복구의 알림. 보내지 못한 것은 닫을 때까지, 되돌리기는 잠깐, 늦어지면 "복구하는 중"을 같은 자리에 둔다.
struct TrashFolderNotices: View {
    let editor: PhotoEditor
    /// 사진을 고르는 동안. 되돌리기와 복구하는 중은 가리고, 보내지 못한 것은 남긴다(`FolderDeleteNotices`와 같다).
    var isHidden = false

    var body: some View {
        let restorer = editor.folderRestorer
        VStack(spacing: 0) {
            ForEach(restorer.failures) { failure in
                failureNotice(failure, in: restorer)
            }
            if !isHidden {
                // 여러 칸을 한 번에 복구했으면 알림 하나로 모두 알리고 모두 되돌린다. 칸이 하나씩 끝날 때마다 글이 늘어난다.
                let batch = restorer.latestBatch
                if let batchId = batch.first?.batchId {
                    UndoNotice(
                        editor: editor, id: batchId, kind: .folderRestore, message: batch.summary, prompt: batch.undoPrompt(in: restorer)
                    ) { restorer.expire(batch: batchId) }
                    .id(batchId)
                }
                if restorer.isSlow, let request = restorer.waiting.first {
                    SaveNotice(working: "\(request.cell.folder.name) 폴더 복구하는 중")
                }
            }
        }
    }

    @ViewBuilder
    private func failureNotice(_ failure: TrashFolderRestorer.Failure, in restorer: TrashFolderRestorer) -> some View {
        switch failure.reason {
        case .unknown:
            // 같은 변경 id로 다시 보내 서버가 복구했는지 답하게 한다. 이미 복구됐으면 두 번 복구하지 않는다.
            SaveNotice(
                message: failure.message, buttonTitle: "다시 복구", action: { restorer.retry(failure) }, close: { restorer.close(failure) }
            )
        case .other:
            SaveNotice(
                message: failure.message, buttonTitle: "다시 시도", action: { restorer.retry(failure) }, close: { restorer.close(failure) }
            )
        case .countsChanged, .gone, .purging:
            SaveNotice(message: failure.message, buttonTitle: "닫기", action: { restorer.close(failure) })
        }
    }
}
