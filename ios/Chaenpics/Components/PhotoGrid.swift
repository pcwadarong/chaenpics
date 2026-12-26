import SwiftUI

/// 그리드의 한 칸. 묶음은 대표 사진 한 장으로 겹쳐 보인다.
struct PhotoGridCell: Identifiable, Hashable {
    enum Stack: Hashable {
        /// `photos`는 대표 사진까지 안의 사진 전부다.
        case collapsed(id: SimilarGroup.ID, photos: [Photo])
        /// 펼친 묶음의 첫 사진. 다시 접는 버튼이 붙는다.
        case expanded(id: SimilarGroup.ID)
    }

    let photo: Photo
    var stack: Stack?
    /// 같은 묶음 번호의 다른 사진(RAW). 표지(`photo`)와 한 칸으로 보이고, 칸을 고르면 함께 대상이 된다.
    var bundled: [Photo] = []

    var id: Photo.ID { photo.id }

    /// 이 칸을 고르면 대상이 되는 사진.
    var photos: [Photo] {
        if case .collapsed(_, let photos) = stack { photos } else { [photo] + bundled }
    }

    /// RAW를 함께 보관한 칸. 묶음이거나 혼자 남은 RAW다.
    var hasRaw: Bool { ([photo] + bundled).contains(where: \.isRaw) }

