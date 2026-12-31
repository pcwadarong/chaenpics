import SwiftUI

/// 한 칸에서 사진과 메모를 찾는다. 알아들은 말은 칩으로 바뀌고 모두 맞는 사진만 남는다.
struct SearchScreen: View {
    /// 들어온 폴더. nil이면 모든 폴더에서 찾는다.
    let scope: Folder?
    let repository: any PhotoRepository
    let editor: PhotoEditor
    let open: (FolderRoute) -> Void

    @State private var model: SearchModel
    @State private var query: SearchQuery
    @State private var showsAllMemos = false
    /// 고르는 중이 아니면 nil이다.
    @State private var selection: PhotoSelection?
    /// 키보드는 처음 들어왔을 때만 올린다.
    @State private var hasFocused = false
    /// 검색 막대가 켜져 있는지. 켜면 커서가 들어간다.
    @State private var isSearching = false
    @State private var view = ResultView.photos
    /// 지도가 마지막으로 묶은 핀. 그리드는 지도 범위의 사진만 보여 준다.
    @State private var shownPins: ShownPins<MapVersion>?

    enum ResultView: CaseIterable {
        case photos, map

        var label: String {
            switch self {
            case .photos: "사진"
            case .map: "지도"
            }
        }
    }

    /// 지도의 사진이 바뀌는 때. 검색 조건이 같아도 사진을 고치면 위치나 휴지통 여부가 달라진다.
    struct MapVersion: Equatable, Sendable {
        let query: SearchQuery
        let editCount: Int
    }

    init(
        scope: Folder?, text: String = "", repository: any PhotoRepository, editor: PhotoEditor,
        open: @escaping (FolderRoute) -> Void
    ) {
        self.scope = scope
        self.repository = repository
        self.editor = editor
        self.open = open
        _model = State(initialValue: SearchModel(repository: repository, editor: editor))
        _query = State(initialValue: SearchQuery(text: text, scopeId: scope?.id))
    }

    var body: some View {
        // 입력이 바뀔 때마다 들고 있는 값에서 바로 계산한다. 따로 도는 검색이 없어 옛 결과가 새 결과를 덮을 수 없다.
        let result = model.loader.value?.result(for: query)
        let hidden = editor.batchSender.hiddenIds(shownEditCount: model.loader.appliedEditCount)
        let mapGrid = view == .map
            ? result.map { SearchMapGrid(result: $0, shown: shownPins, version: mapVersion, hiding: hidden) } : nil
        let sections = mapGrid?.sections ?? result?.sections(hiding: hidden) ?? []

        PhotoSelectionArea(
            selection: $selection, cells: sections.flatMap(\.cells), destinations: model, editor: editor, repository: repository,
            tagForm: { photos in
                model.loader.value.map {
                    BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: editor)
                }
            },
            reload: model.loader.load
        ) {
            VStack(spacing: 0) {
                ScrollView {
                    LoadableContent(loader: model.loader, failureMessage: "사진을 불러오지 못해서 찾을 수 없어요") { library in
                        if let result {
                            VStack(alignment: .leading, spacing: 0) {
                                content(result, sections: sections, mapGrid: mapGrid, library: library)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, Theme.Spacing.screenMargin)
                }
                .refreshesLibrary()
                .scrollDismissesKeyboard(.immediately)
            }
            .screenBackground()
        }
        .searchable(
            text: $query.text, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always),
            prompt: "메모, 태그, 사람, 장소, 폴더, 필름"
        )
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
        .loads(model.loader)
        .onAppear {
            if !hasFocused { isSearching = query.text.isEmpty }
            hasFocused = true
        }
        .onChange(of: query.text) {
            showsAllMemos = false
            // 지웠다가 다시 쓴 말은 새로 쓴 말이라 칩도 켜진 채로 나온다.
            let ids = Set(model.loader.value?.words(in: query.text).flatMap(\.meanings).map(\.id) ?? [])
            query.offMeanings.formIntersection(ids)
        }
        .onChange(of: selection == nil) { _, isOver in if !isOver { hideKeyboard() } }
        // 지도를 떠나 있는 동안 사진이 바뀌거나 돌아왔을 때 지도가 다른 범위에서 시작하니, 옛 범위의 핀은 버린다.
        .onChange(of: view) { _, now in if now == .photos { shownPins = nil } }
        // 결과가 없으면 "선택 취소"도 없다. 고르는 중으로 두면 빈 선택 바만 남고 하단 탭이 돌아오지 않는다.
        .onChange(of: sections.isEmpty) { _, isEmpty in if isEmpty { selection = nil } }
    }

