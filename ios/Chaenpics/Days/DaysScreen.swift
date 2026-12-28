import SwiftUI

/// 찍은 날로 훑어보는 화면. 연, 월, 주는 사진을 늘어놓고, 달력은 날짜를 골라 그날의 사진과 메모를 본다.
struct DaysScreen: View {
    enum Mode: CaseIterable {
        case year, month, week, calendar

        var label: String {
            switch self {
            case .year: "연"
            case .month: "월"
            case .week: "주"
            case .calendar: "달력"
            }
        }

        var unit: DayPeriod.Unit {
            switch self {
            case .year: .year
            case .month, .calendar: .month
            case .week: .week
            }
        }
    }

    /// 탭의 첫 화면인지, 메모나 검색에서 하루를 눌러 쌓은 화면인지. 머리 모양과 뒤로가기가 다르다.
    enum Placement {
        case tab, pushed
    }

    /// 여기서 연 사진 화면의 뒤로 버튼에 쓰는 이름.
    static let origin = AppTab.days.label

    let repository: any PhotoRepository
    let editor: PhotoEditor
    let placement: Placement
    /// 다른 탭에서 보러 온 사진. 목록을 읽은 뒤에 그날로 간다.
    let reveal: DaysReveal?
    /// 누른 사진과, 사진 화면에서 넘길 순서.
    let open: (Photo.ID, [Photo.ID]) -> Void

    @State private var model: DaysModel
    @State private var mode = Mode.calendar
    /// 달력에서 고른 날. 다른 보기로 바꾸면 이 날이 든 기간을 보여준다. 처음 읽은 뒤에 정한다.
    @State private var date: Date?
    /// 시트를 연 순간의 날짜를 들고 있어서, 뒤의 달력이 달라져도 처음 고른 날에 저장한다.
    @State private var editedMemo: AttachmentTarget<Memo>?
    /// 고르는 중이 아니면 nil이다. 기간이나 보기를 바꾸면 보이지 않게 된 사진은 빠진다(`selectsPhotos`).
    @State private var selection: PhotoSelection?
    /// 달력에서 고른 날의 사진을 "+n"으로 접지 않고 모두 보이는지. 날을 바꾸면 다시 접는다.
    @State private var showsWholeDay = false
    /// 마지막으로 만든 보이는 사진. 고르는 동안 화면을 다시 그릴 때마다 1만 장을 날짜로 다시 묶지 않는다.
    @State private var shownCache = ShownCache()
    /// 목록을 읽기 전에 온 사진. 읽으면 그날로 간다.
    @State private var pendingReveal: DaysReveal?
    /// 그리드가 스크롤해 보여 줄 사진. 스크롤하면 비워서, 보기를 바꿔 그리드를 새로 만들 때 다시 스크롤하지 않는다.
    @State private var gridReveal: GridReveal?
    /// 받아 둔 목록에서 사진을 못 찾아 읽기가 끝나기를 기다리는 중. 끝나면 한 번 더 찾고, 그래도 없으면 버린다.
    @State private var revealAwaitsLoad = false

    /// `date`를 정하면 그날부터 보여준다.
    init(
        date: Date? = nil, placement: Placement = .pushed, reveal: DaysReveal? = nil,
        repository: any PhotoRepository, editor: PhotoEditor,
        open: @escaping (Photo.ID, [Photo.ID]) -> Void
    ) {
        _date = State(initialValue: date)
        self.placement = placement
        self.reveal = reveal
        self.repository = repository
        self.editor = editor
        self.open = open
        _model = State(initialValue: DaysModel(repository: repository, editor: editor))
    }

