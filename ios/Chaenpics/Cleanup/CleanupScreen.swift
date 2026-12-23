import SwiftUI

enum CleanupRoute: Hashable {
    case photo(Photo.ID, in: [Photo.ID], from: String)
    /// 사진 정보의 태그에서 여는 연결 보기.
    case tag(Tag.ID)
    case dismissed
    case temporaryTags
}

struct CleanupScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @State private var path: [CleanupRoute] = []
    @State private var model: CleanupModel

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        self.editor = editor
        _model = State(initialValue: CleanupModel(repository: repository, editor: editor))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                CleanupHome(model: model, repository: repository, editor: editor) { path.append($0) }
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: CleanupRoute.self) { route in
                        destination(for: route)
                            .toolbar(.hidden, for: .navigationBar)
                    }
            }
            // 탭 막대에 가리지 않게 알림이 떠 있을 때만 그 높이만큼 올린다.
            VStack(spacing: 0) {
                SaveNotices(editor: editor)
                if let message = model.failureMessage {
                    SaveNotice(message: message, buttonTitle: "다시 저장", action: model.retry, close: model.dismissFailures)
                        .id(message)
                }
                BatchUndoNotice(editor: editor)
                // 여기서 연 사진 화면에서도 비슷한 사진 묶음을 바꾼다.
                SimilarNotices(editor: editor)
                TagDeletionUndoNotice(editor: editor) { model.loader.value?.fileName(of: $0) }
            }
            .clearsTabBar()
        }
        .environment(\.returnToDepth) { depth in
            path.removeLast(max(path.count - depth, 0))
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
    }

    @ViewBuilder
    private func destination(for route: CleanupRoute) -> some View {
        switch route {
        case .photo(let id, let photoIds, let origin):
            PhotoScreen(photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor)
        case .tag(let id):
            ConnectionsScreen(
                tagId: id, origin: .photoInfo, model: PeopleModel(repository: repository, editor: editor), repository: repository,
                open: { path.append(.photo($0, in: $1, from: $2)) }
            )
        case .dismissed:
            DismissedCleanupScreen(model: model, repository: repository) { path.append($0) }
        case .temporaryTags:
            TemporaryTagsScreen(model: model, editor: editor)
        }
    }
}

private struct CleanupHome: View {
    let model: CleanupModel
    let repository: any PhotoRepository
    let editor: PhotoEditor
    let open: (CleanupRoute) -> Void