    @ViewBuilder
    private func content(
        _ result: SearchResult, sections: [PhotoGridSection], mapGrid: SearchMapGrid?, library: SearchLibrary
    ) -> some View {
        let suggestions = library.suggestions(for: result.words)

        VStack(alignment: .leading, spacing: 12) {
            if scope != nil || !result.meanings.isEmpty { chips(result.meanings) }
            if let note = result.ambiguityNote(off: query.offMeanings) { caption(note) }
            if !suggestions.isEmpty { suggestionRow(suggestions, in: result) }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
        // 큰 글자의 칩은 줄인 간격만큼 위로 나가서, 스크롤 영역에 테두리가 잘리지 않게 한다.
        .padding(.top, 3)

        if !result.hasFilters {
            MessageText(result.words.isEmpty ? "‘애월 콩이’처럼 띄어 쓰면 모두 맞는 사진을 찾아요" : "꺼 둔 칩을 누르면 다시 찾아요")
                .padding(.top, 12)
        } else if result.isEmpty {
            noResult(result)
                .padding(.top, 16)
        } else {
            if result.photoCount > 0 {
                SegmentPicker(options: ResultView.allCases, selection: $view, title: \.label)
                    // 고르는 중에 바꾸면 지도 범위 밖의 고른 사진이 빠진다.
                    .disabled(selection != nil)
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.top, 14)
                if let mapGrid { map(result, grid: mapGrid).padding(.top, 10) }
            }
            if !result.memos.isEmpty {
                memos(result)
                    .padding(.top, 16)
            }
            countRow(result, mapGrid: mapGrid)
                .padding(.top, 8)
            if !sections.isEmpty {
                PhotoGrid(
                    sections: sections, repository: repository, editCount: model.loader.appliedEditCount,
                    actions: .init(
                        open: { leave(to: .photo($0.id, in: sections.flatMap(\.cells).map(\.id), from: "검색")) },
                        toggleStack: { _ in }
                    ),
                    selection: $selection,
                    // 지도 아래 그리드는 지도와 함께 보는 범위의 사진이라 칸 크기를 바꾸지 않는다. 한 장씩 키우면 지도가 밀려 나간다.
                    isZoomable: mapGrid == nil
                )
            }
        }
    }

    private func chips(_ meanings: [SearchMeaning]) -> some View {
        FlowLayout(spacing: 6) {
            if let scope {
                let isOn = query.scopeId != nil
                FilterChip(
                    title: "\(scope.name) 안에서", spokenTitle: "\(scope.name) 안에서만 찾기",
                    prominence: isOn ? .selected : .normal, isSelected: isOn
                ) {
                    query.scopeId = isOn ? nil : scope.id
                }
                .padding(.vertical, -3)
            }
            ForEach(meanings) { meaning in
                let isOn = !query.offMeanings.contains(meaning.id)
                FilterChip(title: meaning.title, prominence: isOn ? .selected : .normal, isSelected: isOn) {
                    query.offMeanings.formSymmetricDifference([meaning.id])
                }
                .padding(.vertical, -3)
            }
        }
    }