    var body: some View {
        let library = model.loader.value
        let shownDate = library.flatMap { date ?? $0.days.latestDate }
        // 옮긴 사진은 날짜가 그대로라 남기고, 휴지통으로 보내는 사진만 바로 뺀다.
        let trashing = editor.batchSender.trashingIds(shownEditCount: model.loader.appliedEditCount)
        let shown = library.flatMap { library in
            shownDate.map { date in
                shownCache.value(for: .init(
                    revision: library.revision, mode: mode, date: date,
                    showsWholeDay: showsWholeDay, trashing: trashing
                )) { shownPhotos(library.days, date: date, hiding: trashing) }
            }
        }

        PhotoSelectionArea(
            selection: $selection, cells: shown?.cells ?? [], destinations: model, editor: editor, repository: repository,
            tagForm: { photos in
                library.map { BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: editor) }
            },
            reload: model.loader.load
        ) {
            frame(photoCount: library?.days.photoCount, canSelect: selection != nil || shown?.cells.isEmpty == false) {
                LoadableView(loader: model.loader, failureMessage: "사진을 불러오지 못했어요") { library in
                    if let shownDate, let shown {
                        loaded(library.days, date: shownDate, shown: shown)
                            // 사진의 날짜를 바꿔 마지막 날이 달라져도 보던 날에 머문다.
                            // 다른 탭에서 보러 온 사진의 날을 먼저 정했으면 그 날을 둔다.
                            .onAppear { if self.date == nil { self.date = shownDate } }
                    } else {
                        MessageText("아직 사진이 없어요")
                    }
                }
            }
        }
        // 고른 날이 바뀌면 그날 칸을 새로 만들어서, 거기에 달면 쓰던 시트가 닫힌다.
        .sheet(item: $editedMemo) { MemoSheet(target: $0, editor: editor) { Task { await model.loader.load() } } }
        .onChange(of: date) { showsWholeDay = false }
        .onChange(of: reveal, initial: true) {
            pendingReveal = reveal
            revealAwaitsLoad = false
            showPendingReveal()
        }
        .onChange(of: library?.revision) { showPendingReveal() }
        .onChange(of: model.loader.isLoading) { _, isLoading in
            guard !isLoading, revealAwaitsLoad else { return }
            revealAwaitsLoad = false
            showPendingReveal(isLastTry: true)
        }
    }

    /// 보러 온 사진의 날로 가서, 그 사진이 든 그리드를 보여 준다.
    /// 탭을 이미 연 뒤에 생긴 사진은 받아 둔 목록에 없다. 탭이 나타나며 시작한 읽기(없으면 새로 시작한 읽기)가 끝난 뒤
    /// 한 번 더 찾고, 그래도 없으면(휴지통에 갔으면) 보던 자리에 머문다.
    private func showPendingReveal(isLastTry: Bool = false) {
        guard let reveal = pendingReveal else { return }
        // 다른 탭에서 방금 바꾼 날짜는 탭이 나타나며 반영하는데, 그보다 먼저 불릴 수 있어 여기서도 반영한다.
        model.loader.applySavedEdits()
        guard let days = model.loader.value?.days else { return }
        guard let day = days.date(of: reveal.photoId) else {
            if isLastTry {
                pendingReveal = nil
            } else if !revealAwaitsLoad {
                revealAwaitsLoad = true
                if !model.loader.isLoading { Task { await model.loader.load() } }
            }
            return
        }
        pendingReveal = nil
        revealAwaitsLoad = false
        selection = nil
        date = day
        mode = mode.revealing
        gridReveal = GridReveal(photoId: reveal.photoId)
    }

    /// 지금 보기에서 보이는 사진. 연, 월, 주는 그리드의 날짜들이고, 달력은 고른 날의 칸 중 접지 않은 것이다.
    private func shownPhotos(_ days: PhotoDays, date: Date, hiding trashing: Set<Photo.ID>) -> ShownPhotos {
        guard mode == .calendar else {
            return ShownPhotos(sections: days.sections(in: DayPeriod(mode.unit, containing: date)).hiding(trashing))
        }
        let cells = PhotoGridCell.cells(days.day(date).photos).filter { !trashing.contains($0.photo.id) }
        let folds = !showsWholeDay && cells.count > DayPanel.columnCount
        let dayCells = folds ? Array(cells.prefix(DayPanel.columnCount - 1)) : cells
        return ShownPhotos(dayCells: dayCells, foldedCount: cells.count - dayCells.count)
    }

    private func loaded(_ days: PhotoDays, date: Date, shown: ShownPhotos) -> some View {
        let period = DayPeriod(mode.unit, containing: date)
        let day = days.day(date)

        return VStack(alignment: .leading, spacing: 0) {
            SegmentPicker(options: Mode.allCases, selection: $mode, title: \.label)
                .padding(.horizontal, Theme.Spacing.screenMargin)
            periodRow(period, in: days)
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.vertical, 12)
            if mode == .calendar {
                DayCalendar(month: period, days: days, selected: date, repository: repository) { self.date = $0 }
                DayPanel(
                    day: day,
                    cells: shown.dayCells,
                    foldedCount: shown.foldedCount,
                    selection: $selection,
                    removedMemo: editor.lastRemoved(.memo, of: day.owner),
                    repository: repository,
                    open: { open($0.id, day.photos.map(\.id)) },
                    showAll: { showsWholeDay = true },
                    editMemo: { editedMemo = AttachmentTarget(owner: day.owner, item: $0, items: day.memos) },
                    undoRemoval: { removed in Task { await editor.undo(removed) } }
                )
                .id(date)
                .padding(.top, 14)
            } else {
                photos(shown.sections, unit: period.unit)
            }
        }
    }

    private func periodRow(_ period: DayPeriod, in days: PhotoDays) -> some View {
        // 달력에서는 사진이 없는 달에도 메모를 쓸 수 있어 끝없이 넘긴다.
        let isEndless = mode == .calendar

        return HStack(spacing: 8) {
            stepButton("◀", to: period.previous, label: "이전 \(period.unit.name)", in: days)
                .disabled(!isEndless && !days.hasDays(before: period))
            Text(period.title)
                .centeredMetaFont(.xLarge)
                .foregroundStyle(Theme.Colors.ink)
                .lineLimit(1)
                .shrinksToMinimum(from: .xLarge)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            stepButton("▶", to: period.next, label: "다음 \(period.unit.name)", in: days)
                .disabled(!isEndless && !days.hasDays(after: period))
        }
    }

    private func stepButton(_ symbol: String, to period: DayPeriod, label: String, in days: PhotoDays) -> some View {
        Button {
            date = days.landingDate(in: period)
        } label: {
            // 글자 모양을 정하지 않으면 iOS가 파란 이모지로 그린다.
            Text(symbol + "\u{FE0E}").accessibilityLabel(label)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
    }

    @ViewBuilder
    private func photos(_ sections: [PhotoGridSection], unit: DayPeriod.Unit) -> some View {
        if sections.isEmpty {
            MessageText("이 \(unit.name)에 찍은 사진이 없어요")
        } else {
            let photoIds = sections.flatMap(\.cells).map(\.id)

            PhotoGrid(
                sections: sections,
                repository: repository,
                editCount: model.loader.appliedEditCount,
                actions: .init(open: { open($0.id, photoIds) }, toggleStack: { _ in }),
                selection: $selection,
                reveal: gridReveal,
                revealed: { gridReveal = nil }
            )
        }
    }

    /// 탭의 첫 화면은 다른 탭처럼 큰 탭 머리, 쌓은 화면은 뒤로 버튼이 있는 막대다. 고르기 버튼과 장 수는 둘 다 같다.
    @ViewBuilder
    private func frame(photoCount: Int?, canSelect: Bool, @ViewBuilder content: () -> some View) -> some View {
        let select = SelectToggle(selection: $selection).disabled(!canSelect)
        switch placement {
        case .tab:
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        TabHeader(tab: .days) { select.buttonStyle(.headerIcon) }
                        if let photoCount {
                            Text(photoCount.photoCountText)
                                .font(Theme.Fonts.meta())
                                .foregroundStyle(Theme.Colors.pencil)
                        }
                    }
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                    content()
                        .padding(.top, 16)
                }
                .padding(.bottom, Theme.Spacing.screenMargin)
            }
            .refreshesLibrary()
            .background(SwipeBackEnabler())
            .screenBackground()
        case .pushed:
            SubScreen(title: Self.origin, meta: photoCount?.photoCountText) { select } content: { content() }
        }
    }
}

