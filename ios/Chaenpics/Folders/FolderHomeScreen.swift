import SwiftUI

enum FolderRoute: Hashable {
    /// `parents`는 맨 위 폴더부터 바로 위 폴더까지다.
    case folder(Folder, parents: [Folder] = [])
    /// `in`은 들어온 화면에 보이던 사진과 순서, `from`은 그 화면의 이름이다.
    case photo(Photo.ID, in: [Photo.ID], from: String)
    /// 사진 정보의 태그에서 여는 연결 보기.
    case tag(Tag.ID)
    case memos, favorites, trash
    case days, importPhotos
    /// `in`이 있으면 그 폴더와 하위 폴더에서만 찾는다.
    case search(in: Folder? = nil)
    /// 날짜별 보기를 이 날부터 연다. 날짜를 GMT로 읽은 값이다.
    case day(Date)
}

struct FolderHomeScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor
    /// 위젯에서 누른 사진. 없으면 위젯으로 열 수 없다(단위 테스트가 이 화면만 띄울 때).
    var photoLinks: PhotoLinkOpener?

    @State private var path: [FolderRoute] = []
    /// 서버를 쓰는 빌드에만 있다. 가져오기 화면과 새 사진 알림이 같이 쓴다.
    @State private var importModel: ImportModel?
    @Environment(\.isSelectingPhotos) private var isSelectingPhotos
    @Environment(\.scenePhase) private var scenePhase

    init(repository: any PhotoRepository, editor: PhotoEditor, photoLinks: PhotoLinkOpener? = nil) {
        self.repository = repository
        self.editor = editor
        self.photoLinks = photoLinks
        _importModel = State(initialValue: ImportModel.live(repository: repository))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                FolderHomeContent(repository: repository, editor: editor, importModel: importModel) {
                    path.append(.importPhotos)
                }
                    .screenTint()
                    // 막대는 숨겨도 제목은 남긴다. 들어간 화면의 뒤로 버튼과 길게 눌러 고르는 목록에 이 이름이 나온다.
                    .navigationTitle(AppTab.folders.label)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: FolderRoute.self) { route in
                        destination(for: route).screenTint()
                    }
            }
            .barTint()
            // 사진 칸과 사진 화면이 같은 이름표를 써서, 사진 화면이 칸에서 커져 나오고 보던 사진의 칸으로 돌아간다.
            .photoZoomNamespace()
            // 화면 위에 떠서 뒤의 사진이 보이고 눌린다. 탭 막대나 사진 화면의 아래 막대 위에 놓인다.
            .floatingNotices {
                SaveNotices(editor: editor)
                BatchUndoNotice(editor: editor, isHidden: isSelectingPhotos.wrappedValue)
                SimilarNotices(editor: editor, isSelecting: isSelectingPhotos.wrappedValue)
            }
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
        // 보던 폴더 위에 쌓지 않고 폴더 홈 바로 위에 연다. 돌아가면 늘 폴더 홈이라 어디로 가는지 헷갈리지 않는다.
        // 앱이 꺼져 있다가 열릴 때는 이 화면이 뜨기 전에 주소가 올 수 있어 처음에도 본다.
        .onChange(of: photoLinks?.opening, initial: true) { _, opening in
            guard let opening else { return }
            path = [.photo(opening.photoId, in: [opening.photoId], from: AppTab.folders.label)]
        }
        // 앱을 켜면 처음 보이는 탭이라 여기서 시작한다. 한 번 시작하면 탭을 옮겨도 계속 돈다.
        .fillsPlaceNames(in: repository)
        // 앱을 열 때마다 사진 앱의 새 사진을 센다. 가져오기는 사용자가 누를 때만 한다.
        .onChange(of: scenePhase, initial: true) {
            switch scenePhase {
            case .active:
                Task { await importModel?.load() }
                // 비우기를 요청한 지 24시간이 지난 사진은 앱을 열 때 지워 달라고 다시 보낸다(PhotoEditor.finishDuePurges).
                Task { await editor.finishDuePurges() }
            // 앱이 앞에 있는 동안 넘긴 알림은 iOS가 띄우지 않고 버린다. 그래서 떠날 때 방금 센 새 사진으로 확인한다.
            case .background: if let importModel { PhoneNotifier.live.checkInBackground(importModel) }
            default: break
            }
        }
    }

    @ViewBuilder
    private func destination(for route: FolderRoute) -> some View {
        switch route {
        case .memos: MemosScreen(repository: repository, editor: editor) { path.append($0) }
        case .favorites: FavoritesScreen(repository: repository, editor: editor) { path.append($0) }
        case .trash: TrashScreen(repository: repository, editor: editor)
        case .folder(let folder, let parents):
            FolderScreen(folder: folder, parents: parents, repository: repository, editor: editor) { path.append($0) }
        case .photo(let id, let photoIds, let origin):
            PhotoScreen(
                photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor,
                showsInfo: origin == MemosScreen.origin
            )
        case .tag(let id):
            ConnectionsScreen(
                tagId: id, model: PeopleModel(repository: repository, editor: editor), repository: repository,
                open: { path.append(.photo($0, in: $1, from: $2)) }
            )
        case .days: DaysScreen(repository: repository, editor: editor) { path.append($0) }
        case .day(let date): DaysScreen(date: date, repository: repository, editor: editor) { path.append($0) }
        case .search(let folder):
            SearchScreen(scope: folder, repository: repository, editor: editor) { path.append($0) }
                // 검색에서 연 사진의 뒤로 버튼에 "검색"이 나온다.
                .navigationTitle("검색")
                .navigationBarTitleDisplayMode(.inline)
        case .importPhotos: ImportScreen(model: importModel)
        }
    }
}