    @State private var kind = CleanupKind.largeVideo
    @State private var trashForm: BatchForm?
    @State private var moveForm: MoveForm?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: .cleanup, amount: model.loader.value?.totalBytes.savingText)
                LoadableView(loader: model.loader, failureMessage: "정리할 사진을 불러오지 못했어요", content: loaded)
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .background(SwipeBackEnabler())
        .screenBackground()
        .sheet(item: $trashForm) { form in
            BatchSheet(form: form) {}
                .onDisappear { if form.isUncertain { model.reload() } }
        }
        .sheet(item: $moveForm) { form in
            MoveSheet(form: form) {}
                .onDisappear { if form.isUncertain { model.reload() } }
        }
    }

    private func loaded(_ contents: CleanupContents) -> some View {
        let items = contents.items(kind)

        return VStack(alignment: .leading, spacing: 0) {
            Text("정리하면 아낄 수 있는 용량이에요")
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: 6), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2
                ),
                spacing: 6
            ) {
                ForEach(CleanupKind.allCases, id: \.self) { card($0, items: contents.items($0)) }
            }
            .padding(.top, 16)
            HStack(alignment: .firstTextBaseline) {
                Text("\(kind.title) · \(items.count.countText)\(kind.unit)")
                    .font(Theme.Fonts.label.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text("큰 순서")
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .padding(.top, 20)
            .padding(.bottom, 8)
            if items.isEmpty {
                Text("지금은 정리할 것이 없어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            LazyVStack(spacing: 6) {
                ForEach(items) { item in
                    CleanupRow(item: item, repository: repository, open: { openPhoto($0, of: item, in: items) }) {
                        actions(item)
                    }
                }
            }
            if !contents.temporaryTags.isEmpty {
                link("지울지 물을 임시 태그 \(contents.temporaryTags.count.countText)개", to: .temporaryTags)
                    .padding(.top, 12)
            }
            if !contents.dismissedItems.isEmpty {
                link("다시 추천 안 하기로 한 항목 \(contents.dismissedItems.count.countText)개", to: .dismissed)
            }
        }
    }

    /// 한 장짜리 항목은 이 분류의 사진을 이어서 넘겨 보고, 묶음은 그 묶음 안에서만 넘긴다.
    private func openPhoto(_ photo: Photo, of item: CleanupItem, in items: [CleanupItem]) {
        let photos = item.id.kind == .similarGroup ? item.photos : items.flatMap(\.photos)
        open(.photo(photo.id, in: photos.map(\.id), from: AppTab.cleanup.label))
    }

    private func card(_ cardKind: CleanupKind, items: [CleanupItem]) -> some View {
        let isSelected = cardKind == kind
        let bytes = items.reduce(0) { $0 + $1.bytes }.savingText
        let description = "\(cardKind.summary) \(items.count.countText)\(cardKind.unit)"

        return Button { kind = cardKind } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(cardKind.title).font(Theme.Fonts.cardTitle)
                    Spacer(minLength: 0)
                    Text(bytes).font(Theme.Fonts.meta())
                }
                Text(description).font(Theme.Fonts.caption)
            }
            .foregroundStyle(Theme.Colors.ink)
            .lineLimit(1)
            .shrinksToMinimum(from: .regular)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
            .outlined(fill: isSelected ? Theme.Colors.accent : Theme.Colors.white)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(cardKind.title), \(description), \(bytes)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func actions(_ item: CleanupItem) -> some View {
        let isSaving = model.savingIds.contains(item.id)

        CleanupRowButton(title: isSaving ? "저장하는 중" : "다시 추천 안 함", item: item) {
            Task { await model.setDismissed(true, item.id) }
        }
        .disabled(isSaving)
        CleanupRowButton(title: "이동", item: item) {
            moveForm = MoveForm(
                photos: item.movablePhotos, model: model, editor: editor, home: HomeLocationStore.live.home?.coordinate
            )
        }
        .disabled(isSaving)
        CleanupRowButton(
            title: item.photos.count == 1 ? "삭제" : "\(item.removablePhotos.count.photoCountText) 삭제", item: item,
            color: Theme.Colors.red
        ) {
            trashForm = BatchForm(target: item.trashTarget, editor: editor)
        }
        .disabled(isSaving)
    }

    private func link(_ title: String, to route: CleanupRoute) -> some View {
        Button { open(route) } label: {
            HStack(spacing: 8) {
                Text(title)
                    .font(Theme.Fonts.caption)
                Spacer(minLength: 0)
                Text("보기 →")
                    .centeredMetaFont()
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Theme.Colors.pencil)
            .frame(minHeight: Theme.Spacing.minTouchTarget)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// 다시 추천 안 하기로 한 것을 모아 보고 되돌린다.
private struct DismissedCleanupScreen: View {
    let model: CleanupModel
    let repository: any PhotoRepository
    let open: (CleanupRoute) -> Void

    private static let title = "다시 추천 안 함"

    var body: some View {
        let items = model.loader.value?.dismissedItems ?? []

        SubScreen(title: Self.title, tab: .cleanup, meta: "\(items.count.countText)개") {
            EmptyView()
        } content: {
            LoadableView(loader: model.loader, failureMessage: "항목을 불러오지 못했어요") { _ in
                if items.isEmpty {
                    MessageText("다시 추천 안 하기로 한 항목이 없어요")
                } else {
                    LazyVStack(spacing: 6) {
                        ForEach(items) { item in
                            CleanupRow(item: item, repository: repository, showsKind: true, open: { photo in
                                open(.photo(photo.id, in: item.photos.map(\.id), from: Self.title))
                            }) {
                                let isSaving = model.savingIds.contains(item.id)
                                CleanupRowButton(title: isSaving ? "저장하는 중" : "다시 추천하기", item: item) {
                                    Task { await model.setDismissed(false, item.id) }
                                }
                                .disabled(isSaving)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
        }
    }
}

/// 사진과 날짜, 용량, 할 일. 묶음이면 남길 사진과 지울 사진을 모두 보여준다.
private struct CleanupRow<Actions: View>: View {
    let item: CleanupItem
    let repository: any PhotoRepository
    /// 여러 분류가 섞인 목록에서 어느 분류인지 적는다.
    var showsKind = false
    let open: (Photo) -> Void
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let thumbnailWidth: CGFloat = 76

    var body: some View {
        let isGroup = item.keptPhoto != nil
        let layout = isGroup || dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))

        layout {
            if isGroup {
                ScrollView(.horizontal) {
                    HStack(spacing: Theme.Spacing.photoGrid) { ForEach(item.photos) { thumbnail($0) } }
                }
                .scrollIndicators(.hidden)
                .frame(height: thumbnailWidth)
                Theme.Colors.ink.frame(height: Theme.Shape.outline)
            } else if let photo = item.photos.first {
                thumbnail(photo)
                    .frame(height: dynamicTypeSize.isAccessibilitySize ? thumbnailWidth : nil)
                if !dynamicTypeSize.isAccessibilitySize { Theme.Colors.ink.frame(width: Theme.Shape.outline) }
            }
            VStack(spacing: 0) {
                details
                Theme.Colors.line.frame(height: Theme.Shape.divider)
                buttons
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .outlined()
    }

    private var details: some View {
        AdaptiveStack(spacing: 8) {
            Text(([showsKind ? item.id.kind.title : nil, item.dayText]).compactMap(\.self).joined(separator: " · "))
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(item.keptPhoto == nil ? item.bytes.byteText : "1장 남기고 \(item.bytes.byteText)")
        }
        .font(Theme.Fonts.meta())
        .foregroundStyle(Theme.Colors.ink)
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var buttons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        return layout { actions }
    }

    /// 그리드의 칸처럼 RAW와 JPEG 묶음이면 "RAW"를 붙인다. 비슷한 사진 묶음에서는 짝이 함께 지워지거나 남는다는 표시다.
    private func badgeText(_ photo: Photo) -> String? {
        let parts = [photo.duration?.clockText, isPaired(photo) ? "RAW" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func isPaired(_ photo: Photo) -> Bool { item.isRawPair || item.hasPairedPhoto(photo) }

    private func thumbnail(_ photo: Photo) -> some View {
        Button { open(photo) } label: {
            ThumbnailView(photoId: photo.id, repository: repository)
                .frame(width: thumbnailWidth)
                .overlay(alignment: .bottomLeading) {
                    if let badge = badgeText(photo) { MetaBadge(text: badge).padding(4) }
                }
                .overlay(alignment: .topLeading) {
                    if item.isKept(photo) {
                        Text("남김")
                            .font(Theme.Fonts.caption.weight(.bold))
                            .foregroundStyle(Theme.Colors.ink)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Theme.Colors.accent)
                    }
                }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // 칸의 크기가 그대로라 표시도 그만큼만 커진다.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityLabel([
            photo.spokenSummary, photo.duration?.spokenText, item.hasPairedPhoto(photo) ? "RAW와 JPEG" : nil,
            item.isKept(photo) ? "남길 사진" : nil,
        ].compactMap(\.self).joined(separator: ", "))
        .accessibilityHint("크게 보기")
    }
}

/// 줄 아래쪽에 같은 폭으로 놓는 버튼. 옆 버튼과는 얇은 선으로 나눈다.
private struct CleanupRowButton: View {
    let title: String
    let item: CleanupItem
    var color = Theme.Colors.ink
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(color)
                .lineLimit(1)
                .shrinksToMinimum(from: .footnote)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.4)
        .overlay(alignment: .trailing) { Theme.Colors.line.frame(width: Theme.Shape.divider) }
        .accessibilityLabel("\(title), \(item.spokenSummary)")
    }
}

private extension CleanupItem {
    var dayText: String { photos.first.map { DayText.dotted($0.localDay(of: $0.takenAt)) } ?? "" }

    var spokenSummary: String {
        let photo = photos.first?.spokenSummary ?? ""
        if isRawPair { return "RAW와 JPEG, \(photo)" }
        return keptPhoto == nil ? photo : "묶음 \(photos.count.photoCountText), \(photo)"
    }
}

extension CleanupKind {
    var title: String {
        switch self {
        case .largeVideo: "큰 동영상"
        case .similarGroup: "비슷한 사진"
        case .screenshot: "스크린샷"
        case .blogWaiting: "블로그 다 씀?"
        case .blurry: "흐린 사진"
        }
    }

    fileprivate var summary: String {
        switch self {
        case .largeVideo: "1분 넘는 영상"
        case .similarGroup: "연사·재저장"
        case .screenshot: "화면 녹화 포함"
        case .blogWaiting: "가져온 지 30일 넘음"
        case .blurry: "흔들림·초점 나감"
        }
    }

    fileprivate var unit: String {
        switch self {
        case .largeVideo: "개"
        case .similarGroup: "묶음"
        case .screenshot, .blogWaiting, .blurry: "장"
        }
    }
}

private extension Int {
    /// 정리할 것이 없으면 "0.0KB" 대신 "0KB"로 쓴다.
    var savingText: String { self == 0 ? "0KB" : byteText }
}
