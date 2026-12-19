import SwiftUI

enum FolderRoute: Hashable {
    case folder(Folder)
    case memos, favorites
    case days, search, importPhotos
}

struct FolderHomeScreen: View {
    let repository: any PhotoRepository

    var body: some View {
        NavigationStack {
            FolderHomeContent(repository: repository)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: FolderRoute.self) { route in
                    destination(for: route)
                        .toolbar(.hidden, for: .navigationBar)
                }
        }
    }

    @ViewBuilder
    private func destination(for route: FolderRoute) -> some View {
        switch route {
        case .memos: MemosScreen(repository: repository)
        case .favorites: FavoritesScreen(repository: repository)
        // 아래는 다른 이슈에서 만든다. 폴더 안 #4, 날짜별 #10, 검색 #11, 가져오기 #15.
        case .folder(let folder): UpcomingScreen(title: folder.name)
        case .days: UpcomingScreen(title: "날짜별")
        case .search: UpcomingScreen(title: "검색")
        case .importPhotos: UpcomingScreen(title: "가져오기")
        }
    }
}

private struct FolderHomeContent: View {
    let repository: any PhotoRepository

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var home = Loadable<FolderHome>.loading
    @State private var sort = FolderSort.recent
    @State private var isCreatingFolder = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                LoadableView(
                    state: $home,
                    failureMessage: "폴더를 불러오지 못했어요",
                    load: { [repository] in try await Self.fetchHome(from: repository) }
                ) { home in
                    loaded(home)
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .background(SwipeBackEnabler())
        .screenBackground()
        .sheet(isPresented: $isCreatingFolder) {
            NewFolderSheet { [repository] name in
                _ = try await repository.createFolder(name: name, parentId: nil)
                home = await Loadable { try await Self.fetchHome(from: repository) }
            }
        }
    }

    private var header: some View {
        TabHeader(tab: .folders) {
            NavigationLink("검색", value: FolderRoute.search)
                .buttonStyle(OutlineButtonStyle(height: 36, font: Theme.Fonts.meta()))
            NavigationLink(value: FolderRoute.importPhotos) {
                Text("+ 가져오기").accessibilityLabel("가져오기")
            }
            .buttonStyle(OutlineButtonStyle(height: 36, prominence: .primary, font: Theme.Fonts.meta()))
        }
    }

    private func loaded(_ home: FolderHome) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("폴더 \(home.folderCount) · 사진 \(home.photoCount)장 · \(home.totalBytes.formatted(.byteCount(style: .file)))")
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
        }
    }

    private func inboxBanner(_ home: FolderHome) -> some View {
        NavigationLink(value: FolderRoute.folder(home.inbox)) {
            AdaptiveStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(home.inbox.name) \(home.inboxPhotoCount)장")
                        .font(Theme.Fonts.body.bold())
                    Text(home.inboxPhotoCount == 0 ? "정리할 사진이 없어요" : "아직 폴더에 안 넣은 사진이에요")
                        .font(Theme.Fonts.label)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text("정리 →")
                    .font(Theme.Fonts.meta(13))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.ink)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .outlined(fill: Theme.Colors.accent)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func shortcuts(_ home: FolderHome) -> some View {
        AdaptiveStack(spacing: 8) {
            shortcut("날짜별", meta: "연·월·주·달력", route: .days)
            shortcut("메모", meta: "\(home.memoPhotoCount)장", route: .memos)
            shortcut("★ 즐겨찾기", spokenTitle: "즐겨찾기", meta: "\(home.favoriteCount)장", route: .favorites)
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
                    .font(Theme.Fonts.body.bold())
                    .foregroundStyle(Theme.Colors.ink)
                Text(meta)
                    .font(Theme.Fonts.meta(11))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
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
                .font(Theme.Fonts.label.bold())
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            Menu {
                Picker("폴더 정렬", selection: $sort) {
                    ForEach(FolderSort.allCases, id: \.self) { Text($0.label) }
                }
            } label: {
                Text("\(sort.label) ▾")
                    .font(Theme.Fonts.meta(11))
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
            .buttonStyle(OutlineButtonStyle(height: 28))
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

    /// 사진이 많아도 화면이 멈추지 않게 메인 스레드 밖에서 계산한다.
    private nonisolated static func fetchHome(from repository: any PhotoRepository) async throws -> FolderHome {
        async let folders = repository.folders()
        async let photos = repository.allPhotos()
        async let memos = repository.memos()
        async let inboxId = repository.inboxFolderId()
        return try await FolderHome(folders: folders, photos: photos, memos: memos, inboxId: inboxId)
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
            .padding(.top, 7)
            .padding(.bottom, 8)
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
        subfolderCount == 0 ? "\(photoCount)장" : "폴더 \(subfolderCount) · \(photoCount)장"
    }
}
