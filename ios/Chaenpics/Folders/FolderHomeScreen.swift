import SwiftUI

enum FolderRoute: Hashable {
    /// `parents`는 맨 위 폴더부터 바로 위 폴더까지다.
    case folder(Folder, parents: [Folder] = [])
    /// `in`은 들어온 화면에 보이던 사진과 순서, `from`은 그 화면의 이름이다.
    case photo(Photo.ID, in: [Photo.ID], from: String)
    case memos, favorites, trash
    case days, search, importPhotos
}

struct FolderHomeScreen: View {
    let repository: any PhotoRepository

    @State private var path: [FolderRoute] = []
    @State private var editor: PhotoEditor
    @State private var undoneBatch: BatchChange?
    @Environment(\.isSelectingPhotos) private var isSelectingPhotos

    init(repository: any PhotoRepository) {
        self.repository = repository
        _editor = State(initialValue: PhotoEditor(repository: repository))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                FolderHomeContent(repository: repository, editor: editor)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: FolderRoute.self) { route in
                        destination(for: route)
                            .toolbar(.hidden, for: .navigationBar)
                    }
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
            if let change = editor.batchChanges.last, !isSelectingPhotos.wrappedValue {
                SaveNotice(
                    message: change.summary,
                    buttonTitle: "되돌리기",
                    action: { undoneBatch = change },
                    close: editor.dismissBatchChanges
                )
                // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 준다.
                .id(change.id)
            }
        }
        .sheet(item: $undoneBatch) { change in
            UndoSheet(
                title: change.undoTitle, detail: change.undoDetail, count: change.count,
                laterChange: change.laterChange, fileName: { change.fileNames[$0] }
            ) {
                try await editor.undo(change)
            }
        }
        .environment(\.returnToDepth) { depth in
            path.removeLast(max(path.count - depth, 0))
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
            PhotoScreen(photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor)
        case .days: DaysScreen(repository: repository, editor: editor) { path.append($0) }
        // 아래는 다른 이슈에서 만든다. 검색 #11, 가져오기 #15.
        case .search: UpcomingScreen(title: "검색")
        case .importPhotos: UpcomingScreen(title: "가져오기")
        }
    }
}

/// 저장하지 못한 이유나 방금 바꾼 것과, 그때 할 수 있는 일.
private struct SaveNotice: View {
    let message: String
    let buttonTitle: String
    let action: () -> Void
    /// 하지 않고 넘길 수 있을 때만 정한다.
    var close: (() -> Void)?

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Text(message)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(buttonTitle, action: action)
                .buttonStyle(OutlineButtonStyle(height: 36))
            if let close {
                Button(action: close) {
                    Text("×").accessibilityLabel("알림 닫기")
                }
                .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.symbol)))
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.vertical, 8)
        .background(Theme.Colors.white)
        .overlay(alignment: .top) { Theme.Colors.ink.frame(height: Theme.Shape.outline) }
        .onAppear { AccessibilityNotification.Announcement(message).post() }
    }
}

private struct FolderHomeContent: View {
    let repository: any PhotoRepository

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var model: FolderHomeModel
    @State private var sort = FolderSort.recent
    @State private var isCreatingFolder = false

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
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
        .sheet(isPresented: $isCreatingFolder) {
            NewFolderSheet { try await model.createFolder(name: $0) }
        }
    }

    private var header: some View {
        TabHeader(tab: .folders) {
            NavigationLink("검색", value: FolderRoute.search)
                .buttonStyle(OutlineButtonStyle(height: 36, typeface: .meta))
            NavigationLink(value: FolderRoute.importPhotos) {
                Text("+ 가져오기").accessibilityLabel("가져오기")
            }
            .buttonStyle(OutlineButtonStyle(
                height: 36, horizontalPadding: 14, prominence: .primary, typeface: .meta
            ))
        }
    }

    private func loaded(_ home: FolderHome) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("폴더 \(home.folderCount.countText) · 사진 \(home.photoCount.photoCountText) · \(home.totalBytes.byteText)")
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.pencil)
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
                    .centeredMetaFont(13)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.ink)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            // 시스템 글꼴은 시안의 글꼴보다 줄이 낮아, 높이가 시안과 같아지게 여백으로 채운다. 아래 카드들도 같다.
            .padding(.vertical, 15)
            .outlined(fill: Theme.Colors.accent)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func shortcuts(_ home: FolderHome) -> some View {
        AdaptiveStack(spacing: 8) {
            shortcut("날짜별", meta: "연·월·주·달력", route: .days)
            shortcut("메모", meta: home.memoPhotoCount.photoCountText, route: .memos)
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
                    .cardTitleFont()
                    .foregroundStyle(Theme.Colors.ink)
                Text(meta)
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
            .outlined()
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
                    .centeredMetaFont(11)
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
            FolderMosaic(photoIds: card.coverPhotoIds, repository: repository)
                .frame(height: 68)
            Theme.Colors.ink.frame(height: Theme.Shape.outline)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.folder.name)
                    .font(Theme.Fonts.label.weight(.medium))
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
                Text(card.meta)
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.pencil)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 9)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .outlined()
        .contentShape(.rect)
    }
}

/// 대표 사진 모자이크. 첫 장이 왼쪽 3분의 2를 차지하고, 사진이 모자라면 있는 장으로 칸을 채운다.
private struct FolderMosaic: View {
    let photoIds: [Photo.ID]
    let repository: any PhotoRepository

    var body: some View {
        GeometryReader { geometry in
            let gap = Theme.Spacing.photoGrid

            HStack(spacing: gap) {
                if let first = photoIds.first {
                    ThumbnailView(photoId: first, repository: repository)
                    if photoIds.count > 1 {
                        VStack(spacing: gap) {
                            ForEach(photoIds.dropFirst(), id: \.self) {
                                ThumbnailView(photoId: $0, repository: repository)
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
