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

extension [PhotoGridSection] {
    /// 보내는 중인 사진의 칸을 뺀다(`BatchSender`). 칸이 모두 빠진 날은 머리글도 뺀다.
    func hiding(_ photoIds: Set<Photo.ID>) -> [PhotoGridSection] {
        guard !photoIds.isEmpty else { return self }
        return compactMap { section in
            let cells = section.cells.filter { !photoIds.contains($0.photo.id) }
            return cells.isEmpty ? nil : PhotoGridSection(id: section.id, header: section.header, cells: cells)
        }
    }
}

/// 사진 그리드. 한 줄의 칸 수는 두 손가락으로 바꾸고(`GridColumns`), 모든 그리드가 같은 단계를 쓴다.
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
    /// 고르는 화면이 아니어도 고른 모양으로 보일 사진. 날짜 맞추기의 기준 사진 그리드에서 날짜를 바꿀 사진을 보이는 데 쓴다.
    /// 칸을 누르면 고르지 않고 `actions.open`을 부른다.
    var marked: Set<Photo.ID> = []
    /// 날짜 맞추기에서 누른 기준 사진. 고른 체크와 갈리게 왼쪽 위에 "기준"을 단다.
    var reference: Photo.ID?
    /// 칸 크기를 바꿀 수 있는지. 아니면 세 칸으로 둔다. 지도 아래처럼 위의 내용과 함께 보는 그리드에 쓴다.
    var isZoomable = true
    /// 스크롤하는 동안 위에 띄울 날짜를 쓰는 곳. 없으면 쓰지 않는다.
    var scrollDate: GridScrollDate?
    /// 바뀌면 그 사진의 칸을 보이는 영역 가운데로 스크롤한다. 폭과 머리글 높이를 재기 전에 오면 잰 뒤에 한다.
    var reveal: GridReveal?
    /// `reveal`의 칸으로 스크롤했을 때.
    var revealed: () -> Void = {}

    @State private var visibleSections = VisibleSections()
    @State private var builtRange: BuiltRange?
    @State private var gridWidth: CGFloat = 0
    @State private var headerHeights = HeaderHeights()
    @State private var zoom = GridZoom()
    @State private var joined = JoinedSections()
    @State private var prefetch = ThumbnailPrefetch()
    @State private var pendingReveal: GridReveal?
    @AppStorage(GridColumns.storageKey) private var storedColumns = GridColumns.standard
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var columns: Int { isZoomable ? GridColumns.nearest(to: storedColumns) : GridColumns.standard }

    /// 그 단계에서 놓는 날짜들. 작은 단계는 날짜 머리글 없이 한 덩어리로 잇는다.
    private func laidOut(_ columns: Int) -> [PhotoGridSection] {
        GridColumns.isCompact(columns) ? joined.joining(sections) : sections
    }

    var body: some View {
        let columns = columns
        let laid = laidOut(columns)
        // 칸마다 골랐는지는 그릴 칸에서만 묻는다. 1만 장을 끄는 동안 매번 모든 칸을 세지 않는다.
        let picked = selection?.wrappedValue
        let tops = SectionTops(sections: laid, gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
        let built = builtRange.map { $0.resolved(in: tops) }
        let shown = built.map { tops.indices(overlapping: $0) } ?? 0..<0
        let thumbnailSize = ThumbnailSize.fitting(cell: tops.cellSize, displayScale: displayScale)
        // 작은 단계는 칸이 수백 개라, 512px 그림을 그대로 들면 메모리가 수백 MB가 된다. 칸 크기로 줄여 둔다.
        let pixelSize = GridColumns.isCompact(columns)
            ? CGSize(width: tops.cellSize.width * displayScale, height: tops.cellSize.height * displayScale) : nil
        // 칸마다 새 클로저를 넘기면 그리드를 다시 그릴 때마다 칸을 모두 다시 그려서, 바꾸는 일은 변하지 않는 `zoom`에 둔다.
        let resize = isZoomable
            ? PhotoCellView.Resize(larger: GridColumns.larger(than: columns), smaller: GridColumns.smaller(than: columns))
            : PhotoCellView.Resize()
        let _ = (zoom.change = { next, cell in change(to: next, keeping: cell, from: columns) })
        // 칸을 찾는 자리 계산이 지금 단계를 쓰게 한다. 관찰하지 않는 값이라 화면을 다시 그리지 않는다.
        let _ = (visibleSections.columns = columns)

        // LazyVStack은 만들지 않은 날짜의 높이를 어림한다. 장 수가 크게 다른 날짜가 섞인 폴더를 끝까지 내리면 어림이 맞지 않아
        // 자리를 끝없이 다시 잡으며 메인 스레드가 멈췄다. 날짜의 높이는 칸 수와 머리글 높이로 계산하고,
        // 보이는 곳 근처의 날짜만 그린 채 위아래는 그 높이만큼 비워 둔다.
        // 머리글을 LazyVGrid의 Section에 넣으면, 거르거나 펼쳐서 칸 수가 바뀔 때 화면 전체가 위아래로 밀린 채 멈춘다.
        ScrollViewReader { scroll in
            VStack(spacing: 0) {
                Color.clear.frame(height: tops.top(of: shown.lowerBound))
                VStack(spacing: Theme.Spacing.photoGrid) {
                    ForEach(laid[shown]) { section in
                        VStack(spacing: Theme.Spacing.photoGrid) {
                            if let header = section.header {
                                headerRow(header).frame(height: headerHeights.isMeasured ? headerHeights.height(of: header) : nil)
                            }
                            let cells = built.map { tops.cells(of: section, overlapping: $0) } ?? 0..<0
                            PhotoRows(count: section.cells.count, first: cells.lowerBound, columns: columns) {
                                ForEach(section.cells[cells]) { cell in
                                    PhotoCellView(
                                        cell: cell, repository: repository, actions: actions,
                                        selecting: picked.map { picked in
                                            .init(isSelected: picked.contains(cell)) { selection?.wrappedValue?.toggle(cell) }
                                        },
                                        isMarked: !marked.isEmpty && cell.photos.contains { marked.contains($0.id) },
                                        isReference: reference.map { id in cell.photos.contains { $0.id == id } } ?? false,
                                        columns: columns, thumbnailSize: thumbnailSize, pixelSize: pixelSize, resize: resize, zoom: zoom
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
            // 손가락을 따라 그림만 키우고 줄인다. 칸을 다시 놓는 건 단계가 바뀔 때다.
            .modifier(ZoomEffect(zoom: zoom))
            .clipped()
            .background(alignment: .top) {
                SelectGestureArea(isPressEnabled: selection != nil, isDragEnabled: picked != nil) { point in
                    guard let selection, let cell = visibleSections.cell(at: point, in: laid) else { return nil }
                    return { selection.wrappedValue = .pressing(cell, in: selection.wrappedValue) }
                } changed: { start, current in
                    // 시작한 칸은 처음에 알아둔다. 멀리 끌면 그 날짜를 그리지 않아 자리로 찾을 수 없다. 거르기로 그 칸이 빠졌으면 시작 자리의 칸을 쓴다.
                    guard let picked = selection?.wrappedValue,
                          let last = visibleSections.cell(at: current, in: laid), !picked.hasDragged(to: last.id)
                    else { return }
                    let cells = laid.flatMap(\.cells)
                    guard let startId = picked.dragStartId(in: cells) ?? visibleSections.cell(at: start, in: laid)?.id else { return }
                    selection?.wrappedValue?.drag(from: startId, to: last.id, in: cells)
                } ended: {
                    selection?.wrappedValue?.endDrag()
                }
                .zooming(isZoomable ? .init(
                    attach: { [zoom] in zoom.area = $0 },
                    // 그려 둔 여유가 한 단계 줄인 그림을 덮어서, 벌리기를 시작할 때 칸을 더 만들지 않는다.
                    began: {
                        zoom.begin(
                            at: $0, anchor: GridZoomAnchor(at: $0, in: laid, tops: tops), columns: columns,
                            gridHeight: tops.height, width: gridWidth
                        )
                    },
                    changed: { step($0) },
                    ended: { settle($0) },
                    // 놓은 크기에서 새 칸 크기로 줄어드는 동안은 그림과 칸 자리가 달라 고르는 손짓을 받지 않는다.
                    isSettling: { zoom.suppressesTaps }
                ) : nil)
                headerSamples
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                gridWidth = $0
                showPendingReveal(scroll)
            }
            .onGeometryChange(for: VisibleSections.Viewport.self) {
                VisibleSections.Viewport(
                    gridTop: $0.frame(in: .scrollView).minY,
                    height: $0.bounds(of: .scrollView)?.height ?? 0
                )
            } action: {
                visibleSections.viewport = $0
                builtRange = BuiltRange(keeping: builtRange, around: $0, in: visibleSections)
                showPendingReveal(scroll)
            }
            .onChange(of: reveal, initial: true) {
                pendingReveal = reveal
                showPendingReveal(scroll)
            }
            .onChange(of: headerHeights) { showPendingReveal(scroll) }
            // 그릴 범위나 칸 크기가 바뀔 때만 미리 받을 범위를 다시 잡는다. 스크롤하는 동안 매 프레임 칸을 세지 않는다.
            // 폭을 재기 전에는 칸 크기가 0이라 모든 칸이 한 화면에 드는 것으로 계산돼서 건너뛴다.
            .onChange(of: PrefetchWindow(range: built, width: gridWidth, columns: columns)) {
                guard gridWidth > 0, visibleSections.viewport.height > 0 else { return }
                prefetch.update(ThumbnailPrefetch.photoIds(around: visibleSections.viewport, in: laid, tops: tops)) { [repository] in
                    await repository.prefetchThumbnail(for: $0, size: .small)
                }
            }
            .onDisappear { prefetch.cancelAll() }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                scrollDate?.follow(gridTop: $0, in: laid, tops: tops)
            }
            .onChange(of: Arrangement(source: sections, sections: laid, editCount: editCount, columns: columns)) { before, after in
                if before.columns != after.columns {
                    // 이 그리드에서 바꿨으면 `settle`이 자리와 그릴 범위를 정했다. 같은 차례에 목록도 바뀌었으면 범위만 다시 잡는다.
                    if zoom.takeSettled(after.columns) {
                        if !before.hasSameSource(as: after) { resetBuiltRange(after.columns) }
                    } else {
                        // 다른 그리드나 지도 보기에서 바뀌었다. 보던 맨 위 칸이 그대로 맨 위에 오게 한다.
                        keepTop(from: before, to: after)
                    }
                    return
                }
                // 묶음을 펼치거나 거르면 화면은 그대로라, 그릴 범위도 보던 날짜를 따라가지 않고 보이는 영역에서 다시 잡는다.
                // 따라가면 범위만 밀려 화면 안에 칸이 하나도 남지 않는다.
                guard before.editCount != after.editCount,
                      let place = visibleSections.place(from: before.sections, to: after.sections)
                else {
                    builtRange = BuiltRange(
                        around: visibleSections.viewport, sections: after.sections,
                        tops: SectionTops(sections: after.sections, gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
                    )
                    return
                }
                scroll.scrollTo(place.id, anchor: place.anchor)
            }
        }
    }

    /// 벌리는 중에 손가락을 따른다. 보일 단계(`GridColumns.live`)가 바뀌면 손을 떼기 전에 바로 바꾸고,
    /// 손가락 밑의 사진이 지금 크기 그대로 그 자리에 오게 새 배치를 놓은 뒤 새 칸 크기로 맞춘다. 스크롤을 옮길 거리를 돌려준다.
    private func step(_ scale: CGFloat) -> SelectGestureArea.Shift {
        guard let columns = zoom.columns, let first = zoom.startColumns else { return .init() }
        let shown = GridColumns.shownScale(scale / zoom.baseline, from: columns)
        let next = GridColumns.live(from: first, current: columns, scale: scale)
        guard next != columns, let start = zoom.start, let anchor = start.anchor else {
            zoom.follow(shown)
            return .init()
        }
        let (shift, point) = relayout(to: next, from: columns, anchor: anchor, fingerAt: start.point, shownScale: shown * zoom.landing)
        guard let point else {
            zoom.release(animated: false)
            return shift
        }
        zoom.stepped(to: next, at: scale, point: point)
        zoom.landAnimated(!reduceMotion)
        return shift
    }

    /// 손을 뗐을 때. 벌리는 중에 보이던 단계를 지킨다(`GridColumns.live`).
    /// 바뀌지 않으면 지금 단계의 칸 크기로 돌아간다. 취소되면(`scale`이 nil) 벌리는 중에 바꾼 단계는 그대로 둔다.
    private func settle(_ scale: CGFloat?) -> SelectGestureArea.Shift {
        // 벌리는 중에 손가락 밑 사진이 목록에서 빠지면 `step`이 먼저 풀어 둔다. 그때도 늦게 뗀 손가락이 사진을 열지 않게 뗀 때를 찍는다.
        zoom.lifted()
        guard let columns = zoom.columns, let first = zoom.startColumns else {
            zoom.release(animated: !reduceMotion)
            return .init()
        }
        let next = scale.map { GridColumns.live(from: first, current: columns, scale: $0) } ?? columns
        guard next != columns, let start = zoom.start, let anchor = start.anchor else {
            zoom.release(animated: !reduceMotion)
            resetBuiltRange(columns)
            return .init()
        }
        let shift = relayout(to: next, from: columns, anchor: anchor, fingerAt: start.point, shownScale: zoom.scale * zoom.landing).shift
        zoom.release(animated: !reduceMotion)
        return shift
    }

    /// VoiceOver의 동작으로 바꿀 때. 그 칸의 가운데를 손가락 자리로 본다.
    private func change(to next: Int, keeping cell: PhotoGridCell, from columns: Int) {
        let laid = laidOut(columns)
        let tops = SectionTops(sections: laid, gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
        guard let section = laid.firstIndex(where: { $0.cells.contains { $0.id == cell.id } }),
              let index = laid[section].cells.firstIndex(where: { $0.id == cell.id })
        else { return }
        let frame = tops.frame(ofCell: index, inSection: section)
        let point = CGPoint(x: frame.midX, y: frame.midY)
        guard let anchor = GridZoomAnchor(at: point, in: laid, tops: tops) else { return }
        let shift = relayout(to: next, from: columns, anchor: anchor, fingerAt: point, shownScale: 1).shift
        zoom.release(animated: !reduceMotion)
        zoom.area?.shift(shift)
        AccessibilityNotification.Announcement(GridColumns.spokenText(next)).post()
    }

    /// `next` 단계로 다시 놓고, 손가락 밑에 있던 사진이 `shownScale`로 보이던 크기 그대로 그 자리에 오게 둔다.
    /// 새 칸 크기로 맞추는 움직임은 부르는 쪽이 시작한다. 그 사진의 새 자리(그리드 왼쪽 위가 원점)를 함께 돌려준다.
    private func relayout(
        to next: Int, from columns: Int, anchor: GridZoomAnchor, fingerAt finger: CGPoint, shownScale: CGFloat
    ) -> (shift: SelectGestureArea.Shift, point: CGPoint?) {
        let before = SectionTops(sections: laidOut(columns), gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
        let laid = laidOut(next)
        let tops = SectionTops(sections: laid, gridWidth: gridWidth, columns: next, headerHeights: headerHeights)
        zoom.settledColumns = next
        // 벌리는 동안 손가락 밑의 사진이 목록에서 빠졌으면 맞출 자리가 없다. 그래도 배율과 탭 막기는 풀어야,
        // 확대된 그림과 배율이 빠진 칸 자리(고르기 손짓이 쓰는 자리)가 어긋난 채 남지 않는다.
        guard let point = anchor.point(in: laid, tops: tops) else {
            storedColumns = next
            visibleSections.columns = next
            zoom.release(animated: false)
            resetBuiltRange(next)
            return (.init(offset: 0, heightChange: tops.height - before.height), nil)
        }
        let offset = point.y - finger.y
        var viewport = visibleSections.viewport
        viewport.gridTop -= offset
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            storedColumns = next
            visibleSections.columns = next
            builtRange = BuiltRange(around: viewport, sections: laid, tops: tops)
            zoom.land(
                scale: shownScale * before.cellSize.width / max(1, tops.cellSize.width),
                at: point, gridHeight: tops.height, width: gridWidth, offsetX: finger.x - point.x
            )
        }
        return (.init(offset: offset, heightChange: tops.height - before.height), point)
    }

    /// 보여 줄 칸이 든 날짜를 그려 두고, 다음 차례에 그 날짜로 스크롤한다. 그려 두지 않은 날짜는 `scrollTo`가 찾지 못한다.
    private func showPendingReveal(_ scroll: ScrollViewProxy) {
        guard let target = pendingReveal, gridWidth > 0, visibleSections.viewport.height > 0, headerHeights.isMeasured else { return }
        pendingReveal = nil
        let laid = laidOut(columns)
        guard let position = laid.position(of: target.photoId) else { return }
        let tops = SectionTops(sections: laid, gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
        let cell = tops.frame(ofCell: position.cell, inSection: position.section)
        let sectionTop = tops.top(of: position.section)
        let sectionHeight = tops.top(of: position.section + 1) - Theme.Spacing.photoGrid - sectionTop
        var viewport = visibleSections.viewport
        viewport.gridTop = viewport.height / 2 - cell.midY
        let range = BuiltRange(around: viewport, sections: laid, tops: tops)
        let anchor = GridReveal.anchor(cellMidY: cell.midY - sectionTop, sectionHeight: sectionHeight, viewportHeight: viewport.height)
        let id = laid[position.section].id
        // 같은 차례에 목록이 바뀌면 `Arrangement`가 그릴 범위를 보던 자리로 다시 잡아서, 그 뒤에 범위를 놓는다.
        Task { @MainActor in
            await Task.yield()
            builtRange = range
            await Task.yield()
            scroll.scrollTo(id, anchor: anchor)
            revealed()
        }
    }

    /// 이 그리드 밖에서 단계가 바뀌었을 때. 같은 스크롤 자리에 두면 줄 높이가 달라 전혀 다른 사진이 보인다.
    private func keepTop(from before: Arrangement, to after: Arrangement) {
        let old = SectionTops(sections: before.sections, gridWidth: gridWidth, columns: before.columns, headerHeights: headerHeights)
        let tops = SectionTops(sections: after.sections, gridWidth: gridWidth, columns: after.columns, headerHeights: headerHeights)
        let top = CGPoint(x: 1, y: max(0, -visibleSections.viewport.gridTop))
        guard let anchor = GridZoomAnchor(at: top, in: before.sections, tops: old),
              let point = anchor.point(in: after.sections, tops: tops)
        else {
            resetBuiltRange(after.columns)
            return
        }
        // 칸 안의 자리는 칸 크기에 따라 달라서, 맨 위 칸의 위 끝을 맞춘다.
        let offset = (point.y - anchor.unit.y * tops.cellSize.height) - (top.y - anchor.unit.y * old.cellSize.height)
        var viewport = visibleSections.viewport
        viewport.gridTop -= offset
        builtRange = BuiltRange(around: viewport, sections: after.sections, tops: tops)
        zoom.area?.shift(.init(offset: offset, heightChange: tops.height - old.height))
    }

    private func resetBuiltRange(_ columns: Int) {
        let laid = laidOut(columns)
        builtRange = BuiltRange(
            around: visibleSections.viewport, sections: laid,
            tops: SectionTops(sections: laid, gridWidth: gridWidth, columns: columns, headerHeights: headerHeights)
        )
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

    private struct PrefetchWindow: Equatable {
        let range: ClosedRange<CGFloat>?
        let width: CGFloat
        let columns: Int
    }

    private struct Arrangement: Equatable {
        /// 단계와 상관없는 받은 목록. 단계가 바뀐 차례에 목록도 바뀌었는지 본다.
        let source: [PhotoGridSection]
        /// 그 단계에서 놓은 목록.
        let sections: [PhotoGridSection]
        let editCount: Int
        let columns: Int

        static func == (left: Arrangement, right: Arrangement) -> Bool {
            left.columns == right.columns && left.hasSameSource(as: right) && Self.sameRows(left.sections, right.sections)
        }

        func hasSameSource(as other: Arrangement) -> Bool {
            editCount == other.editCount && Self.sameRows(source, other.source)
        }

        /// 줄의 자리를 정하는 값만 본다. 사진까지 비교하면 장 수만큼 오래 걸린다.
        private static func sameRows(_ left: [PhotoGridSection], _ right: [PhotoGridSection]) -> Bool {
            left.elementsEqual(right) { $0.id == $1.id && $0.header == $1.header && $0.cells.count == $1.cells.count }
        }
    }

    private nonisolated static let coordinateSpace = "photoGrid"
    /// 시안의 칸. 390pt 폭을 간격 2pt로 셋으로 나눈 너비에 높이 122pt다. 다른 단계도 같은 모양이다.
    fileprivate nonisolated static let cellAspectRatio: CGFloat = (390 - 2 * 2) / 3 / 122

    nonisolated static func cellSize(gridWidth: CGFloat, columns: Int) -> CGSize {
        let gaps = CGFloat(columns - 1) * Theme.Spacing.photoGrid
        let width = max(0, gridWidth - gaps) / CGFloat(max(1, columns))
        return CGSize(width: width, height: width / cellAspectRatio)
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

/// 칸을 `columns`열로 놓는다. 줄마다 HStack으로 묶으면 사진 한 장이 빠질 때 다른 줄로 옮겨 간 칸이 썸네일을 다시 읽는다.
/// 높이는 만든 칸이 아니라 날짜의 칸 수로 정한다. 받은 칸은 `first`번째 칸부터 차례로 놓는다.
private struct PhotoRows: Layout {
    let count: Int
    let first: Int
    let columns: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let rowCount = (count + columns - 1) / columns
        let rowStride = PhotoGrid.cellSize(gridWidth: width, columns: columns).height + Theme.Spacing.photoGrid
        return CGSize(width: width, height: max(0, CGFloat(rowCount) * rowStride - Theme.Spacing.photoGrid))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let size = PhotoGrid.cellSize(gridWidth: bounds.width, columns: columns)
        for (offset, cell) in subviews.enumerated() {
            let (row, column) = (first + offset).quotientAndRemainder(dividingBy: columns)
            cell.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(column) * (size.width + Theme.Spacing.photoGrid),
                    y: bounds.minY + CGFloat(row) * (size.height + Theme.Spacing.photoGrid)
                ),
                proposal: ProposedViewSize(size)
            )
        }
    }
}

/// 벌리는 동안의 배율과 손가락 자리. 이 값을 읽는 건 `ZoomEffect`뿐이라 손가락이 움직일 때 칸은 다시 그리지 않는다.
/// 손가락을 따르는 배율(`scale`)과 단계를 바꾼 뒤 새 칸 크기로 맞추는 배율(`landing`)을 따로 둔다. 맞추는 움직임이 도는 동안에도
/// 손가락을 따라야 하는데, 한 값에 두면 움직임 없이 바꾼 손가락 배율이 도는 움직임을 끊는다.
@MainActor @Observable
private final class GridZoom {
    struct Start {
        /// 손가락 밑 사진의 자리. 처음엔 두 손가락 사이의 가운데이고, 단계를 바꾸면 그 사진의 새 자리다. 그리드 왼쪽 위가 원점이다.
        let point: CGPoint
        let anchor: GridZoomAnchor?
    }

    private(set) var scale: CGFloat = 1
    private(set) var anchor = UnitPoint.center
    private(set) var landing: CGFloat = 1
    private(set) var landingAnchor = UnitPoint.center
    private(set) var offsetX: CGFloat = 0
    @ObservationIgnored private(set) var start: Start?
    /// 벌리기를 시작한 때의 단계. 보일 단계는 늘 여기서부터 잰다.
    @ObservationIgnored private(set) var startColumns: Int?
    /// 벌리는 중의 지금 단계. 그리드를 다시 그리기 전에 다음 움직임이 와도 바꾼 단계를 쓴다.
    @ObservationIgnored private(set) var columns: Int?
    /// 지난번에 단계를 바꾼 때의 배율(두 번째 손가락이 닿은 때를 1로 잰다). 바꾼 단계는 제 크기로 맞춘 뒤 여기서부터 손가락을 따른다.
    @ObservationIgnored private(set) var baseline: CGFloat = 1
    /// VoiceOver로 단계를 바꿀 때 스크롤을 옮기는 곳.
    @ObservationIgnored weak var area: SelectGestureArea.Area?
    /// VoiceOver 동작으로 칸(두 번째 값)을 기준으로 단계(첫 번째 값)를 바꾼다. 그리드를 그릴 때마다 지금 단계로 바꿔 둔다.
    @ObservationIgnored var change: ((Int, PhotoGridCell) -> Void)?

    /// 이 그리드가 손짓이나 VoiceOver로 바꾼 단계. 그리드 밖에서 바뀐 것과 가른다.
    @ObservationIgnored var settledColumns: Int?

    /// 이 그리드가 `columns`로 바꿨는지 보고 지운다.
    func takeSettled(_ columns: Int) -> Bool {
        defer { settledColumns = nil }
        return settledColumns == columns
    }

    /// 손가락 하나가 늦게 떨어져 들어오는 탭을 잠시 받지 않는다.
    @ObservationIgnored private var tapPause = GridTapPause()

    /// 벌리는 중이거나 방금 놓았는지.
    var suppressesTaps: Bool {
        tapPause.suppresses(isPinching: start != nil, at: .now)
    }

    /// 앞서 바꾼 단계로 맞추는 움직임이 돌고 있으면 그대로 둔다.
    func begin(at point: CGPoint, anchor: GridZoomAnchor?, columns: Int, gridHeight: CGFloat, width: CGFloat) {
        start = Start(point: point, anchor: anchor)
        startColumns = columns
        self.columns = columns
        baseline = 1
        self.anchor = Self.unit(point, gridHeight: gridHeight, width: width)
        scale = 1
    }

    func follow(_ scale: CGFloat) { self.scale = scale }

    /// 새 배치에서 `point`가 손가락 밑에 오도록 놓는다. 보이던 크기는 `landing`이 잇고 손가락 배율은 1에서 다시 시작한다.
    func land(scale: CGFloat, at point: CGPoint, gridHeight: CGFloat, width: CGFloat, offsetX: CGFloat) {
        landing = scale
        landingAnchor = Self.unit(point, gridHeight: gridHeight, width: width)
        anchor = landingAnchor
        self.scale = 1
        self.offsetX = offsetX
    }

    /// 벌리는 중에 `columns`로 바꿨다. 손가락은 지금 배율(`scale`)부터 따르고, 손가락 밑 사진의 자리는 `point`다.
    func stepped(to columns: Int, at scale: CGFloat, point: CGPoint) {
        self.columns = columns
        baseline = scale
        start = start.map { Start(point: point, anchor: $0.anchor) }
    }

    /// 새 칸 크기로 맞춘다. 움직임 줄이기를 켰으면 바로 맞춘다.
    func landAnimated(_ animated: Bool) {
        guard animated else {
            landing = 1
            offsetX = 0
            return
        }
        // 새 배치가 화면에 한 번 그려진 뒤에 줄여야 놓은 크기에서 시작한다.
        DispatchQueue.main.async {
            withAnimation(.snappy(duration: 0.28)) {
                self.landing = 1
                self.offsetX = 0
            }
        }
    }

    /// 두 손가락을 뗐다. 벌리는 중에 이미 풀렸어도(`release`) 뗀 때부터 탭을 잠시 막는다.
    func lifted() { tapPause.lift(at: .now) }

    /// 손을 뗐다. 손가락 배율과 맞추는 배율 모두 새 칸 크기로 돌아간다.
    func release(animated: Bool) {
        if start != nil { tapPause.lift(at: .now) }
        start = nil
        startColumns = nil
        columns = nil
        baseline = 1
        guard animated else {
            scale = 1
            landAnimated(false)
            return
        }
        DispatchQueue.main.async {
            withAnimation(.snappy(duration: 0.28)) {
                self.scale = 1
                self.landing = 1
                self.offsetX = 0
            }
        }
    }

    private static func unit(_ point: CGPoint, gridHeight: CGFloat, width: CGFloat) -> UnitPoint {
        UnitPoint(x: width > 0 ? point.x / width : 0.5, y: gridHeight > 0 ? point.y / gridHeight : 0)
    }
}

/// 작은 단계에서 이은 칸. 2만 장을 잇는 데 몇 ms가 들어, 같은 `sections`면 다시 잇지 않는다.
@MainActor
private final class JoinedSections {
    private var source: [PhotoGridSection] = []
    private var joined: [PhotoGridSection] = []

    func joining(_ sections: [PhotoGridSection]) -> [PhotoGridSection] {
        if !Self.sharesStorage(source, sections) {
            source = sections
            joined = sections.joined
        }
        return joined
    }

    /// 같은 저장소면 내용도 같다. 여기서 `source`를 들고 있어서, 누가 내용을 바꾸면 복사가 일어나 저장소가 달라진다.
    private static func sharesStorage(_ left: [PhotoGridSection], _ right: [PhotoGridSection]) -> Bool {
        left.count == right.count
            && left.withUnsafeBufferPointer { left in right.withUnsafeBufferPointer { left.baseAddress == $0.baseAddress } }
    }
}

private struct ZoomEffect: ViewModifier {
    let zoom: GridZoom

    func body(content: Content) -> some View {
        content
            .scaleEffect(zoom.scale, anchor: zoom.anchor)
            .scaleEffect(zoom.landing, anchor: zoom.landingAnchor)
            .offset(x: zoom.offsetX)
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
        let isSelected: Bool
        let toggle: () -> Void
    }

    /// 손짓 없이 칸 크기를 바꾸는 VoiceOver 동작의 단계. 끝 단계면 nil이다. 칸 크기를 바꿀 수 없는 그리드면 둘 다 nil이다.
    struct Resize: Equatable {
        var larger: Int?
        var smaller: Int?
    }

    let cell: PhotoGridCell
    let repository: any PhotoRepository
    let actions: PhotoGrid.Actions
    /// 고르는 중일 때만 있다.
    let selecting: Selecting?
    /// 고르는 중이 아니어도 고른 모양으로 그린다(`PhotoGrid.marked`).
    var isMarked = false
    /// 날짜 맞추기의 기준 사진이다(`PhotoGrid.reference`).
    var isReference = false
    let columns: Int
    let thumbnailSize: ThumbnailSize
    let pixelSize: CGSize?
    let resize: Resize
    /// 벌리는 중인지 보고, VoiceOver 동작으로 단계를 바꾼다. 그리드마다 하나라 칸을 다시 그리게 하지 않는다.
    let zoom: GridZoom

    /// 칸이 작아 LIVE, 길이, RAW, 즐겨찾기 표시를 빼는 단계. 묶음은 누르면 펼쳐져서 표시를 남긴다.
    private var isCompact: Bool { GridColumns.isCompact(columns) }
    /// 체크까지 넣기엔 칸이 작은 단계. 고른 테두리만 남긴다.
    private var showsSelectionCheck: Bool { columns < (GridColumns.steps.last ?? 10) }
    private var isSelected: Bool { selecting?.isSelected == true || isMarked }

    private static let badgeInset: CGFloat = 6
    /// 칸의 크기는 그대로라, 이보다 키우면 별과 "접기"가 한 칸에 같이 들어가지 않는다.
    private static let badgeTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        // 한 줄에 한 장이면 사진을 자르지 않고 칸 안에 맞춘다.
        ThumbnailView(
            photoId: cell.photo.id, editJson: cell.photo.editJson, repository: repository, size: thumbnailSize, pixelSize: pixelSize,
            fitsInside: columns == 1
        )
            .aspectRatio(PhotoGrid.cellAspectRatio, contentMode: .fit)
            .photoZoomSource(cell.photo.id)
            .overlay { if isSelected { PickedCellRing() } }
            .overlay(alignment: .topTrailing) {
                if showsSelectionCheck, isSelected {
                    CheckBox(isOn: true)
                        .dynamicTypeSize(Self.badgeTypeSizes)
                        .padding(Self.badgeInset)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: .topLeading) {
                // 체크처럼 가장 작은 단계에서는 뺀다. VoiceOver는 이름으로 읽는다.
                if isReference, showsSelectionCheck { CellTag(text: "기준").accessibilityHidden(true) }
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
                // 고르는 중에 접으면 안의 일부만 고른 묶음이 생긴다. 작은 단계에서는 칸 전체를 덮어 VoiceOver 동작으로만 접는다.
                if selecting == nil, !isCompact, case .expanded(let id) = cell.stack {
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
            // 두 손가락 중 하나를 칸에서 뗀 것이 탭으로 들어와도 사진을 열거나 고르지 않는다.
            guard !zoom.suppressesTaps else { return }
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
        .accessibilityLabel(isReference ? "기준 사진, " + cell.spokenSummary : cell.spokenSummary)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityActions {
            if selecting == nil, isCompact, case .expanded(let id) = cell.stack {
                Button("묶음 접기") { actions.toggleStack(id) }
            }
            if let larger = resize.larger { Button("사진 크게 보기") { zoom.change?(larger, cell) } }
            if let smaller = resize.smaller { Button("사진 작게 보기") { zoom.change?(smaller, cell) } }
        }
    }

    /// 작은 단계에서 빼는 표시는 VoiceOver와 사진 정보에 남는다.
    @ViewBuilder
    private var badges: some View {
        if columns < (GridColumns.steps.last ?? 10) {
            HStack(alignment: .bottom, spacing: 4) {
                if cell.photo.favorite, !isCompact {
                    FavoriteBadge()
                }
                Spacer(minLength: 0)
                switch cell.stack {
                case .collapsed(_, let photos): stackBadge(photos.count)
                // 접는 버튼이 오른쪽 아래를 쓴다. 동영상 길이는 VoiceOver와 사진 정보에 남는다.
                case .expanded: EmptyView()
                case nil:
                    if !isCompact, let text = cell.badgeText { MetaBadge(text: text) }
                }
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
        if let duration = photo.shownDuration { parts.append(duration.spokenText) }
        if photo.favorite { parts.append("즐겨찾기") }
        return parts.joined(separator: ", ")
    }
}
