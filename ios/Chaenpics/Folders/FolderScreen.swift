import SwiftUI

/// 폴더 안. 큰 제목과 장 수, 하위 폴더 카드, 태그 칩, 사진 순이다(사진 앱 보관함). 자주 안 쓰는 일은 "더 보기"와 카드를 꾹 눌러 나오는 메뉴에 둔다.
struct FolderScreen: View {
    let folder: Folder
    let parents: [Folder]
    let repository: any PhotoRepository
    let editor: PhotoEditor
    /// 위젯으로 이 폴더 안의 사진을 열 때만 있다.
    @Binding var opening: InPlaceOpening?
    let open: (FolderRoute) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: FolderDetailModel
    @State private var filter = PhotoFilter()
    @State private var expandedStackIds: Set<SimilarGroup.ID> = []
    @State private var isCreatingFolder = false
    /// 하위 폴더 카드를 꾹 눌러 그 안에 폴더를 만들 때의 폴더.
    @State private var creatingIn: Folder?
    /// 이름을 바꾸는 폴더. 이 폴더("더 보기")이거나 꾹 누른 하위 폴더다.
    @State private var renaming: Folder?
    /// 블로그 글 시트를 띄운 폴더. 이 폴더("더 보기")이거나 꾹 누른 여행이다.
    @State private var linkingBlog: Folder?
    @State private var scrollDate = GridScrollDate()
    /// 고르는 중이 아니면 nil이다.
    @State private var selection: PhotoSelection?
    /// 위젯으로 연 사진의 칸. 넘겨 보다 돌아오면 마지막 사진의 칸으로 바뀐다.
    @State private var reveal: GridReveal?

    init(
        folder: Folder,
        parents: [Folder],
        repository: any PhotoRepository,
        editor: PhotoEditor,
        opening: Binding<InPlaceOpening?> = .constant(nil),
        open: @escaping (FolderRoute) -> Void
    ) {
        self.folder = folder
        self.parents = parents
        self.repository = repository
        self.editor = editor
        _opening = opening
        self.open = open
        _model = State(initialValue: FolderDetailModel(folderId: folder.id, repository: repository, editor: editor))
    }

