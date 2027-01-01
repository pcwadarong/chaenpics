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
    /// 앱이 같이 쓰는 인물 값(`RootView.people`). 여기서 연 사진 화면이 얼굴에 이름을 붙이고, 아래 알림이 되돌린다.
    /// 이 탭만 띄운 시험에서는 없다.
    @Environment(\.peopleModel) private var people

    init(repository: any PhotoRepository, editor: PhotoEditor) {
        self.repository = repository
        self.editor = editor
        _model = State(initialValue: CleanupModel(repository: repository, editor: editor))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                CleanupHome(model: model, repository: repository, editor: editor) { path.append($0) }
                    .screenTint()
                    // 막대는 숨겨도 제목은 남긴다. 들어간 화면의 뒤로 버튼과 길게 눌러 고르는 목록에 이 이름이 나온다.
                    .navigationTitle(AppTab.cleanup.label)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: CleanupRoute.self) { route in
                        destination(for: route).screenTint()
                    }
            }
            .barTint()
            // 사진 칸과 사진 화면이 같은 이름표를 써서, 사진 화면이 칸에서 커져 나오고 보던 사진의 칸으로 돌아간다.
            .photoZoomNamespace()
            // 화면 위에 떠서 뒤의 사진이 보이고 눌린다. 탭 막대나 사진 화면의 아래 막대 위에 놓인다.
            .floatingNotices {
                SaveNotices(editor: editor)
                if let message = model.failureMessage {
                    SaveNotice(message: message, buttonTitle: "다시 저장", action: model.retry, close: model.dismissFailures)
                        .id(message)
                }
                if model.isCopyFailureShown {
                    SaveNotice(
                        message: "똑같아 보이는 사진을 불러오지 못했어요", buttonTitle: "다시 시도",
                        action: model.reload, close: model.closeCopyFailure
                    )
                }
                if let dismissal = model.dismissal {
                    // 알림이 사라져도 "다시 추천 안 하기로 한 항목"에서 되돌릴 수 있어 잠깐만 띄운다.
                    TimedNotice(
                        id: dismissal, message: "\(dismissal.count.countText)개를 다시 추천 안 하기로 했어요",
                        buttonTitle: "되돌리기", action: model.undoDismissal, dismiss: { model.expireDismissal(dismissal) }
                    )
                    .id(dismissal)
                }
                BatchUndoNotice(editor: editor)
                // 여기서 연 사진 화면에서도 비슷한 사진 묶음을 바꾼다.
                SimilarNotices(editor: editor)
                TagDeletionUndoNotice(editor: editor) { model.loader.value?.fileName(of: $0) }
                if let people { PersonChangeNotices(editor: editor, model: people) }
            }
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
        // 보내지 못하면 다시 읽는다. 서버가 묶음이 달라졌다고 거절했으면(not_in_group) 옛 묶음이 남아 다시 골라도 같은 실패가 된다.
        .onChange(of: editor.batchSender.failures.count) { before, after in if after > before { model.reload() } }
    }

    @ViewBuilder
    private func destination(for route: CleanupRoute) -> some View {
        switch route {
        case .photo(let id, let photoIds, let origin):
            PhotoScreen(photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor)
        case .tag(let id):
            ConnectionsScreen(
                tagId: id, model: people ?? PeopleModel(repository: repository, editor: editor), repository: repository,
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

    /// 계산이 돌지 않는 빌드(UI 테스트)에는 없다.
    @Environment(AnalysisProgress.self) private var analysis: AnalysisProgress?
    @Environment(\.analysisLedger) private var ledger
    /// 사용자가 고른 분류. 비어서 보이지 않는 분류면 보이는 분류가 따로 정해진다(`CleanupModel.shownKind`).
    @State private var preferredKind = CleanupKind.largeVideo
    @State private var selection = CleanupSelection()
    @State private var trashTarget: BatchTarget?
    @State private var moveForm: MoveForm?
    /// 날짜 추천 항목마다 고른 추천의 근거 사진.
    @State private var dateChoices: [CleanupItem.ID: Photo.ID] = [:]
    @State private var dateTarget: BatchTarget?

    var body: some View {
        let itemsByKind = model.itemsByKind
        let visibleKinds = CleanupModel.visibleKinds(itemsByKind, isCopyListTruncated: model.isCopyListTruncated)
        let kind = CleanupModel.shownKind(preferring: preferredKind, among: visibleKinds)
        let items = itemsByKind[kind] ?? []

        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TabHeader(tab: .cleanup, amount: model.totalBytes?.savingText)
                    LoadableView(loader: model.loader, failureMessage: "정리할 사진을 불러오지 못했어요") { contents in
                        loaded(contents, kind: kind, items: items, itemsByKind: itemsByKind, visibleKinds: visibleKinds)
                    }
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.bottom, Theme.Spacing.screenMargin)
            }
            .refreshesLibrary()
            .background(SwipeBackEnabler())
            .screenBackground()
            if !selection.isEmpty {
                if kind == .dateSuggestion { dateBar(items) } else { bar(items) }
            }
        }
        // 정리 탭이 보이는 동안만 계산하고, 사진을 열거나 다른 탭으로 가면 멈춘다. 목록을 다시 읽거나 사진을 고치면 다시 맞춰 본다.
        .task(id: DateScanKey(loaded: model.loader.loadedCount, edits: model.loader.appliedEditCount)) {
            await model.scanDates(ledger: ledger)
        }
        .sheet(item: $moveForm) { form in
            MoveSheet(form: form) { selection.clear() }
                .onDisappear { if form.isUncertain { model.reload() } }
        }
        // 고른 것은 보이는 분류에만 둔다. 다른 분류에 남겨 두면 막대의 장 수에 보이지 않는 사진이 섞인다.
        .onChange(of: kind) { selection.clear() }
        // 저장 중이라 빠졌거나 다시 읽어 없어진 칸, 남길 사진이 바뀐 묶음은 고른 것에서 뺀다.
        .onChange(of: items) { selection.limit(to: items) }
        .selectsCleanupItems(selection)
    }

    private func loaded(
        _ contents: CleanupContents, kind: CleanupKind, items: [CleanupItem],
        itemsByKind: [CleanupKind: [CleanupItem]], visibleKinds: [CleanupKind]
    ) -> some View {
        let isAllPicked = selection.picksAll(of: items)

        return VStack(alignment: .leading, spacing: 0) {
            if visibleKinds.isEmpty {
                Text("정리할 것이 없어요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.pencil)
            } else {
                Text("정리하면 아낄 수 있는 용량이에요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                // 한 줄로 옆으로 넘겨 사진이 더 위에서 보이게 한다. 항목이 없는 분류는 카드를 두지 않는다.
                // 보던 분류가 비어 다른 분류로 옮겨 가면, 줄이 넘어가 있어도 그 카드가 보이게 가져온다.
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(visibleKinds, id: \.self) {
                                card($0, selected: kind, items: itemsByKind[$0] ?? []).id($0)
                            }
                        }
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: kind) { proxy.scrollTo(kind, anchor: .center) }
                }
                .padding(.horizontal, -Theme.Spacing.screenMargin)
                .padding(.top, 12)
                HStack(alignment: .center) {
                    Text("\(kind.title) · \(items.count.countText)\(kind.unit)")
                        .font(Theme.Fonts.label.weight(.bold))
                        .foregroundStyle(Theme.Colors.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    // 사본은 지울 사진을 미리 고르지 않는다. 모두 고르면 원본까지 골라진다.
                    if kind != .copyPair {
                        TextButton(isAllPicked ? "고르기 해제" : "모두 고르기") {
                            if isAllPicked { selection.clear() } else { selection.selectAll(items) }
                        }
                        .accessibilityHint(kind == .similarGroup ? "묶음마다 남길 사진은 빼고 골라요" : "")
                    }
                }
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .padding(.top, 12)
                .padding(.bottom, 4)
                // 다 봤는지 알 수 있게, 비슷한 사진을 찾으려고 남은 사진이 있는 동안만 보인다.
                if kind == .similarGroup, let remaining = analysis?.similarRemaining, remaining > 0 {
                    Text("사진 \(remaining.photoCountText)을 더 살펴보고 있어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
                if kind == .copyPair, model.isCopyListTruncated {
                    // 서버가 앞의 짝만 이었다. 묶음이 없으면 정리해도 더 나오지 않는다(한 묶음이 너무 크다).
                    Text(items.isEmpty ? "이어진 사진이 너무 많아 묶음을 보여 줄 수 없어요" : "정리하면 더 보여요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
                CleanupGrid(
                    items: items, selection: $selection, repository: repository, folderName: contents.folderName,
                    dateChoices: dateChoices, chooseDate: { dateChoices[$0.id] = $1.id }
                ) { photo, item in
                    openPhoto(photo, of: item, in: items)
                }
            }
            if !contents.temporaryTags.isEmpty {
                link("지울지 물을 임시 태그 \(contents.temporaryTags.count.countText)개", to: .temporaryTags)
                    .padding(.top, 12)
            }
            if !model.dismissedItems.isEmpty {
                link("다시 추천 안 하기로 한 항목 \(model.dismissedItems.count.countText)개", to: .dismissed)
            }
        }
    }

    private func bar(_ items: [CleanupItem]) -> some View {
        let removable = selection.removablePhotos(in: items)
        let isTooMany = removable.count > CleanupSelection.maxTrashCount
        let summary = "\(removable.count.photoCountText) 선택 · \(removable.reduce(0) { $0 + $1.bytes }.byteText)"

        return CleanupSelectionBar(
            summary: isTooMany ? "\(summary) · 한 번에 \(CleanupSelection.maxTrashCount.countText)장까지" : summary,
            clear: { selection.clear() }
        ) {
            SelectionBarButton(title: "다시 추천 안 함", spokenTitle: "고른 것 다시 추천 안 함") {
                let ids = selection.itemIds(in: items)
                selection.clear()
                Task { await model.setDismissed(true, ids) }
            }
            SelectionBarButton(title: "이동", spokenTitle: "고른 사진 이동", prominence: .accentOnBar) {
                moveForm = MoveForm(
                    photos: selection.movablePhotos(in: items), model: model, editor: editor,
                    homes: HomeLocationStore.live.homeCoordinates
                )
            }
            SelectionBarButton(title: "삭제", spokenTitle: "고른 사진 삭제", prominence: .destructive) {
                trashTarget = selection.trashTarget(in: items)
            }
            .disabled(isTooMany)
            // 확인하면 저장은 뒤에서 한다. 그동안 그 칸은 목록에서 빠지고, 실패는 알림이 맡는다(`CleanupModel.trashingIds`).
            .trashConfirmation($trashTarget) { target in
                editor.batchSender.send(BatchForm(target: target, editor: editor))
                selection.clear()
            }
        }
    }

    /// 날짜 추천의 막대. 지우거나 옮기지 않고, 다시 추천 안 함과 날짜 맞추기만 둔다.
    private func dateBar(_ items: [CleanupItem]) -> some View {
        let target = selection.dateTarget(in: items, choices: dateChoices)
        let count = target?.photos.count ?? 0
        let isTooMany = count > CleanupSelection.maxTrashCount
        let summary = "\(count.photoCountText) 선택"

        return CleanupSelectionBar(
            summary: isTooMany ? "\(summary) · 한 번에 \(CleanupSelection.maxTrashCount.countText)장까지" : summary,
            clear: { selection.clear() }
        ) {
            SelectionBarButton(title: "다시 추천 안 함", spokenTitle: "고른 것 다시 추천 안 함") {
                let ids = selection.itemIds(in: items)
                selection.clear()
                Task { await model.setDismissed(true, ids) }
            }
            SelectionBarButton(title: "날짜 맞추기", spokenTitle: "고른 사진 추천한 날로 날짜 맞추기", prominence: .accentOnBar) {
                dateTarget = target
            }
            // 고른 사진이 모두 이미 추천한 날이면 바꿀 것이 없다.
            .disabled(isTooMany || target?.changingPhotos.isEmpty != false)
            // 확인하면 저장은 뒤에서 한다. 그동안 그 줄은 목록에서 빠지고, 되돌리기와 실패는 아래 알림이 맡는다.
            .dateConfirmation($dateTarget) { target in
                editor.batchSender.send(BatchForm(target: target, editor: editor))
                selection.clear()
            }
        }
    }

    /// 한 장짜리 항목은 이 분류의 사진을 이어서 넘겨 보고, 묶음은 그 묶음 안에서만 넘긴다.
    /// 날짜 추천은 날짜를 바꿀 사진과 고른 근거 사진을 넘겨 가며 견준다(RAW 짝은 표지만).
    private func openPhoto(_ photo: Photo, of item: CleanupItem, in items: [CleanupItem]) {
        if item.id.kind == .dateSuggestion {
            let pair = [item.photos[0], item.chosenDateSuggestion(dateChoices[item.id]).evidence]
            return open(.photo(photo.id, in: pair.map(\.id), from: CleanupKind.dateSuggestion.title))
        }
        let photos = item.isGroup ? item.photos : items.flatMap(\.photos)
        open(.photo(photo.id, in: photos.map(\.id), from: AppTab.cleanup.label))
    }

    private func card(_ cardKind: CleanupKind, selected: CleanupKind, items: [CleanupItem]) -> some View {
        let isSelected = cardKind == selected
        // 날짜 추천은 지우지 않아 아낄 용량을 적지 않는다.
        let bytes = cardKind == .dateSuggestion ? "" : items.reduce(0) { $0 + $1.bytes }.savingText
        let description = "\(cardKind.summary) \(items.count.countText)\(cardKind.unit)"

        return Button { preferredKind = cardKind } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(cardKind.title).font(Theme.Fonts.cardTitle)
                    Spacer(minLength: 0)
                    Text(bytes).font(Theme.Fonts.meta())
                }
                Text(description).font(Theme.Fonts.caption)
            }
            .foregroundStyle(Theme.Colors.ink)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(minWidth: 136, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
            .card(fill: isSelected ? Theme.Colors.accent : Theme.Colors.surface)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([cardKind.title, description, bytes].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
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

/// 다시 추천 안 하기로 한 것을 모아 보고, 골라서 한 번에 되돌린다.
private struct DismissedCleanupScreen: View {
    let model: CleanupModel
    let repository: any PhotoRepository
    let open: (CleanupRoute) -> Void

    @State private var selection = CleanupSelection()

    private static let title = "다시 추천 안 함"

    var body: some View {
        let items = model.dismissedItems
        let isAllPicked = selection.picksAll(of: items)

        SubScreen(title: Self.title, meta: "\(items.count.countText)개") {
            EmptyView()
        } content: {
            LoadableView(loader: model.loader, failureMessage: "항목을 불러오지 못했어요") { contents in
                if items.isEmpty {
                    MessageText("다시 추천 안 하기로 한 항목이 없어요")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Spacer(minLength: 0)
                            TextButton(isAllPicked ? "고르기 해제" : "모두 고르기") {
                                if isAllPicked { selection.clear() } else { selection.selectAll(items) }
                            }
                        }
                        CleanupGrid(
                            items: items, selection: $selection, repository: repository, showsKind: true, folderName: contents.folderName
                        ) { photo, item in
                            open(.photo(photo.id, in: item.photos.map(\.id), from: Self.title))
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    .padding(.bottom, Theme.Spacing.screenMargin)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !selection.isEmpty {
                let ids = selection.itemIds(in: items)
                CleanupSelectionBar(summary: "\(ids.count.countText)개 선택", clear: { selection.clear() }) {
                    SelectionBarButton(title: "다시 추천하기", spokenTitle: "고른 것 다시 추천하기", prominence: .accentOnBar) {
                        selection.clear()
                        Task { await model.setDismissed(false, ids) }
                    }
                }
            }
        }
        .onChange(of: items) { selection.limit(to: items) }
        .selectsCleanupItems(selection)
    }
}

/// 정리 탭이 날짜 추천을 다시 맞춰 볼 때. 목록을 새로 읽었거나 저장한 수정을 반영했을 때다.
private struct DateScanKey: Hashable {
    let loaded: Int
    let edits: Int
}

private extension View {
    /// "날짜 맞추기"의 장 수 확인. 삭제 확인(`trashConfirmation`)처럼 버튼에서 나온 작은 창이고, 바깥을 누르면 아무것도 하지 않는다.
    /// 대상은 창을 연 순간의 것으로 정해 둔다. 사진마다 날이 달라 날짜는 적지 않고, 줄마다 보인 날로 간다는 것만 적는다.
    func dateConfirmation(_ target: Binding<BatchTarget?>, confirm: @escaping (BatchTarget) -> Void) -> some View {
        confirmationDialog(
            "날짜 맞추기", isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            titleVisibility: .hidden, presenting: target.wrappedValue
        ) { target in
            Button("사진 \(target.changingPhotos.count.photoCountText) 날짜 맞추기") { confirm(target) }
        } message: { _ in
            Text("사진마다 고른 추천 날짜로 바꿔요. 시각은 그대로예요.")
        }
    }

    /// 고르는 동안 하단 탭을 숨겨 그 자리에 막대를 둔다. 다른 화면으로 가면 탭을 다시 보인다.
    func selectsCleanupItems(_ selection: CleanupSelection) -> some View {
        modifier(CleanupSelecting(isSelecting: !selection.isEmpty))
    }
}

private struct CleanupSelecting: ViewModifier {
    let isSelecting: Bool

    @Environment(\.isSelectingPhotos) private var isSelectingPhotos

    func body(content: Content) -> some View {
        content
            // 정리 항목은 고른 것이 있을 때만 고르는 중이라 두 값이 같다.
            .onChange(of: isSelecting) { isSelectingPhotos.wrappedValue = isSelecting }
            // 고르는 화면만 값을 바꾼다(`PhotoSelecting`과 같다). 탭을 옮길 때 고르지 않던 탭이 늦게 사라지며
            // 돌아온 탭의 고르는 중을 끄지 않게 한다.
            .onAppear { if isSelecting { isSelectingPhotos.wrappedValue = true } }
            .onDisappear { if isSelecting { isSelectingPhotos.wrappedValue = false } }
            .recordsPicks(isSelecting)
    }
}

extension CleanupKind {
    var title: String {
        switch self {
        case .largeVideo: "큰 동영상"
        case .similarGroup: "비슷한 사진"
        case .copyPair: "똑같아 보이는 사진"
        case .screenshot: "스크린샷"
        case .blogWaiting: "블로그 대기"
        case .blurry: "흐린 사진"
        case .dateSuggestion: "날짜 추천"
        }
    }

    fileprivate var summary: String {
        switch self {
        case .largeVideo: "1분 넘는 영상"
        case .similarGroup: "30분 안에 찍음"
        case .copyPair: "날짜가 다른 같은 사진"
        case .screenshot: "화면 녹화 포함"
        case .blogWaiting: "가져온 지 30일 넘음"
        case .blurry: "흔들림·초점 나감"
        case .dateSuggestion: "날짜를 짐작한 사진"
        }
    }

    fileprivate var unit: String {
        switch self {
        case .largeVideo: "개"
        case .similarGroup, .copyPair: "묶음"
        case .screenshot, .blogWaiting, .blurry, .dateSuggestion: "장"
        }
    }
}

private extension Int {
    /// 정리할 것이 없으면 "0.0KB" 대신 "0KB"로 쓴다.
    var savingText: String { self == 0 ? "0KB" : byteText }
}
