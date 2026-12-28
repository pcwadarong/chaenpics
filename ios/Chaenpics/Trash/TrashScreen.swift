import SwiftUI

/// 버린 폴더 칸과 낱장 사진, 남은 날. 골라서 복구하거나 바로 완전히 지운다.
/// 폴더째 버린 것은 폴더 홈의 카드 모양으로 한 칸에 두고, 그 안의 사진은 낱장 그리드에 넣지 않는다(`TrashContents`).
struct TrashScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @State private var loader: Loader<TrashContents>
    /// 고르는 중이 아니면 nil이다.
    @State private var selection: PhotoSelection?
    /// 고르는 중에 고른 폴더 칸.
    @State private var selectedFolderIds: Set<Folder.ID> = []
    @State private var openedFolderId: Folder.ID?
    @State private var restoreForm: BatchForm?
    @State private var restoreQuestion: TrashRestoreQuestion?
    @State private var purgeForm: PurgeForm?
    /// 비우기를 확인받은 칸. 지운 뒤에 기억해 두면 사진이 다 지워진 칸을 다음 읽기 뒤에 뺀다(`TrashFolderClearer`).
    @State private var purgingFolders: [TrashFolderCell] = []
    @State private var emptyPurge: EmptyTrashFolderPurge?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        self.editor = editor
        _loader = State(initialValue: Loader(editor: editor) {
            try await TrashContents.load(from: repository, editor: editor)
        })
    }

    var body: some View {
        let trash = loader.value
        let cells = trash?.sections.flatMap(\.cells) ?? []
        let selected = selection?.selected(in: cells)
        let folders = trash?.folders.filter { selectedFolderIds.contains($0.id) } ?? []
        let isPurging = purgeForm?.isSaving == true

        VStack(spacing: 0) {
            // 비었으면 "휴지통이 비어 있어요"가 장 수를 말하고, 고를 것이 없어 선택 버튼도 두지 않는다.
            SubScreen(title: "휴지통", meta: trash?.meta) {
                if selection != nil || trash?.isEmpty == false {
                    SelectToggle(selection: $selection)
                        .disabled(isPurging || selection == nil && trash == nil)
                }
            } content: {
                LoadableView(loader: loader, failureMessage: "휴지통을 불러오지 못했어요", content: content)
                    .disabled(isPurging)
            }
            // 비운 뒤에 다시 읽지 못하면 이미 지운 사진이 목록에 남는다.
            if loader.isReloadFailed {
                SaveNotice(
                    message: "휴지통을 다시 불러오지 못해서, 이미 복구했거나 지운 사진이 보일 수 있어요",
                    buttonTitle: loader.isLoading ? "불러오는 중" : "다시 시도",
                    action: { Task { await loader.retry() } }
                )
            } else if !editor.trashFolderClearer.unclearedIds.isEmpty {
                SaveNotice(
                    message: "다 지운 폴더 \(editor.trashFolderClearer.unclearedIds.count.countText)개를 휴지통에서 빼지 못했어요",
                    buttonTitle: loader.isLoading ? "불러오는 중" : "다시 시도",
                    action: reload
                )
            }
            if let trash, let selected {
                TrashActionBar(
                    summary: Self.summary(folders: folders, photos: selected.photos),
                    isEmpty: selected.cells.isEmpty && folders.isEmpty,
                    isPurging: isPurging,
                    selectAll: {
                        selection?.selectAll(trash.selectableCells)
                        selectedFolderIds = trash.selectableFolderIds
                    },
                    restore: { restore(folders: folders, photos: selected.photos) },
                    purge: { purge(folders: folders, photos: selected.photos, in: trash) }
                )
            }
        }
        // 지우는 중이라고 거절됐거나 비웠으면 목록의 상태가 예전 것이다.
        .sheet(item: $restoreForm, onDismiss: reload) { form in
            BatchSheet(form: form) { selection = nil }
        }
        .purgeAlert($purgeForm, purged: {
            EmptiedTrashFolders().add(purgingFolders)
            selection = nil
        }, closed: {
            purgingFolders = []
            reload()
        })
        .trashFolderDialogs(
            restoring: $restoreQuestion, restore: { question in
                editor.folderRestorer.restore(question.cells)
                if !question.loosePhotos.isEmpty {
                    editor.batchSender.send(BatchForm(target: BatchTarget(action: .restore, photos: question.loosePhotos), editor: editor))
                }
                selection = nil
            },
            clearing: $emptyPurge, clear: { purge in
                EmptiedTrashFolders().add(purge.cells)
                selection = nil
                reload()
            }
        )
        .navigationDestination(item: $openedFolderId) { id in
            TrashFolderScreen(folderId: id, loader: loader, repository: repository, editor: editor)
        }
        // 지우는 동안 알림창이 없어, 화면을 떠나면 잠겨서 남은 사진의 이유를 보지 못한다.
        // 뒤로 버튼을 숨겨도 맨 처음 화면의 `SwipeBackEnabler`가 쓸기를 허용해서 쓸기는 따로 막는다.
        .navigationBarBackButtonHidden(isPurging)
        .background(SwipeBackBlocker(isBlocked: isPurging))
        // 이 화면에 있는 동안 되돌리기로 다시 들어온 사진은 새로 읽어야 보인다.
        .onChange(of: loader.savedEditCount) { reload() }
        // 보인 뒤에 다 지운 칸을 뺀다. 빼면 `FolderDeleter`가 알려 다시 읽는다.
        .onChange(of: trash?.readAt, initial: true) { if let trash { editor.trashFolderClearer.clear(in: trash) } }
        .onChange(of: selection == nil) { if selection == nil { selectedFolderIds = [] } }
        // 다시 읽어 사라진 칸은 고른 것에서도 뺀다.
        .onChange(of: trash?.folders.map(\.id)) { selectedFolderIds.formIntersection(trash?.selectableFolderIds ?? []) }
        .selectsPhotos($selection, in: cells)
    }

    private func reload() { Task { await loader.load() } }

    /// 낱장만 고르면 지금처럼 장 수를 보여주는 시트로 확인한다. 칸이 섞이면 칸 안의 것까지 알림창 하나로 묻는다.
    private func restore(folders: [TrashFolderCell], photos: [Photo]) {
        if folders.isEmpty {
            restoreForm = BatchForm(target: BatchTarget(action: .restore, photos: photos), editor: editor)
        } else {
            restoreQuestion = TrashRestoreQuestion(cells: folders, loosePhotos: photos)
        }
    }

    /// 칸을 비우면 그 안의 사진을 휴지통 비우기와 같은 확인, 같은 24시간 기다림으로 지운다. 사진이 없는 칸만 고르면 바로 뺀다.
    /// 사진 든 칸과 빈 칸이 섞이면 빈 칸은 확인하자마자 빠지므로, 장 수를 묻는 알림창에 빈 폴더 수도 함께 적는다.
    private func purge(folders: [TrashFolderCell], photos: [Photo], in trash: TrashContents) {
        let photoIds = Set(photos.map(\.id))
        let target = PurgeTarget(photos: trash.photos.filter { photoIds.contains($0.id) } + folders.flatMap(\.photos))
        if target.photos.isEmpty {
            emptyPurge = EmptyTrashFolderPurge(cells: folders)
            return
        }
        purgingFolders = folders
        purgeForm = PurgeForm(target: target, editor: editor, emptyFolderCount: folders.count { $0.photos.isEmpty })
    }

    @ViewBuilder
    private func content(_ trash: TrashContents) -> some View {
        if trash.isEmpty {
            MessageText("휴지통이 비어 있어요")
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if !trash.folders.isEmpty { folderRow(trash) }
                PhotoGrid(
                    sections: trash.sections,
                    repository: repository,
                    editCount: loader.appliedEditCount,
                    // 여기서 할 일은 복구와 비우기뿐이라, 사진을 누르면 바로 고르기 시작한다.
                    actions: .init(
                        open: { selection = .selecting(PhotoGridCell(photo: $0), in: nil) },
                        toggleStack: { _ in }
                    ),
                    selection: $selection
                )
            }
        }
    }

    /// 폴더 화면의 하위 폴더 줄과 같다. 고르는 중이 아니면 누른 칸을 열고, 고르는 중이면 고른다.
    private func folderRow(_ trash: TrashContents) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(trash.folders) { cell in
                    let isSelected = selectedFolderIds.contains(cell.id)
                    let status = cell.status(at: trash.readAt)
                    Button {
                        if selection == nil {
                            openedFolderId = cell.id
                        } else {
                            selectedFolderIds.formSymmetricDifference([cell.id])
                        }
                    } label: {
                        FolderCardView(card: cell.card, repository: repository, note: status.title, isSelected: isSelected)
                    }
                    .buttonStyle(.plain)
                    // 지우는 중인 사진이 든 칸은 복구가 거절되어 고르지 못하게 한다. 열어 볼 수는 있다.
                    .disabled(selection != nil && !cell.isRestorable)
                    .accessibilityLabel("\(cell.folder.name), \(cell.card.meta), \(status.title)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .containerRelativeFrame(.horizontal, count: 5, span: dynamicTypeSize.isAccessibilitySize ? 4 : 2, spacing: 12)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .padding(.bottom, 12)
    }

    /// "폴더 1개, 3장 선택 · 18.4MB". 폴더를 고르지 않았으면 낱장 고르기와 같은 글이다.
    static func summary(folders: [TrashFolderCell], photos: [Photo]) -> String {
        let all = photos + folders.flatMap { $0.photos.map(\.photo) }
        let counts = folders.isEmpty ? all.count.photoCountText : "폴더 \(folders.count.countText)개, \(all.count.photoCountText)"
        let bytes = all.reduce(0) { $0 + $1.bytes }
        return all.isEmpty ? "\(counts) 선택" : "\(counts) 선택 · \(bytes.byteText)"
    }
}

private extension TrashContents {
    /// 칸에 든 사진도 한 번씩 센다.
    var meta: String? {
        isEmpty ? nil : "\(photos.count.photoCountText) · \(totalBytes.byteText)"
    }
}