    var body: some View {
        // 들어올 때 받은 폴더는 그 뒤에 바뀐 이름과 보관 여부를 모른다.
        let current = model.loader.value?.folder ?? folder
        let filter = model.loader.value?.chipFilter(filter) ?? filter
        let shown = model.loader.value?.hiding(editor.batchSender.hiddenIds(shownEditCount: model.loader.appliedEditCount))
        let grid = shown?.grid(filter: filter, expandedStackIds: expandedStackIds)

        PhotoSelectionArea(
            selection: $selection, cells: grid?.cells ?? [], destinations: model, editor: editor, repository: repository,
            tagForm: { photos in
                model.loader.value.map {
                    BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: editor)
                }
            },
            groupsSimilar: true,
            reload: model.loader.load
        ) {
            screen(current, shown: shown, grid: grid, filter: filter)
        }
        .sheet(isPresented: $isCreatingFolder) {
            NewFolderSheet { try await model.createSubfolder(name: $0) }
        }
        .sheet(item: $creatingIn) { parent in
            NewFolderSheet { _ = try await model.createFolder(name: $0, parentId: parent.id) }
        }
        .renamesFolder($renaming, in: repository) { try await model.renameFolder($0, to: $1) }
        .editsFolderBlog($linkingBlog) { folder, url in Task { await model.loader.linkBlog(folder, to: url) } }
        .opensInPlace(
            $opening, sections: grid?.sections, expandedStackIds: expandedStackIds,
            expand: { expandedStackIds.insert($0) }, reveal: $reveal
        ) { photoId, isAlone in
            open(.photo(photoId, in: isAlone ? [photoId] : grid?.photoIds ?? [photoId], from: shown?.folder.name ?? current.name))
        }
    }

    private func screen(_ current: Folder, shown: FolderDetail?, grid: FolderDetail.Grid?, filter: PhotoFilter) -> some View {
        // 장 수는 홈에서 누른 카드, 하위 폴더 카드와 같이 하위 폴더까지 센다. 그리드에 바로 든 사진만 나와도
        // 카드의 숫자를 더하면 맞아서, 같은 장 수를 다른 뜻으로 두 번 적지 않는다.
        // 받은 편지함은 하위 폴더를 두지 않고 이름도 바꾸지 않는다. 다 읽기 전에는 어느 쪽인지 몰라 둘 다 감춘다.
        let isOrdinary = model.loader.value?.allowsSubfolders == true
        let menu = FolderMenuItems(
            folder: current,
            createSubfolder: isOrdinary ? { isCreatingFolder = true } : nil,
            rename: isOrdinary ? { renaming = current } : nil,
            delete: isOrdinary ? { delete(current) } : nil,
            blog: blogMenu(for: current)
        )
        return SubScreen(
            title: current.name,
            meta: shown?.photoCount.photoCountText,
            titleStyle: .large
        ) {
            if selection == nil {
                Button { open(.search(in: current)) } label: { HeaderIcon("검색", systemImage: "magnifyingglass") }
            }
            SelectToggle(selection: $selection)
                .disabled(selection == nil && grid?.sections.isEmpty != false)
            if selection == nil, menu.hasItems {
                Menu { menu } label: { HeaderIcon("더 보기", systemImage: "ellipsis") }
            }
        } content: {
            LoadableView(loader: model.loader, failureMessage: "폴더를 불러오지 못했어요") { detail in
                VStack(alignment: .leading, spacing: 0) {
                    if let link = current.blogLink {
                        FolderBlogLinkRow(link: link)
                            .padding(.horizontal, Theme.Spacing.screenMargin)
                            .padding(.top, -10)
                    }
                    if detail.isTripList {
                        if let shown, let grid { trips(shown, grid: grid) }
                    } else {
                        if !detail.subfolders.isEmpty { subfolderRow(detail.subfolders) }
                        if let shown, let grid { photos(shown, grid: grid, filter: filter) }
                    }
                }
            }
        }
        .scrollDate(scrollDate)
    }

    /// 홈과 같은 대표 사진 카드를 옆으로 넘긴다. 다음 카드가 조금 보여 넘길 수 있는 줄로 읽힌다.
    private func subfolderRow(_ subfolders: [FolderCard]) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(subfolders) { card in
                    NavigationLink(value: FolderRoute.folder(card.folder, parents: parents + [folder])) {
                        FolderCardView(card: card, repository: repository)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(card.folder.name), \(card.meta)")
                    .folderMenu(FolderMenuItems(
                        folder: card.folder, createSubfolder: { creatingIn = card.folder }, rename: { renaming = card.folder },
                        delete: { delete(card.folder) }, blog: blogMenu(for: card.folder)
                    ))
                    // 아주 큰 글자에서는 이름이 잘리지 않게 거의 한 화면 폭을 쓴다.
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

    /// 다 읽기 전에는 여행 폴더인지 몰라 붙이기를 감춘다. 빼기는 주소가 남은 폴더면 어디서나 된다.
    private func blogMenu(for folder: Folder) -> FolderBlogMenu {
        FolderBlogMenu(
            folder: folder, isTrip: model.tree?.isTrip(folder) == true,
            edit: { linkingBlog = folder },
            unlink: { Task { await model.loader.linkBlog(folder, to: nil) } }
        )
    }

    /// 시트는 폴더 탭이 띄운다(`deletesFolders`). 지우고 나면 이 화면은 폴더 탭이 닫는다.
    private func delete(_ folder: Folder) {
        Task { await editor.folderDeleter.choose(folder) }
    }

    /// 여행 폴더는 하위 폴더를 연도로 나눈 목록으로 보이고, 여행 폴더에 바로 든 사진은 그 아래에 둔다.
    /// 태그 칩은 두지 않는다. 여행 100개 아래에 칩이 있으면 거른 결과가 보이지 않아, 모든 여행에서 찾는 일은 막대의 검색이 맡는다.
    @ViewBuilder
    private func trips(_ detail: FolderDetail, grid: FolderDetail.Grid) -> some View {
        if detail.subfolders.isEmpty, detail.items.isEmpty {
            MessageText("아직 여행이 없어요")
                .padding(.top, 16)
        } else {
            TripList(years: detail.trips, parents: parents + [folder], repository: repository) { trip in
                FolderMenuItems(
                    folder: trip, createSubfolder: { creatingIn = trip }, rename: { renaming = trip }, delete: { delete(trip) },
                    blog: blogMenu(for: trip)
                )
            }
            if !grid.sections.isEmpty {
                Text("바로 든 사진")
                    .font(Theme.Fonts.label.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.top, detail.subfolders.isEmpty ? 0 : 20)
                    .padding(.bottom, 8)
                photoGrid(detail, grid: grid)
            }
        }
    }

    @ViewBuilder
    private func photos(_ detail: FolderDetail, grid: FolderDetail.Grid, filter: PhotoFilter) -> some View {
        if detail.items.isEmpty {
            MessageText("아직 사진이 없어요")
                .padding(.top, 16)
        } else {
            // 거를 태그도 즐겨찾기도 없으면 칩 줄을 두지 않는다. 고른 칩이 남아 있으면 풀 수 있게 둔다.
            if !detail.tags.isEmpty || detail.hasFavorites || !filter.isEmpty {
                chips(detail.tags, filter: filter)
                    .padding(.bottom, 10)
            }
            if grid.sections.isEmpty {
                // 바로 든 사진 없이 하위 폴더에만 있으면 카드와 제목 옆 장 수가 이미 보여 주니 따로 적지 않는다.
                if !filter.isEmpty {
                    MessageText("조건에 모두 맞는 사진이 없어요")
                        .padding(.top, 12)
                }
            } else {
                photoGrid(detail, grid: grid)
            }
        }
    }

    private func photoGrid(_ detail: FolderDetail, grid: FolderDetail.Grid) -> some View {
        PhotoGrid(
            sections: grid.sections,
            repository: repository,
            editCount: model.loader.appliedEditCount,
            actions: .init(
                open: { open(.photo($0.id, in: grid.photoIds, from: detail.folder.name)) },
                toggleStack: { expandedStackIds.formSymmetricDifference([$0]) }
            ),
            selection: $selection,
            scrollDate: scrollDate,
            reveal: reveal,
            // 스크롤하면 비운다. 남겨 두면 칩으로 칸이 다 걸러졌다가 풀려 그리드를 새로 그릴 때 그 칸으로 또 간다.
            revealed: { reveal = nil }
        )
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
