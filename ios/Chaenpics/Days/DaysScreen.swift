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

    let repository: any PhotoRepository
    let editor: PhotoEditor
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<PhotoDays>
    @State private var mode = Mode.calendar
    /// 달력에서 고른 날. 다른 보기로 바꾸면 이 날이 든 기간을 보여준다. 처음 읽은 뒤에 정한다.
    @State private var date: Date?
    /// 시트를 연 순간의 날짜를 들고 있어서, 뒤의 달력이 달라져도 처음 고른 날에 저장한다.
    @State private var editedMemo: AttachmentTarget<Memo>?

    /// `date`를 정하면 그날부터 보여준다.
    init(
        date: Date? = nil, repository: any PhotoRepository, editor: PhotoEditor, open: @escaping (FolderRoute) -> Void
    ) {
        _date = State(initialValue: date)
        self.repository = repository
        self.editor = editor
        self.open = open
        _loader = State(initialValue: Loader(editor: editor) {
            async let photos = repository.allPhotos()
            async let memos = repository.memos()
            return try await PhotoDays(photos: photos, memos: memos)
        })
    }

    var body: some View {
        SubScreen(title: "날짜별", meta: loader.value?.photoCount.photoCountText) {
            LoadableView(loader: loader, failureMessage: "사진을 불러오지 못했어요") { days in
                if let date = date ?? days.latestDate {
                    loaded(days, date: date)
                        // 사진의 날짜를 바꿔 마지막 날이 달라져도 보던 날에 머문다.
                        .onAppear { self.date = date }
                } else {
                    MessageText("아직 사진이 없어요")
                }
            }
        }
        // 고른 날이 바뀌면 그날 칸을 새로 만들어서, 거기에 달면 쓰던 시트가 닫힌다.
        .sheet(item: $editedMemo) { MemoSheet(target: $0, editor: editor) { Task { await loader.load() } } }
    }

    private func loaded(_ days: PhotoDays, date: Date) -> some View {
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
                    removedMemo: editor.lastRemoved(.memo, of: day.owner),
                    repository: repository,
                    open: { open(.photo($0.id, in: day.photos.map(\.id), from: "날짜별")) },
                    editMemo: { editedMemo = AttachmentTarget(owner: day.owner, item: $0, items: day.memos) },
                    undoRemoval: { removed in Task { await editor.undo(removed) } }
                )
                .id(date)
                .padding(.top, 14)
            } else {
                photos(days.sections(in: period), unit: period.unit)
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
                editCount: loader.appliedEditCount,
                actions: .init(open: { open(.photo($0.id, in: photoIds, from: "날짜별")) }, toggleStack: { _ in })
            )
        }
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
                    ThumbnailView(photoId: cover.id, repository: repository)
                } else {
                    Theme.Colors.white
                        .overlay { Rectangle().strokeBorder(Theme.Colors.line, lineWidth: Theme.Shape.divider) }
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

/// 고른 날의 사진과 메모.
private struct DayPanel: View {
    let day: PhotoDays.Day
    let removedMemo: RemovedAttachment?
    let repository: any PhotoRepository
    let open: (Photo) -> Void
    let editMemo: (Memo?) -> Void
    let undoRemoval: (RemovedAttachment) -> Void

    @State private var showsAll = false

    private static let columnCount = 6
    private static let columns = Array(
        repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: columnCount
    )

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
            Theme.Colors.ink.frame(height: Theme.Shape.outline)
            VStack(alignment: .leading, spacing: 10) {
                if day.photos.isEmpty {
                    Text("이날 찍은 사진이 없어요")
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.pencil)
                } else {
                    photoRow
                }
                MemoList(
                    memos: day.memos, removed: removedMemo, isOutlined: false, edit: editMemo, undoRemoval: undoRemoval
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 12)
        }
        .outlined()
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }

    private var photoRow: some View {
        // RAW와 JPEG 묶음은 표지 한 장만 놓는다.
        let covers = PhotoGridCell.cells(day.photos).map(\.photo)
        let hidesSome = !showsAll && covers.count > Self.columnCount
        let shown = hidesSome ? Array(covers.prefix(Self.columnCount - 1)) : covers

        return LazyVGrid(columns: Self.columns, spacing: Theme.Spacing.photoGrid) {
            ForEach(shown) { photo in
                Button {
                    open(photo)
                } label: {
                    ThumbnailView(photoId: photo.id, repository: repository)
                        .frame(height: Theme.Spacing.minTouchTarget)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(photo.spokenSummary)
            }
            if hidesSome {
                let hiddenCount = covers.count - shown.count

                Button {
                    showsAll = true
                } label: {
                    Text("+\(hiddenCount.countText)")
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
                .accessibilityLabel("사진 \(hiddenCount.photoCountText) 더 보기")
            }
        }
    }
}