private struct FolderHomeContent: View {
    let repository: any PhotoRepository
    let importModel: ImportModel?
    let openImport: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: FolderHomeModel
    @State private var sort = FolderSort.recent
    @State private var isCreatingFolder = false
    /// 올린 뒤 목록을 서버에서 다시 받은 때.
    @State private var reloadedAfterUpload: ContinuousClock.Instant?

    init(repository: any PhotoRepository, editor: PhotoEditor, importModel: ImportModel?, openImport: @escaping () -> Void) {
        self.repository = repository
        self.importModel = importModel
        self.openImport = openImport
        _model = State(initialValue: FolderHomeModel(repository: repository, editor: editor))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                LoadableView(loader: model.loader, failureMessage: "폴더를 불러오지 못했어요") { home in
                    loaded(home)
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .background(SwipeBackEnabler())
        .screenBackground()
        // 올리는 동안만 남은 장 수를 따라 읽는다.
        .task(id: (importModel?.summary.pending ?? 0) > 0) {
            if let importModel, importModel.summary.pending > 0 { await importModel.watch(every: .seconds(2)) }
        }
        // 올린 사진이 받은 편지함에 들어왔다. 장 수와 용량을 다시 읽는다.
        // 업로드는 저장소를 거치지 않아 저장소가 30초 동안 들고 있는 목록은 그대로라, 서버에서 다시 받은 뒤 읽는다.
        // 한 장 올릴 때마다 목록 전체를 받으면 수천 장에서 무거워서, 다 올렸을 때와 올리는 동안 30초에 한 번만 받는다.
        .onChange(of: importModel?.summary.recorded) { old, new in
            guard let old, let new, new > old else { return }
            let isDone = importModel?.summary.pending == 0
            let isDue = reloadedAfterUpload.map { $0.duration(to: .now) >= .seconds(30) } ?? true
            guard isDone || isDue else { return }
            reloadedAfterUpload = .now
            Task {
                try? await (repository as? any ServerConnection)?.reconnect()
                await model.loader.load()
            }
        }
        .sheet(isPresented: $isCreatingFolder) {
            NewFolderSheet { try await model.createFolder(name: $0) }
        }
    }

    private var header: some View {
        TabHeader(tab: .folders) {
            NavigationLink(value: FolderRoute.search()) { HeaderIcon("검색", systemImage: "magnifyingglass") }
                .buttonStyle(.headerIcon)
            NavigationLink(value: FolderRoute.importPhotos) { HeaderIcon("가져오기", systemImage: "photo.badge.plus") }
                .buttonStyle(.headerIcon)
        }
    }

    private func loaded(_ home: FolderHome) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("폴더 \(home.folderCount.countText) · 사진 \(home.photoCount.photoCountText) · \(home.totalBytes.byteText)")
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.pencil)
            if let importModel {
                ImportBanner(model: importModel, open: openImport)
                    .padding(.top, 16)
            }
            inboxBanner(home)
                .padding(.top, 16)
            shortcuts(home)
                .padding(.top, 12)
            folderListHeader
                .padding(.top, 12)
            folderGrid(home.cards.sorted(by: sort))
                .padding(.top, dynamicTypeSize.isAccessibilitySize ? 12 : 2)
            // 가끔만 여는 곳이라 폴더 아래에 둔다.
            shortcut("휴지통", meta: "버린 사진을 30일 동안 보관해요", route: .trash)
                .padding(.top, 12)
        }
    }

    private func inboxBanner(_ home: FolderHome) -> some View {
        NavigationLink(value: FolderRoute.folder(home.inbox)) {
            AdaptiveStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(home.inbox.name) \(home.inboxPhotoCount.photoCountText)")
                        .font(Theme.Fonts.body.weight(.bold))
                    Text(home.inboxPhotoCount == 0 ? "정리할 사진이 없어요" : "아직 폴더에 안 넣은 사진이에요")
                        .font(Theme.Fonts.caption)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("정리 →")
                    .centeredMetaFont(.large)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.ink)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            // 시스템 글꼴은 시안의 글꼴보다 줄이 낮아, 높이가 시안과 같아지게 여백으로 채운다. 아래 카드들도 같다.
            .padding(.vertical, 15)
            .card(fill: Theme.Colors.accent)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func shortcuts(_ home: FolderHome) -> some View {
        AdaptiveStack(spacing: 8) {
            shortcut("날짜별", meta: "연·월·주·달력", route: .days)
            shortcut("메모", meta: memoCountText(photos: home.memoPhotoCount, days: home.dayMemoCount), route: .memos)
            shortcut("★ 즐겨찾기", spokenTitle: "즐겨찾기", meta: home.favoriteCount.photoCountText, route: .favorites)
        }
    }

    private func shortcut(
        _ title: String,
        spokenTitle: String? = nil,
        meta: String,
        route: FolderRoute
    ) -> some View {
        NavigationLink(value: route) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Fonts.cardTitle)
                    .foregroundStyle(Theme.Colors.ink)
                Text(meta)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .lineLimit(1)
            .shrinksToMinimum(from: .small)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
            .card()
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(spokenTitle ?? title), \(meta)")
    }

    private var folderListHeader: some View {
        AdaptiveStack(spacing: 12) {
            Text("내 폴더")
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Menu {
                Picker("폴더 정렬", selection: $sort) {
                    ForEach(FolderSort.allCases, id: \.self) { Text($0.label) }
                }
            } label: {
                Text("\(sort.label) ▾")
                    .centeredMetaFont(.small)
                    .foregroundStyle(Theme.Colors.pencil)
                    .frame(minHeight: Theme.Spacing.minTouchTarget)
                    .contentShape(.rect)
            }
            .accessibilityLabel("폴더 정렬")
            .accessibilityValue(sort.label)
            Button {
                isCreatingFolder = true
            } label: {
                Text("+ 새 폴더").accessibilityLabel("새 폴더")
            }
            .buttonStyle(OutlineButtonStyle(
                height: 28, horizontalPadding: 8, typeface: .body(Theme.Fonts.caption.weight(.bold))
            ))
        }
    }

    private func folderGrid(_ cards: [FolderCard]) -> some View {
        let columnCount = dynamicTypeSize.isAccessibilitySize ? 1 : 2

        return LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount),
            spacing: 12
        ) {
            ForEach(cards) { card in
                NavigationLink(value: FolderRoute.folder(card.folder)) {
                    FolderCardView(card: card, repository: repository)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(card.folder.name), \(card.meta)")
            }
        }
    }
}