    private func suggestionRow(_ suggestions: [SearchSuggestion], in result: SearchResult) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption("비슷한 이름으로 바꾸기")
            FlowLayout(spacing: 6) {
                ForEach(suggestions) { suggestion in
                    FilterChip(title: suggestion.name, prominence: .dashed, isSelected: false) {
                        query.text = result.text(replacing: suggestion.key, with: suggestion.name)
                    }
                    .padding(.vertical, -3)
                }
            }
        }
    }

    private func noResult(_ result: SearchResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(query.scopeId == nil ? "맞는 사진과 메모가 없어요" : "이 폴더와 하위 폴더에는 맞는 사진과 메모가 없어요")
                .font(Theme.Fonts.body.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
            if result.relaxations.isEmpty {
                caption("낱말을 짧게 줄이거나, 장소나 사람 이름만 써 보세요")
            } else {
                caption("이렇게 바꾸면 찾을 수 있어요")
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.relaxations) { relaxation in
                        Button(relaxation.title) { query = relaxation.change.applied(to: query) }
                            .buttonStyle(OutlineButtonStyle(height: 36))
                    }
                }
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    /// 커서를 남긴 채로 떠나면 돌아왔을 때 키보드가 다시 올라와 결과를 가린다.
    private func leave(to route: FolderRoute) {
        hideKeyboard()
        open(route)
    }

    /// 키보드만 내린다. 검색 막대를 끄면(`isSearching = false`) iOS가 검색어까지 지운다.
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func memos(_ result: SearchResult) -> some View {
        let shown = showsAllMemos ? result.memos : Array(result.memos.prefix(Self.memoPreviewCount))

        return VStack(alignment: .leading, spacing: 8) {
            Text("메모에서 찾음")
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .accessibilityAddTraits(.isHeader)
            ForEach(shown) { hit in
                Button {
                    if let day = hit.entry.day {
                        leave(to: .day(day))
                    } else if let photo = hit.entry.photo {
                        leave(to: .photo(photo.id, in: result.memoPhotoIds, from: "검색"))
                    }
                } label: {
                    MemoHitCard(hit: hit, folderPath: folderPath(of: hit.entry), repository: repository)
                }
                .buttonStyle(.plain)
                // 고르는 중에 다른 화면으로 가면 고르던 사진을 놓친다.
                .disabled(selection != nil)
            }
            if shown.count < result.memos.count {
                Button("메모 \(result.memos.count.countText)개 모두 보기") { showsAllMemos = true }
                    .buttonStyle(OutlineButtonStyle(height: 36))
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    private func folderPath(of entry: MemoEntry) -> String? {
        guard entry.day == nil, let tree = model.tree, let folder = entry.photo.flatMap({ tree.folder($0.folderId) })
        else { return nil }
        return tree.pathText(to: folder)
    }

    @ViewBuilder
    private func map(_ result: SearchResult, grid: SearchMapGrid) -> some View {
        if grid.hasLocatedPhotos {
            PhotoMap(
                photos: result.photos, version: mapVersion, framing: query,
                repository: repository, isLocked: selection != nil, shown: $shownPins
            ) { pin in
                leave(to: .photo(in: pin, from: "검색"))
            }
            .frame(height: Self.mapHeight)
            .padding(.horizontal, Theme.Spacing.screenMargin)
        } else {
            MessageText("찾은 사진에 위치가 없어서 지도에 올릴 수 없어요")
        }
    }

    private var mapVersion: MapVersion { MapVersion(query: query, editCount: model.loader.appliedEditCount) }

    private func countRow(_ result: SearchResult, mapGrid: SearchMapGrid?) -> some View {
        let hasSubfolders = query.scopeId.map { model.tree?.children(of: $0).isEmpty == false } ?? false
        let isMemoOnly = result.photoCount == 0
        let photoCount = mapGrid?.photoCount ?? result.photoCount
        let countText = if let mapGrid, !isMemoOnly {
            // 위치 없는 사진이 말없이 빠지면 검색 결과보다 적은 까닭을 모른다.
            PhotoPins.rangeText(photoCount)
                + (mapGrid.unlocatedCount > 0 ? " · 위치 없는 \(mapGrid.unlocatedCount.photoCountText) 빠짐" : "")
        } else {
            result.photoCount.photoCountText + (hasSubfolders ? " · 하위 폴더 포함" : "")
        }

        return HStack(spacing: 8) {
            Text(isMemoOnly ? Self.memoOnlyText : "→ \(countText)")
                .centeredMetaFont()
                .foregroundStyle(Theme.Colors.pencil)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(isMemoOnly ? Self.memoOnlyText : "사진 \(countText)")
            if photoCount > 0 {
                Button(selection == nil ? "선택" : "선택 취소") { selection = selection == nil ? PhotoSelection() : nil }
                    .buttonStyle(OutlineButtonStyle(height: 34, typeface: .meta))
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.Colors.pencil)
    }

    private static let memoOnlyText = "메모에만 있고, 모두 맞는 사진은 없어요"
    /// 시안의 지도 높이.
    private static let mapHeight: CGFloat = 270
    /// 메모가 많아도 사진까지 내려가기 쉽게 처음에는 이만큼만 보인다.
    private static let memoPreviewCount = 3
}

private struct MemoHitCard: View {
    let hit: MemoHit
    let folderPath: String?
    let repository: any PhotoRepository

    private static let thumbnailEdge: CGFloat = 52

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if let photo = hit.entry.photo {
                ThumbnailView(photoId: photo.id, editJson: photo.editJson, repository: repository)
                    .frame(width: Self.thumbnailEdge, height: Self.thumbnailEdge)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.excerpt.highlighted)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(3)
                Text(caption)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .card()
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// 사진 메모는 "2026.10.02 · 여행 / 2026.10 제주", 날짜 메모는 "그날 메모 · 2026.10.02"
    private var caption: String {
        guard hit.entry.day == nil, let photo = hit.entry.photo else { return hit.entry.caption }
        return [DayText.dotted(photo.localDay(of: photo.takenAt)), folderPath].compactMap(\.self).joined(separator: " · ")
    }
}

private extension MemoExcerpt {
    var highlighted: AttributedString {
        runs.reduce(into: AttributedString()) { text, run in
            var part = AttributedString(run.text)
            if run.isMatch { part.backgroundColor = Theme.Colors.accent }
            text += part
        }
    }
}

extension SearchResult {
    /// 한 낱말을 여러 뜻으로 찾고 있을 때의 안내. "애월 콩이"처럼 뜻이 하나씩이면 nil이다.
    func ambiguityNote(off: Set<SearchMeaning.ID>) -> String? {
        let word = words.first { $0.meanings.count { !off.contains($0.id) } > 1 }
        return word.map { "‘\($0.text)’의 뜻이 여러 가지예요. 아닌 칩은 눌러서 꺼 주세요" }
    }
}

/// 지도 모드에서 장 수 줄과 그리드가 쓰는 값.
struct SearchMapGrid {
    let sections: [PhotoGridSection]
    let photoCount: Int
    let unlocatedCount: Int
    let hasLocatedPhotos: Bool

    /// - 위치 있는 사진이 없으면 지도가 없어 다시 묶지 않으니, 핀을 보지 않고 0장으로 정한다.
    /// - 검색 조건이 다른 핀은 쓰지 않는다. 다시 묶을 때까지 비워 둔다.
    /// - 같은 조건에서 사진만 고친 동안에는 옛 핀을 쓴다. 비우면 "결과가 비면 선택을 푼다"는 규칙에 고르던 사진이 풀린다.
    /// - 장 수는 실제로 그린 칸으로 센다. 옛 핀에 든 사진이 결과에서 빠졌어도 장 수 줄과 그리드가 같다.
    init(
        result: SearchResult, shown: ShownPins<SearchScreen.MapVersion>?, version: SearchScreen.MapVersion,
        hiding: Set<Photo.ID> = []
    ) {
        let photos = result.photos
        let locatedCount = photos.count { $0.location != nil }
        hasLocatedPhotos = locatedCount > 0
        unlocatedCount = photos.count - locatedCount
        let pins = hasLocatedPhotos ? shown.flatMap { $0.version.query == version.query ? $0.pins : nil } : nil
        sections = pins.map { result.sections(onlyIn: $0.photoIds, hiding: hiding) } ?? []
        photoCount = sections.reduce(0) { $0 + $1.cells.count }
    }
}