    /// 칸 오른쪽 아래의 표시. 동영상 길이나 LIVE에 RAW를 잇는다.
    var badgeText: String? {
        let parts = [photo.badgeText, hasRaw ? "RAW" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 사진마다 한 칸. 같은 묶음 번호의 사진은 한 칸으로 묶는다.
    static func cells(_ photos: [Photo]) -> [PhotoGridCell] { bundling(photos.map { PhotoGridCell(photo: $0) }) }

    /// 비슷한 사진 묶음에 들지 않은 칸 중 같은 묶음 번호의 칸을 처음 나온 자리에 하나로 합친다. 표지는 RAW가 아닌 사진이다.
    static func bundling(_ cells: [PhotoGridCell]) -> [PhotoGridCell] {
        let groups = cells.filter { $0.stack == nil && $0.bundled.isEmpty }.map(\.photo).bundleGroups.filter { $0.count > 1 }
        guard !groups.isEmpty else { return cells }
        let groupByPhoto = Dictionary(uniqueKeysWithValues: groups.enumerated().flatMap { index, group in group.map { ($0.id, index) } })
        var placed: Set<Int> = []
        return cells.compactMap { cell in
            guard cell.stack == nil, cell.bundled.isEmpty, let index = groupByPhoto[cell.photo.id] else { return cell }
            guard placed.insert(index).inserted else { return nil }
            return PhotoGridCell(photo: groups[index][0], bundled: Array(groups[index].dropFirst()))
        }
    }
}

/// 머리글 하나에 딸린 칸들.
struct PhotoGridSection: Identifiable, Hashable {
    struct Header: Hashable {
        /// "2026.10.03 토"
        let day: String
        /// "애월 · 협재". 장소 이름이 하나도 없으면 빈 글이다.
        let places: String
    }

    let id: String
    var header: Header?
    let cells: [PhotoGridCell]
}

/// 세 칸짜리 사진 그리드.
struct PhotoGrid: View {
    struct Actions {
        let open: (Photo) -> Void
        let toggleStack: (SimilarGroup.ID) -> Void
    }

    let sections: [PhotoGridSection]
    let repository: any PhotoRepository
    /// `Loader.appliedEditCount`. 사진을 바꿔서 `sections`가 달라졌을 때만 보던 자리를 지킨다.
    let editCount: Int
    let actions: Actions
    /// 고르는 화면이 아니면 nil이다. 값이 nil이 아니면 칸을 눌러 사진을 열거나 묶음을 펼치는 대신 고른다.
    /// 고르는 화면에서는 칸을 꾹 눌러 고르기를 시작한다.
    var selection: Binding<PhotoSelection?>?

    @State private var visibleSections = VisibleSections()
    @State private var builtRange: BuiltRange?
    @State private var gridWidth: CGFloat = 0
    @State private var headerHeights = HeaderHeights()

    var body: some View {
        let numbers = selection?.wrappedValue?.selected(in: sections.flatMap(\.cells)).numbers
        let tops = SectionTops(sections: sections, gridWidth: gridWidth, headerHeights: headerHeights)
        let built = builtRange.map { $0.resolved(in: tops) }
        let shown = built.map { tops.indices(overlapping: $0) } ?? 0..<0

        // LazyVStack은 만들지 않은 날짜의 높이를 어림한다. 장 수가 크게 다른 날짜가 섞인 폴더를 끝까지 내리면 어림이 맞지 않아
        // 자리를 끝없이 다시 잡으며 메인 스레드가 멈췄다. 날짜의 높이는 칸 수와 머리글 높이로 계산하고,
        // 보이는 곳 근처의 날짜만 그린 채 위아래는 그 높이만큼 비워 둔다.
        // 머리글을 LazyVGrid의 Section에 넣으면, 거르거나 펼쳐서 칸 수가 바뀔 때 화면 전체가 위아래로 밀린 채 멈춘다.
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                Color.clear.frame(height: tops.top(of: shown.lowerBound))
                VStack(spacing: Theme.Spacing.photoGrid) {
                    ForEach(sections[shown]) { section in
                        VStack(spacing: Theme.Spacing.photoGrid) {
                            if let header = section.header {
                                headerRow(header).frame(height: headerHeights.isMeasured ? headerHeights.height(of: header) : nil)
                            }
                            let cells = built.map { tops.cells(of: section, overlapping: $0) } ?? 0..<0
                            PhotoRows(count: section.cells.count, first: cells.lowerBound) {
                                ForEach(section.cells[cells]) { cell in
                                    PhotoCellView(
                                        cell: cell, repository: repository, actions: actions,
                                        selecting: numbers.map { numbers in
                                            .init(number: numbers[cell.id]) { selection?.wrappedValue?.toggle(cell) }
                                        }
                                    )
                                }
                            }
                        }
                        .onGeometryChange(for: CGRect.self) {
                            $0.frame(in: .named(Self.coordinateSpace))
                        } action: {
                            visibleSections.frames[section.id] = $0
                        }
                        .onAppear { visibleSections.appeared(section.id) }
                        .onDisappear { visibleSections.disappeared(section.id) }
                    }
                }
                Color.clear.frame(height: tops.height(below: shown))
            }
            .coordinateSpace(.named(Self.coordinateSpace))
            .background(alignment: .top) {
                SelectGestureArea(isPressEnabled: selection != nil, isDragEnabled: numbers != nil) { point in
                    guard let selection, let cell = visibleSections.cell(at: point, in: sections) else { return nil }
                    return { selection.wrappedValue = .selecting(cell, in: selection.wrappedValue) }
                } changed: { start, current in
                    guard let first = visibleSections.cell(at: start, in: sections),
                          let last = visibleSections.cell(at: current, in: sections)
                    else { return }
                    selection?.wrappedValue?.drag(from: first.id, to: last.id, in: sections.flatMap(\.cells))
                } ended: {
                    selection?.wrappedValue?.endDrag()
                }
                headerSamples
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .onGeometryChange(for: VisibleSections.Viewport.self) {
                VisibleSections.Viewport(
                    gridTop: $0.frame(in: .scrollView).minY,
                    height: $0.bounds(of: .scrollView)?.height ?? 0
                )
            } action: {
                visibleSections.viewport = $0
                builtRange = BuiltRange(keeping: builtRange, around: $0, in: visibleSections)
            }
            .onChange(of: Arrangement(sections: sections, editCount: editCount)) { before, after in
                // 묶음을 펼치거나 거르면 화면은 그대로라, 그릴 범위도 보던 날짜를 따라가지 않고 보이는 영역에서 다시 잡는다.
                // 따라가면 범위만 밀려 화면 안에 칸이 하나도 남지 않는다.
                guard before.editCount != after.editCount,
                      let place = visibleSections.place(from: before.sections, to: after.sections)
                else {
                    builtRange = BuiltRange(
                        around: visibleSections.viewport, sections: after.sections,
                        tops: SectionTops(sections: after.sections, gridWidth: gridWidth, headerHeights: headerHeights)
                    )
                    return
                }
                scroll.scrollTo(place.id, anchor: place.anchor)
            }
        }
    }

    /// 그리지 않은 날짜의 높이를 셀 수 있게, 장소가 있는 머리글과 없는 머리글을 하나씩 보이지 않게 그려 높이를 잰다.
    /// 장소는 아주 큰 글자에서만 한 줄을 더 쓴다. 날짜와 장소에 한글을 넣어야 한글 글꼴의 줄 높이로 잰다.
    /// 그리드 높이를 제안받으면 아주 큰 글자에서 세로로 쌓인 머리글의 Spacer가 늘어나, 표본과 그리드가 서로 키우다 죽는다.
    /// 그래서 글이 필요한 높이로만 잰다.
    private var headerSamples: some View {
        ZStack(alignment: .top) {
            headerRow(.init(day: "2026.01.01 토", places: ""))
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeights.day = $0 }
            headerRow(.init(day: "2026.01.01 토", places: "가"))
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeights.dayAndPlaces = $0 }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private struct Arrangement: Equatable {
        let sections: [PhotoGridSection]
        let editCount: Int

        /// 줄의 자리를 정하는 값만 본다. 사진까지 비교하면 장 수만큼 오래 걸린다.
        static func == (left: Arrangement, right: Arrangement) -> Bool {
            left.editCount == right.editCount && left.sections.elementsEqual(right.sections) {
                $0.id == $1.id && $0.header == $1.header && $0.cells.count == $1.cells.count
            }
        }
    }

    private nonisolated static let coordinateSpace = "photoGrid"
    nonisolated static let columnCount = 3
    /// 시안의 칸. 390pt 폭을 간격 2pt로 셋으로 나눈 너비에 높이 122pt다.
    fileprivate nonisolated static let cellAspectRatio: CGFloat = (390 - 2 * 2) / 3 / 122

    nonisolated static func cellHeight(gridWidth: CGFloat) -> CGFloat {
        let gaps = CGFloat(columnCount - 1) * Theme.Spacing.photoGrid
        return (gridWidth - gaps) / CGFloat(columnCount) / cellAspectRatio
    }

    private func headerRow(_ header: PhotoGridSection.Header) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(header.day)
                .foregroundStyle(Theme.Colors.ink)
                .fixedSize()
            Spacer(minLength: 0)
            if !header.places.isEmpty {
                Text(header.places)
                    .foregroundStyle(Theme.Colors.pencil)
            }
        }
        .font(Theme.Fonts.meta(.small))
        .lineLimit(1)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 칸을 세 열로 놓는다. 줄마다 HStack으로 묶으면 사진 한 장이 빠질 때 다른 줄로 옮겨 간 칸이 썸네일을 다시 읽는다.
/// 높이는 만든 칸이 아니라 날짜의 칸 수로 정한다. 받은 칸은 `first`번째 칸부터 차례로 놓는다.
private struct PhotoRows: Layout {
    let count: Int
    let first: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let rowCount = (count + PhotoGrid.columnCount - 1) / PhotoGrid.columnCount
        let rowStride = PhotoGrid.cellHeight(gridWidth: width) + Theme.Spacing.photoGrid
        return CGSize(width: width, height: max(0, CGFloat(rowCount) * rowStride - Theme.Spacing.photoGrid))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = PhotoGrid.cellHeight(gridWidth: bounds.width)
        let width = height * PhotoGrid.cellAspectRatio
        for (offset, cell) in subviews.enumerated() {
            let (row, column) = (first + offset).quotientAndRemainder(dividingBy: PhotoGrid.columnCount)
            cell.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(column) * (width + Theme.Spacing.photoGrid),
                    y: bounds.minY + CGFloat(row) * (height + Theme.Spacing.photoGrid)
                ),
                proposal: ProposedViewSize(width: width, height: height)
            )
        }
    }
}

