import SwiftUI

/// 폴더 안. 위에 하위 폴더, 아래에 태그로 거를 수 있는 사진을 둔다.
struct FolderScreen: View {
    let folder: Folder
    let parents: [Folder]
    let repository: any PhotoRepository
    let editor: PhotoEditor
    let open: (FolderRoute) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: FolderDetailModel
    @State private var filter = PhotoFilter()
    @State private var expandedStackIds: Set<SimilarGroup.ID> = []
    @State private var isCreatingFolder = false
    /// 고르는 중이 아니면 nil이다.
    @State private var selection: PhotoSelection?
    @State private var batchForm: BatchForm?
    @State private var moveForm: MoveForm?
    @State private var tagForm: BatchTagForm?
    @State private var dateForm: BatchDateForm?
    @State private var isSavingOnePhoto = false

    init(
        folder: Folder,
        parents: [Folder],
        repository: any PhotoRepository,
        editor: PhotoEditor,
        open: @escaping (FolderRoute) -> Void
    ) {
        self.folder = folder
        self.parents = parents
        self.repository = repository
        self.editor = editor
        self.open = open
        _model = State(initialValue: FolderDetailModel(folderId: folder.id, repository: repository, editor: editor))
    }

    var body: some View {
        // 들어올 때 받은 폴더는 그 뒤에 바뀐 이름과 보관 여부를 모른다.
        let current = model.loader.value?.folder ?? folder
        let filter = filter.limited(to: model.loader.value?.tags ?? [])
        let grid = model.loader.value?.grid(filter: filter, expandedStackIds: expandedStackIds)
        let selected = selection?.selected(in: grid?.cells ?? [])

        VStack(spacing: 0) {
            screen(current, grid: grid, filter: filter)
            if let selected {
                SelectionBar(
                    selected: selected, isDisabled: isSavingOnePhoto, start: start,
                    move: { moveForm = MoveForm(photos: $0, model: model, editor: editor) },
                    changeTags: { photos in
                        tagForm = model.loader.value.map {
                            BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: editor)
                        }
                    },
                    changeDates: { dateForm = BatchDateForm(photos: $0, editor: editor) }
                )
            }
        }
        .sheet(isPresented: $isCreatingFolder) {
            NewFolderSheet { try await model.createSubfolder(name: $0) }
        }
        .sheet(item: $batchForm) { form in
            BatchSheet(form: form) { selection = nil }
                .onDisappear { if form.isUncertain { Task { await model.loader.load() } } }
        }
        .sheet(item: $moveForm) { form in
            MoveSheet(form: form) { selection = nil }
                .onDisappear { if form.isUncertain { Task { await model.loader.load() } } }
        }
        .sheet(item: $tagForm) { form in
            BatchTagSheet(form: form) { selection = nil }
                .onDisappear { if form.picker.isUncertain { Task { await model.loader.load() } } }
        }
        .sheet(item: $dateForm) { form in
            BatchDateSheet(form: form) { selection = nil }
                .onDisappear { if form.picker.isUncertain { Task { await model.loader.load() } } }
        }
        .selectsPhotos($selection, selected: selected, in: grid?.cells ?? [])
    }

    /// 한 장의 즐겨찾기는 확인할 장 수가 없어 바로 저장하고, 저장하지 못했을 때만 시트로 알린다.
    private func start(_ target: BatchTarget) {
        let form = BatchForm(target: target, editor: editor)
        guard case .favorite = target.action, target.photos.count == 1 else {
            batchForm = form
            return
        }
        isSavingOnePhoto = true
        Task {
            if await form.save() { selection = nil } else { batchForm = form }
            isSavingOnePhoto = false
        }
    }

    private func screen(_ current: Folder, grid: FolderDetail.Grid?, filter: PhotoFilter) -> some View {
        SubScreen(
            title: current.name,
            parents: parents.map(\.name),
            meta: model.loader.value?.meta,
            metaBadge: current.offlinePinned ? "기기에 보관 ON" : nil
        ) {
            Button(selection == nil ? "선택" : "취소") { selection = selection == nil ? PhotoSelection() : nil }
                .buttonStyle(OutlineButtonStyle(height: 34, typeface: .meta))
                .disabled(selection == nil && grid?.sections.isEmpty != false)
        } content: {
            LoadableView(loader: model.loader, failureMessage: "폴더를 불러오지 못했어요") { detail in
                VStack(alignment: .leading, spacing: 0) {
                    if detail.allowsSubfolders { subfolderGrid(detail.subfolders) }
                    if let grid { photos(detail, grid: grid, filter: filter) }
                }
            }
        }
    }

    private func subfolderGrid(_ subfolders: [FolderCard]) -> some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 6),
                count: dynamicTypeSize.isAccessibilitySize ? 1 : 3
            ),
            spacing: 6
        ) {
            ForEach(subfolders) { card in
                NavigationLink(value: FolderRoute.folder(card.folder, parents: parents + [folder])) {
                    SubfolderLabel(name: card.folder.name, count: card.photoCount.countText)
                        .outlined()
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(card.folder.name), \(card.photoCount.photoCountText)")
            }
            Button {
                isCreatingFolder = true
            } label: {
                // 옆 카드와 높이가 같도록 같은 글을 숨겨 둔다.
                SubfolderLabel(name: " ", count: " ")
                    .hidden()
                    .dashedOutline()
                    .overlay {
                        Text("+ 폴더")
                            .font(Theme.Fonts.label)
                            .foregroundStyle(Theme.Colors.ink)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("하위 폴더 만들기")
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    @ViewBuilder
    private func photos(_ detail: FolderDetail, grid: FolderDetail.Grid, filter: PhotoFilter) -> some View {
        if detail.items.isEmpty {
            MessageText("아직 사진이 없어요")
                .padding(.top, 16)
        } else {
            chips(detail.tags, filter: filter)
                .padding(.top, detail.allowsSubfolders ? 6 : 0)
            if let countText = detail.countText(filter: filter, photoCount: grid.photoCount) {
                Text(countText)
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.pencil)
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.top, 4)
                    .padding(.bottom, 5)
            }
            if grid.sections.isEmpty {
                MessageText(
                    filter.isEmpty
                        ? "사진 \(detail.photoCount.photoCountText)은 모두 하위 폴더에 있어요"
                        : "조건에 모두 맞는 사진이 없어요"
                )
                .padding(.top, 12)
            } else {
                PhotoGrid(
                    sections: grid.sections,
                    repository: repository,
                    editCount: model.loader.appliedEditCount,
                    actions: .init(
                        open: { open(.photo($0.id, in: grid.photoIds, from: detail.folder.name)) },
                        toggleStack: { expandedStackIds.formSymmetricDifference([$0]) }
                    ),
                    selection: $selection
                )
            }
        }
    }

    private func chips(_ tags: [Tag], filter: PhotoFilter) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                FilterChip(title: "전체", prominence: .primary, isSelected: filter.isEmpty) {
                    self.filter = PhotoFilter()
                }
                FilterChip(
                    title: "★",
                    spokenTitle: "즐겨찾기",
                    prominence: filter.favoritesOnly ? .selected : .normal,
                    isSelected: filter.favoritesOnly
                ) {
                    self.filter.favoritesOnly.toggle()
                }
                ForEach(tags) { tag in
                    let isSelected = filter.tagIds.contains(tag.id)
                    FilterChip(title: tag.name, prominence: isSelected ? .selected : .normal, isSelected: isSelected) {
                        self.filter.toggle(tag.id)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
        }
        .scrollIndicators(.hidden)
    }
}

private struct SubfolderLabel: View {
    let name: String
    let count: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(name)
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
            Text(count)
                .font(Theme.Fonts.meta(11))
                .foregroundStyle(Theme.Colors.pencil)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension FolderDetail {
    var meta: String {
        let folders = subfolderCount == 0 ? [] : ["폴더 \(subfolderCount.countText)"]
        return (folders + [photoCount.photoCountText] + (photoCount == 0 ? [] : [totalBytes.byteText])).joined(separator: " · ")
    }

    /// 그리드 위에 적는 장 수. 제목 아래의 장 수는 하위 폴더까지 합친 값이라, 그리드와 다를 때는 무엇을 센 값인지 함께 적는다.
    func countText(filter: PhotoFilter, photoCount: Int) -> String? {
        let hasPhotosInSubfolders = directPhotoCount < items.count
        if filter.isEmpty {
            return hasPhotosInSubfolders && photoCount > 0 ? "이 폴더에 바로 든 사진 · \(photoCount.photoCountText)" : nil
        }
        return "\(summary(of: filter)) · \(photoCount.photoCountText)" + (hasPhotosInSubfolders ? " · 하위 폴더 포함" : "")
    }
}