private struct FolderCardView: View {
    let card: FolderCard
    let repository: any PhotoRepository

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FolderMosaic(photoIds: card.coverPhotoIds, edits: card.coverEdits, repository: repository)
                .frame(height: 68)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.folder.name)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Text(card.meta)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
        .contentShape(.rect)
    }
}

/// 대표 사진 모자이크. 첫 장이 왼쪽 3분의 2를 차지하고, 사진이 모자라면 있는 장으로 칸을 채운다.
private struct FolderMosaic: View {
    let photoIds: [Photo.ID]
    let edits: [Photo.ID: String]
    let repository: any PhotoRepository

    var body: some View {
        GeometryReader { geometry in
            let gap = Theme.Spacing.photoGrid

            HStack(spacing: gap) {
                if let first = photoIds.first {
                    ThumbnailView(photoId: first, editJson: edits[first], repository: repository)
                    if photoIds.count > 1 {
                        VStack(spacing: gap) {
                            ForEach(photoIds.dropFirst(), id: \.self) {
                                ThumbnailView(photoId: $0, editJson: edits[$0], repository: repository)
                            }
                        }
                        .frame(width: (geometry.size.width - gap * 2) / 3)
                    }
                } else {
                    Theme.Colors.paper
                }
            }
        }
    }
}

private extension FolderCard {
    var meta: String {
        subfolderCount == 0 ? photoCount.photoCountText : "폴더 \(subfolderCount.countText) · \(photoCount.photoCountText)"
    }
}