extension PhotoGrid {
    /// 머리글 없이 사진만 늘어놓는다.
    init(photos: [Photo], repository: any PhotoRepository, editCount: Int, open: @escaping (Photo) -> Void) {
        self.init(
            sections: [PhotoGridSection(id: "photos", cells: PhotoGridCell.cells(photos))],
            repository: repository,
            editCount: editCount,
            actions: Actions(open: open, toggleStack: { _ in })
        )
    }
}

private struct PhotoCellView: View {
    struct Selecting {
        /// 고른 순서. 고르지 않았으면 nil이다.
        let number: Int?
        let toggle: () -> Void
    }

    let cell: PhotoGridCell
    let repository: any PhotoRepository
    let actions: PhotoGrid.Actions
    /// 고르는 중일 때만 있다.
    let selecting: Selecting?

    private static let badgeInset: CGFloat = 6
    /// 칸의 크기는 그대로라, 이보다 키우면 별과 "접기"가 한 칸에 같이 들어가지 않는다.
    private static let badgeTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        ThumbnailView(photoId: cell.photo.id, repository: repository)
            .aspectRatio(PhotoGrid.cellAspectRatio, contentMode: .fit)
            .overlay { if selecting?.number != nil { selectionRing } }
            .overlay(alignment: .topTrailing) {
                if let number = selecting?.number {
                    SelectionBadge(number: number)
                        .dynamicTypeSize(Self.badgeTypeSizes)
                        .padding(Self.badgeInset)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .bottom) {
                badges
                    .dynamicTypeSize(Self.badgeTypeSizes)
                    .padding(Self.badgeInset)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
            // 썸네일에 바로 달면 VoiceOver 영역이 잘리기 전 사진 크기로 잡혀 옆 칸과 겹친다.
            .overlay { touchArea }
            .overlay(alignment: .bottomTrailing) {
                // 고르는 중에 접으면 안의 일부만 고른 묶음이 생긴다.
                if selecting == nil, case .expanded(let id) = cell.stack {
                    Button {
                        actions.toggleStack(id)
                    } label: {
                        MetaBadge(text: "▤ 접기")
                            .dynamicTypeSize(Self.badgeTypeSizes)
                            .padding(Self.badgeInset)
                            .frame(
                                minWidth: Theme.Spacing.minTouchTarget,
                                minHeight: Theme.Spacing.minTouchTarget,
                                alignment: .bottomTrailing
                            )
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("묶음 접기")
                }
            }
    }

    private var touchArea: some View {
        Button {
            if let selecting {
                selecting.toggle()
            } else if case .collapsed(let id, _) = cell.stack {
                actions.toggleStack(id)
            } else {
                actions.open(cell.photo)
            }
        } label: {
            Color.clear.contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(cell.spokenSummary)
        .accessibilityAddTraits(selecting?.number == nil ? [] : .isSelected)
    }

    private var selectionRing: some View {
        Rectangle()
            .strokeBorder(Theme.Colors.accent, lineWidth: 3)
            .overlay { Rectangle().inset(by: 3).strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline) }
            .allowsHitTesting(false)
    }

    private var badges: some View {
        HStack(alignment: .bottom, spacing: 4) {
            if cell.photo.favorite {
                FavoriteBadge()
            }
            Spacer(minLength: 0)
            switch cell.stack {
            case .collapsed(_, let photos): stackBadge(photos.count)
            // 접는 버튼이 오른쪽 아래를 쓴다. 동영상 길이는 VoiceOver와 사진 정보에 남는다.
            case .expanded: EmptyView()
            case nil:
                if let text = cell.badgeText { MetaBadge(text: text) }
            }
        }
    }

    /// 뒤에 한 장이 더 비쳐 보여 겹친 사진으로 읽힌다.
    private func stackBadge(_ count: Int) -> some View {
        MetaBadge(text: "▤ \(count.countText)")
            .background {
                Rectangle()
                    .fill(Theme.Colors.white)
                    .overlay {
                        Rectangle()
                            .inset(by: -Theme.Shape.divider)
                            .strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.divider)
                    }
                    .offset(x: 3, y: -3)
            }
    }
}

private struct SelectionBadge: View {
    let number: Int