/// 보이는 사진을 정하는 값이 그대로면 전에 만든 것을 쓴다. 값만 들고 화면을 다시 그리게 하지 않는다.
private final class ShownCache {
    struct Key: Equatable {
        let revision: UUID
        let mode: DaysScreen.Mode
        let date: Date
        let showsWholeDay: Bool
        let trashing: Set<Photo.ID>
    }

    private var key: Key?
    private var shown: ShownPhotos?

    func value(for key: Key, make: () -> ShownPhotos) -> ShownPhotos {
        if key == self.key, let shown { return shown }
        let made = make()
        self.key = key
        shown = made
        return made
    }
}

/// 지금 보기에서 보이는 사진.
private struct ShownPhotos {
    /// 연, 월, 주의 그리드.
    var sections: [PhotoGridSection] = []
    /// 달력에서 고른 날의 보이는 칸.
    var dayCells: [PhotoGridCell] = []
    /// "+n"으로 접은 칸 수.
    var foldedCount = 0

    /// 고를 수 있는 칸. 여기서 빠진 사진은 고른 것에서도 빠진다. 한 번만 만들어 두어 비교할 때 같은 저장소를 본다.
    let cells: [PhotoGridCell]

    init(sections: [PhotoGridSection] = [], dayCells: [PhotoGridCell] = [], foldedCount: Int = 0) {
        self.sections = sections
        self.dayCells = dayCells
        self.foldedCount = foldedCount
        cells = sections.isEmpty ? dayCells : sections.flatMap(\.cells)
    }
}

