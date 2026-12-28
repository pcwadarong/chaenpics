import SwiftUI

/// 버린 사진과 남은 날. 골라서 복구하거나 바로 완전히 지운다.
struct TrashScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @State private var loader: Loader<TrashContents>
    /// 고르는 중이 아니면 nil이다.
    @State private var selection: PhotoSelection?
    @State private var restoreForm: BatchForm?
    @State private var purgeForm: PurgeForm?

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        self.editor = editor
        _loader = State(initialValue: Loader(editor: editor) {
            let photos = try await repository.trashedPhotos()
            // 비우기를 요청한 지 24시간이 지난 사진은 여기서 지워 달라고 다시 보낸다. 보냈으면 지운 뒤의 휴지통을 다시 읽는다.
            guard await editor.finishDuePurges(in: photos) else { return TrashContents(photos: photos, readAt: .now) }
            return TrashContents(photos: try await repository.trashedPhotos(), readAt: .now)
        })
    }

    var body: some View {
        let trash = loader.value
        let cells = trash?.sections.flatMap(\.cells) ?? []
        let selected = selection?.selected(in: cells)
        let isPurging = purgeForm?.isSaving == true

        VStack(spacing: 0) {
            // 비었으면 "휴지통이 비어 있어요"가 장 수를 말하고, 고를 것이 없어 선택 버튼도 두지 않는다.
            SubScreen(title: "휴지통", meta: trash?.meta) {
                if selection != nil || trash?.photos.isEmpty != true {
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
            }
            if let trash, let selected {
                TrashSelectionBar(
                    selected: selected,
                    isPurging: isPurging,
                    selectAll: { selection?.selectAll(trash.selectableCells) },
                    restore: { restoreForm = BatchForm(target: BatchTarget(action: .restore, photos: selected.photos), editor: editor) },
                    purge: {
                        let photoIds = Set(selected.photos.map(\.id))
                        let target = PurgeTarget(photos: trash.photos.filter { photoIds.contains($0.id) })
                        purgeForm = PurgeForm(target: target, editor: editor)
                    }
                )
            }
        }
        // 지우는 중이라고 거절됐거나 비웠으면 목록의 상태가 예전 것이다.
        .sheet(item: $restoreForm, onDismiss: reload) { form in
            BatchSheet(form: form) { selection = nil }
        }
        .purgeAlert($purgeForm, purged: { selection = nil }, closed: reload)
        // 지우는 동안 알림창이 없어, 화면을 떠나면 잠겨서 남은 사진의 이유를 보지 못한다.
        // 뒤로 버튼을 숨겨도 맨 처음 화면의 `SwipeBackEnabler`가 쓸기를 허용해서 쓸기는 따로 막는다.
        .navigationBarBackButtonHidden(isPurging)
        .background(SwipeBackBlocker(isBlocked: isPurging))
        // 이 화면에 있는 동안 되돌리기로 다시 들어온 사진은 새로 읽어야 보인다.
        .onChange(of: loader.savedEditCount) { reload() }
        .selectsPhotos($selection, in: cells)
    }

    private func reload() { Task { await loader.load() } }

    @ViewBuilder
    private func content(_ trash: TrashContents) -> some View {
        if trash.photos.isEmpty {
            MessageText("휴지통이 비어 있어요")
        } else {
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

private struct TrashSelectionBar: View {
    let selected: SelectedCells
    /// 알림창이 닫힌 뒤 지우는 동안. 같은 사진을 또 고르거나 비우지 않게 막는다.
    let isPurging: Bool
    let selectAll: () -> Void
    let restore: () -> Void
    let purge: () -> Void

    var body: some View {
        let isEmpty = selected.cells.isEmpty

        VStack(alignment: .leading, spacing: 10) {
            Text(selected.summary)
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.white)
            HStack(spacing: 6) {
                SelectionBarButton(title: "모두 선택", action: selectAll)
                SelectionBarButton(title: "복구", spokenTitle: "고른 사진 복구", prominence: .accentOnInk, action: restore)
                    .disabled(isEmpty)
                SelectionBarButton(
                    title: isPurging ? "지우는 중" : "비우기", spokenTitle: isPurging ? nil : "고른 사진 비우기",
                    prominence: .destructive, action: purge
                )
                .disabled(isEmpty)
            }
            .disabled(isPurging)
        }
        .selectionBarStyle()
    }
}

private extension TrashContents {
    var meta: String? {
        photos.isEmpty ? nil : "\(photos.count.photoCountText) · \(totalBytes.byteText)"
    }
}
