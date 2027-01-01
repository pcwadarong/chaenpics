import SwiftUI

/// 휴지통과 폴더 칸 화면 아래의 막대. 고른 것(또는 칸 전체)을 복구하거나 비운다.
struct TrashActionBar: View {
    let summary: String
    /// 고른 것이 없으면 복구와 비우기를 끈다.
    let isEmpty: Bool
    /// 알림창이 닫힌 뒤 지우는 동안. 같은 사진을 또 고르거나 비우지 않게 막는다.
    let isPurging: Bool
    /// 고르는 중이 아니면 nil이라 "모두 선택"을 두지 않는다.
    var selectAll: (() -> Void)?
    var restoreSpokenTitle = "고른 사진 복구"
    var purgeSpokenTitle = "고른 사진 비우기"
    let restore: () -> Void
    let purge: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(summary)
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.onInk)
            HStack(spacing: 6) {
                if let selectAll {
                    SelectionBarButton(title: "모두 선택", action: selectAll)
                }
                SelectionBarButton(title: "복구", spokenTitle: restoreSpokenTitle, prominence: .accentOnInk, action: restore)
                    .disabled(isEmpty)
                SelectionBarButton(
                    title: isPurging ? "지우는 중" : "비우기", spokenTitle: isPurging ? nil : purgeSpokenTitle,
                    prominence: .destructive, action: purge
                )
                .disabled(isEmpty)
            }
            .disabled(isPurging)
        }
        .selectionBarStyle()
    }
}

/// 폴더 칸이 든 복구를 묻는 알림창의 글. 칸 안의 하위 폴더와 사진도 함께 돌아온다.
struct TrashRestoreQuestion: Identifiable {
    let cells: [TrashFolderCell]
    /// 칸에 들지 않은 사진. 칸과 함께 고른 것이다.
    let loosePhotos: [Photo]
    let id = UUID()

    var title: String {
        let photoCount = loosePhotos.count + cells.reduce(0) { $0 + $1.photos.count }
        if cells.count == 1, loosePhotos.isEmpty { return "\(cells[0].folder.name) 폴더를 복구할까요?" }
        let folders = "폴더 \(cells.count.countText)개"
        return photoCount == 0 ? "\(folders)를 복구할까요?" : "\(folders)와 사진 \(photoCount.photoCountText)을 복구할까요?"
    }

    /// 한 칸만 복구할 때 안에 든 것을 센다. 여러 칸이면 제목의 수로 충분하다.
    var message: String? {
        guard cells.count == 1, loosePhotos.isEmpty else { return nil }
        let cell = cells[0]
        let parts = [
            cell.subfolderCount == 0 ? nil : "하위 폴더 \(cell.subfolderCount.countText)개",
            cell.photos.isEmpty ? nil : "사진 \(cell.photos.count.photoCountText)",
        ].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: "와 ") + "도 함께 복구해요"
    }
}

/// 사진 없이 빈 폴더만 남은 칸을 비우기. 지울 사진이 없어 기다리지 않고 바로 휴지통에서 뺀다.
struct EmptyTrashFolderPurge: Identifiable {
    let cells: [TrashFolderCell]
    let id = UUID()

    var title: String {
        cells.count == 1 ? "\(cells[0].folder.name) 폴더를 완전히 지울까요?" : "빈 폴더 \(cells.count.countText)개를 완전히 지울까요?"
    }

    static let message = "되돌릴 수 없어요"
}

extension View {
    /// 폴더 칸 복구와 빈 칸 비우기를 묻는 알림창. 확인하면 `restore`, `clear`를 부른다.
    func trashFolderDialogs(
        restoring: Binding<TrashRestoreQuestion?>, restore: @escaping (TrashRestoreQuestion) -> Void,
        clearing: Binding<EmptyTrashFolderPurge?>, clear: @escaping (EmptyTrashFolderPurge) -> Void
    ) -> some View {
        modifier(TrashFolderDialogs(restoring: restoring, clearing: clearing, restore: restore, clear: clear))
    }
}

private struct TrashFolderDialogs: ViewModifier {
    @Binding var restoring: TrashRestoreQuestion?
    @Binding var clearing: EmptyTrashFolderPurge?
    let restore: (TrashRestoreQuestion) -> Void
    let clear: (EmptyTrashFolderPurge) -> Void

    func body(content: Content) -> some View {
        content.dialogs { anchor in
            anchor
                .alert(
                    restoring?.title ?? "",
                    isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } }),
                    presenting: restoring
                ) { question in
                    Button("복구", action: { restore(question) })
                    Button("취소", role: .cancel) {}
                } message: { question in
                    if let message = question.message { Text(message) }
                }
                .background {
                    Color.clear.alert(
                        clearing?.title ?? "",
                        isPresented: Binding(get: { clearing != nil }, set: { if !$0 { clearing = nil } }),
                        presenting: clearing
                    ) { purge in
                        Button(PurgeAlert.purgeTitle, role: .destructive, action: { clear(purge) })
                        Button("취소", role: .cancel) {}
                    } message: { _ in
                        Text(EmptyTrashFolderPurge.message)
                    }
                }
        }
    }
}