/// 한 달. 칸마다 그날의 대표 사진을 둔다.
private struct DayCalendar: View {
    let month: DayPeriod
    let days: PhotoDays
    let selected: Date
    let repository: any PhotoRepository
    let select: (Date) -> Void

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 7)
    private static let cellHeight: CGFloat = 54
    /// 칸의 크기는 그대로라, 이보다 키우면 날짜가 사진을 다 가린다.
    private static let cellTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        let daysByDate = Dictionary(uniqueKeysWithValues: days.days.filter { month.contains($0.date) }.map { ($0.date, $0) })

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.Spacing.photoGrid) {
                ForEach(["일", "월", "화", "수", "목", "금", "토"], id: \.self) {
                    Text($0).frame(maxWidth: .infinity)
                }
            }
            .font(Theme.Fonts.meta(.small))
            .foregroundStyle(Theme.Colors.pencil)
            .padding(.bottom, 4)
            .accessibilityHidden(true)
            LazyVGrid(columns: Self.columns, spacing: Theme.Spacing.photoGrid) {
                ForEach(0..<month.leadingBlankCount, id: \.self) { _ in Color.clear.accessibilityHidden(true) }
                ForEach(month.days, id: \.self) { date in
                    cell(daysByDate[date] ?? PhotoDays.Day(date: date, photos: [], memos: []))
                }
            }
            HStack(spacing: 12) {
                Text("칸 = 그날 대표 사진")
                Text("■ = 메모 있음")
            }
            .font(Theme.Fonts.meta(.small))
            .foregroundStyle(Theme.Colors.pencil)
            .padding(.top, 8)
            .accessibilityHidden(true)
        }
        .dynamicTypeSize(Self.cellTypeSizes)
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    private func cell(_ day: PhotoDays.Day) -> some View {
        let isSelected = day.date == selected

        return Button {
            select(day.date)
        } label: {
            ZStack {
                if let cover = day.cover {
                    ThumbnailView(photoId: cover.id, editJson: cover.editJson, repository: repository)
                } else {
                    Theme.Colors.white
                        .overlay { Rectangle().strokeBorder(Theme.Colors.softEdge, lineWidth: Theme.Shape.softEdge) }
                }
            }
            .frame(height: Self.cellHeight)
            .overlay { if isSelected { SelectionRing() } }
            .overlay(alignment: .topLeading) {
                Text("\(Calendar.gmtDays.component(.day, from: day.date))")
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.ink)
                    .padding(.horizontal, 2)
                    .background(day.cover == nil ? .clear : Theme.Colors.white)
                    .padding(isSelected ? SelectionRing.width : 3)
            }
            .overlay(alignment: .bottomTrailing) {
                if !day.memos.isEmpty {
                    Theme.Colors.ink
                        .frame(width: 7, height: 7)
                        .border(Theme.Colors.white, width: Theme.Shape.divider)
                        .padding(isSelected ? SelectionRing.width : 3)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(day.spokenSummary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 고른 날. 밝은 사진에서도 보이게 메인 색 안쪽에 잉크 선을 더한다.
private struct SelectionRing: View {
    private static let accentWidth: CGFloat = 2
    static let width = accentWidth + Theme.Shape.outline

    var body: some View {
        Rectangle()
            .strokeBorder(Theme.Colors.accent, lineWidth: Self.accentWidth)
            .overlay {
                Rectangle()
                    .inset(by: Self.accentWidth)
                    .strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline)
            }
    }
}

/// 고른 날의 사진과 메모. 사진은 폴더의 그리드처럼 꾹 눌러 고르고, 그대로 끌어 이어서 고른다.
private struct DayPanel: View {
    let day: PhotoDays.Day
    /// 보이는 칸. 많으면 마지막 자리에 "+n"을 둔다.
    let cells: [PhotoGridCell]
    let foldedCount: Int
    @Binding var selection: PhotoSelection?
    let removedMemo: RemovedAttachment?
    let repository: any PhotoRepository
    let open: (Photo) -> Void
    let showAll: () -> Void
    let editMemo: (Memo?) -> Void
    let undoRemoval: (RemovedAttachment) -> Void

    @State private var frames: [PhotoGridCell.ID: CGRect] = [:]

    static let columnCount = 6
    private static let columns = Array(
        repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: columnCount
    )
    private static let space = "dayPanel"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AdaptiveStack(spacing: 8) {
                Text(day.title)
                    .font(Theme.Fonts.body.weight(.bold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if !day.photos.isEmpty {
                    Text("사진 \(day.photos.count.photoCountText)")
                        .centeredMetaFont(.small)
                        .fixedSize()
                }
            }
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Theme.Colors.accent)
            VStack(alignment: .leading, spacing: 10) {
                if cells.isEmpty {
                    Text("이날 찍은 사진이 없어요")
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.pencil)
                } else {
                    photoRow
                }
                MemoList(
                    memos: day.memos, removed: removedMemo, isCard: false, edit: editMemo, undoRemoval: undoRemoval
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .card()
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    private var photoRow: some View {
        LazyVGrid(columns: Self.columns, spacing: Theme.Spacing.photoGrid) {
            ForEach(cells) { cell in
                let isSelected = selection?.contains(cell) == true

                Button {
                    if selection != nil { selection?.toggle(cell) } else { open(cell.photo) }
                } label: {
                    ThumbnailView(photoId: cell.photo.id, editJson: cell.photo.editJson, repository: repository)
                        .frame(height: Theme.Spacing.minTouchTarget)
                        .overlay { if isSelected { PickedCellRing() } }
                        .overlay(alignment: .topTrailing) {
                            if isSelected { CheckBox(isOn: true, size: 16).padding(3).dynamicTypeSize(...DynamicTypeSize.xLarge) }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(cell.photo.spokenSummary)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[cell.id] = $0 }
                .onDisappear { frames[cell.id] = nil }
            }
            if foldedCount > 0 {
                Button(action: showAll) {
                    Text("+\(foldedCount.countText)")
                        .centeredMetaFont(.small)
                        .foregroundStyle(Theme.Colors.ink)
                        .lineLimit(1)
                        .shrinksToMinimum(from: .small)
                        .frame(maxWidth: .infinity)
                        .frame(height: Theme.Spacing.minTouchTarget)
                        .background(Theme.Colors.line)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("사진 \(foldedCount.photoCountText) 더 보기")
            }
        }
        .coordinateSpace(.named(Self.space))
        .background {
            SelectGestureArea(isPressEnabled: true, isDragEnabled: selection != nil) { point in
                guard let cell = cell(at: point) else { return nil }
                return { selection = .pressing(cell, in: selection) }
            } changed: { start, current in
                guard let picked = selection,
                      let startId = picked.dragStartId(in: cells) ?? cell(at: start)?.id,
                      let last = cell(at: current), !picked.hasDragged(to: last.id)
                else { return }
                selection?.drag(from: startId, to: last.id, in: cells)
            } ended: {
                selection?.endDrag()
            }
        }
    }

    private func cell(at point: CGPoint) -> PhotoGridCell? {
        cells.first { frames[$0.id]?.contains(point) == true }
    }
}
