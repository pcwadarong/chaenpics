import SwiftUI

/// 휴지통의 폴더 칸 하나. 안의 사진을 보고, 칸째 복구하거나 비운다. 사진을 골라 낱장으로 복구하거나 비울 수도 있다.
/// 휴지통 화면과 같은 값(`loader`)을 읽어, 여기서 바꾼 것이 돌아가도 맞다.
struct TrashFolderScreen: View {
    let folderId: Folder.ID
    let loader: Loader<TrashContents>
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @State private var selection: PhotoSelection?
    @State private var restoreForm: BatchForm?
    @State private var restoreQuestion: TrashRestoreQuestion?
    @State private var purgeForm: PurgeForm?
    /// 칸째 비우기를 확인받았다. 지운 뒤에 칸을 기억해 사진이 다 지워지면 휴지통에서 뺀다.
    @State private var isPurgingFolder = false
    @State private var emptyPurge: EmptyTrashFolderPurge?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let cell = loader.value?.folder(folderId)
        let readAt = loader.value?.readAt ?? .now
        let sections = cell.map { TrashContents.sections(of: $0.photos, at: readAt) } ?? []
        let cells = sections.flatMap(\.cells)
        let selected = selection?.selected(in: cells)
        let isPurging = purgeForm?.isSaving == true

        VStack(spacing: 0) {
            SubScreen(title: cell?.folder.name ?? "폴더", meta: cell.map { "\($0.card.meta) · \($0.status(at: readAt).title)" }) {
                if selection != nil || cell?.photos.isEmpty == false {
                    SelectToggle(selection: $selection)
                        .disabled(isPurging)
                }
            } content: {
                if let cell {
                    if cell.photos.isEmpty {
                        // 빈 하위 폴더만 남은 칸. 복구하면 폴더 모양이 돌아온다.
                        MessageText(cell.subfolderCount == 0 ? "사진이 없는 폴더예요" : "사진 없이 하위 폴더만 있어요")
                    } else {
                        PhotoGrid(
                            sections: sections,
                            repository: repository,
                            editCount: loader.appliedEditCount,
                            actions: .init(
                                open: { selection = .selecting(PhotoGridCell(photo: $0), in: nil) },
                                toggleStack: { _ in }
                            ),
                            selection: $selection
                        )
                        .disabled(isPurging)
                    }
                }
            }
            if let cell {
                if let selected {
                    TrashActionBar(
                        summary: selected.summary,
                        isEmpty: selected.cells.isEmpty,
                        isPurging: isPurging,
                        selectAll: {
                            // 지우는 중인 사진이 섞이면 복구가 전부 거절된다. 휴지통 화면의 "모두 선택"과 같다.
                            let purgingIds = Set(cell.photos.filter(\.isPurging).map(\.id))
                            selection?.selectAll(cells.filter { !purgingIds.contains($0.photo.id) })
                        },
                        restore: {
                            restoreForm = BatchForm(target: BatchTarget(action: .restore, photos: selected.photos), editor: editor)
                        },
                        purge: {
                            let ids = Set(selected.photos.map(\.id))
                            purgeForm = PurgeForm(target: PurgeTarget(photos: cell.photos.filter { ids.contains($0.id) }), editor: editor)
                        }
                    )
                } else {
                    TrashActionBar(
                        summary: cell.card.meta,
                        isEmpty: false,
                        isPurging: isPurging,
                        restoreSpokenTitle: "\(cell.folder.name) 폴더 복구",
                        purgeSpokenTitle: "\(cell.folder.name) 폴더 비우기",
                        restore: { restoreQuestion = TrashRestoreQuestion(cells: [cell], loosePhotos: []) },
                        purge: { purge(cell) }
                    )
                    // 지우는 중인 사진이 있으면 서버가 복구를 거절한다. 비우기도 이미 하는 중이다.
                    .disabled(!cell.isRestorable)
                }
            }
        }
        .sheet(item: $restoreForm, onDismiss: reload) { form in
            BatchSheet(form: form) { selection = nil }
        }
        .purgeAlert($purgeForm, purged: {
            if isPurgingFolder, let cell { EmptiedTrashFolders().add([cell]) }
            selection = nil
        }, closed: {
            isPurgingFolder = false
            reload()
        })
        .trashFolderDialogs(
            restoring: $restoreQuestion, restore: { question in
                editor.folderRestorer.restore(question.cells)
                dismiss()
            },
            clearing: $emptyPurge, clear: { purge in
                EmptiedTrashFolders().add(purge.cells)
                reload()
            }
        )
        .navigationBarBackButtonHidden(isPurging)
        .background(SwipeBackBlocker(isBlocked: isPurging))
        // 칸이 휴지통에서 나갔으면(복구, 비운 뒤 빼기, 다른 기기) 볼 것이 없어 돌아간다.
        // 휴지통 화면 위에 열려 있어도 이 화면에서 다시 읽은 목록으로 뺀다. 같은 칸은 한 번만 보낸다.
        .onChange(of: loader.value?.readAt) { if let trash = loader.value { editor.trashFolderClearer.clear(in: trash) } }
        .onChange(of: loader.value != nil && cell == nil) { _, isGone in if isGone { dismiss() } }
        // 칸 전체의 복구와 비우기 막대가 늘 아래에 있어 하단 탭 자리를 쓴다.
        .selectsPhotos($selection, in: cells, showsBar: true)
    }

    private func reload() { Task { await loader.load() } }

    private func purge(_ cell: TrashFolderCell) {
        guard !cell.photos.isEmpty else {
            emptyPurge = EmptyTrashFolderPurge(cells: [cell])
            return
        }
        isPurgingFolder = true
        purgeForm = PurgeForm(target: PurgeTarget(photos: cell.photos), editor: editor)
    }
}