    @ScaledMetric(relativeTo: .caption) private var size = 22

    var body: some View {
        Text(number.countText)
            .centeredMetaFont(.small)
            .foregroundStyle(Theme.Colors.ink)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .frame(minWidth: size, minHeight: size)
            .background(Theme.Colors.accent)
            .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline) }
    }
}

private struct FavoriteBadge: View {
    @ScaledMetric(relativeTo: .caption) private var scale = 1

    var body: some View {
        Text("★")
            .font(.system(size: Theme.Fonts.badgeSymbol * scale))
            .foregroundStyle(Theme.Colors.ink)
            .frame(width: 20 * scale, height: 20 * scale)
            .background(Theme.Colors.white)
            .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.divider) }
    }
}

private extension PhotoGridCell {
    /// 칸에 그려진 표시까지 VoiceOver로 읽는다. "묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"
    var spokenSummary: String {
        var parts = [photo.spokenSummary]
        if case .collapsed(_, let photos) = stack { parts.insert("묶음 \(photos.count.photoCountText)", at: 0) }
        if !bundled.isEmpty { parts.insert("RAW와 JPEG", at: 0) } else if photo.isRaw { parts.insert("RAW", at: 0) }
        if let duration = photo.duration { parts.append(duration.spokenText) }
        if photo.favorite { parts.append("즐겨찾기") }
        return parts.joined(separator: ", ")
    }
}
