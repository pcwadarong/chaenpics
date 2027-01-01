import SwiftUI

/// 정리할 사진을 크게 보여주는 그리드. 칸의 네모를 누르면 고르고, 사진을 누르면 크게 본다.
/// 한 장짜리 분류는 한 줄에 두 칸이고, 비슷한 사진은 묶음마다 머리글과 두 칸짜리 그리드를 둔다.
/// 꾹 눌러 고르고 그대로 끌거나 옆으로 끌어 여러 칸을 고르는 손짓은 폴더 그리드와 같은 `SelectGestureArea`다.
struct CleanupGrid: View {
    let items: [CleanupItem]
    @Binding var selection: CleanupSelection
    let repository: any PhotoRepository
    /// 여러 분류가 섞인 목록(다시 추천 안 함)에서 칸마다 분류를 적는다.
    var showsKind = false
    /// 사본 묶음의 칸에 적을 폴더 이름.
    var folderName: (Photo) -> String? = { _ in nil }
    /// 날짜 추천 항목마다 고른 추천의 근거 사진. 없으면 첫 추천이다.
    var dateChoices: [CleanupItem.ID: Photo.ID] = [:]
    var chooseDate: (CleanupItem, DateSuggestion) -> Void = { _, _ in }
    let open: (Photo, CleanupItem) -> Void

    @State private var frames: [CleanupCell: CGRect] = [:]

    private static let space = "cleanupGrid"
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: 2)

    var body: some View {
        let cells = items.flatMap(\.cellsInOrder)

        LazyVStack(alignment: .leading, spacing: 20) {
            // 다시 추천 안 함 목록의 날짜 추천은 추천 없이 오니 다른 칸처럼 사진만 보인다.
            if !items.isEmpty, items.allSatisfy({ !$0.dateSuggestions.isEmpty }) {
                ForEach(items) { dateRow($0) }
            } else if items.contains(where: \.isGroup) {
                ForEach(items) { item in
                    if item.isGroup { group(item) } else { grid([item]) }
                }
            } else {
                grid(items)
            }
        }
        .coordinateSpace(.named(Self.space))
        .background {
            SelectGestureArea(isPressEnabled: true, isDragEnabled: !selection.isEmpty) { point in
                guard let cell = cell(at: point) else { return nil }
                return { selection.press(cell) }
            } changed: { start, current in
                // 시작한 칸은 처음에 알아둔다. 멀리 끌면 그 칸을 그리지 않아 자리로 찾을 수 없다.
                guard let first = selection.dragStart ?? cell(at: start), let last = cell(at: current),
                      selection.dragCurrent != last
                else { return }
                selection.drag(from: first, to: last, in: cells)
            } ended: {
                selection.endDrag()
            }
        }
    }

    private func cell(at point: CGPoint) -> CleanupCell? { frames.first { $0.value.contains(point) }?.key }

    private func grid(_ items: [CleanupItem]) -> some View {
        LazyVGrid(columns: Self.columns, spacing: 12) {
            ForEach(items.flatMap(\.cellsInOrder), id: \.self) { cell in
                CleanupGridCell(
                    item: cell.item, photo: photo(of: cell), repository: repository, showsKind: showsKind,
                    folderName: cell.item.isCopyGroup ? folderName(photo(of: cell)) : nil,
                    isPicked: selection.contains(cell.photoId, of: cell.item),
                    toggle: { selection.toggle(cell.photoId, of: cell.item) },
                    open: { open(photo(of: cell), cell.item) }
                )
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[cell] = $0 }
                .onDisappear { frames[cell] = nil }
            }
        }
    }

    /// 날짜 추천 한 줄. 끌어서 고를 때는 줄 전체가 한 칸이다.
    private func dateRow(_ item: CleanupItem) -> some View {
        let cell = CleanupCell(item: item, photoId: item.photos[0].id)
        return DateSuggestionRow(
            item: item, suggestion: item.chosenDateSuggestion(dateChoices[item.id]), repository: repository,
            isPicked: selection.contains(cell.photoId, of: item),
            toggle: { selection.toggle(cell.photoId, of: item) },
            choose: { chooseDate(item, $0) },
            open: { open($0, item) }
        )
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { frames[cell] = $0 }
        .onDisappear { frames[cell] = nil }
    }

    /// 비슷한 사진 묶음 하나. 머리글은 날짜와 장 수만 두고, 남길 사진을 뺀 칸을 한 번에 고르는 버튼을 옆에 둔다.
    /// 무엇이 남는지는 칸의 "남김" 표시가 말한다.
    /// 사본 묶음은 찍은 날이 사진마다 달라 머리글에 장 수만 두고 날짜는 칸에 적는다. 지울 사진을 미리 고르지 않아 고르기 버튼도 없다.
    /// 서로 짝이 아닌 두 장이 있으면(다른 사진을 거쳐 이어짐) 서로는 덜 닮았을 수 있어 머리글에 한마디 붙인다.
    private func group(_ item: CleanupItem) -> some View {
        let isAll = selection.picksAll(of: item)
        let pickable = item.defaultCellIds.count.photoCountText
        let title = item.isCopyGroup
            ? [item.photos.count.photoCountText, item.hasIndirectCopies ? "일부는 다를 수 있음" : nil].compactMap(\.self).joined(separator: " · ")
            : "\(item.dayText) · \(item.photos.count.photoCountText)"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !item.isCopyGroup {
                    Button { selection.toggleAll(of: item) } label: {
                        Text(isAll ? "고르기 해제" : "\(pickable) 고르기")
                    }
                    .buttonStyle(OutlineButtonStyle(height: Self.groupButtonHeight, typeface: .body(Theme.Fonts.label)))
                    // 터치 영역은 44pt로 두고 간격은 보이는 크기로 맞춘다.
                    .padding(.vertical, (Self.groupButtonHeight - Theme.Spacing.minTouchTarget) / 2)
                    .accessibilityLabel(isAll ? "이 묶음 고르기 해제" : "이 묶음에서 남길 사진 빼고 \(pickable) 고르기")
                }
            }
            .accessibilityElement(children: .contain)
            grid([item])
        }
    }

    private static let groupButtonHeight: CGFloat = 32

    private func photo(of cell: CleanupCell) -> Photo {
        cell.item.cells.first { $0.id == cell.photoId } ?? cell.item.photos[0]
    }
}

/// 사진 한 칸. 사진 전체가 보이게 맞추고, 아래에 용량, 날짜, 영상 길이를 적는다.
private struct CleanupGridCell: View {
    let item: CleanupItem
    let photo: Photo
    let repository: any PhotoRepository
    let showsKind: Bool
    /// 사본 묶음의 칸에만 준다. 있으면 크기와 함께 둘째 줄에 적는다.
    let folderName: String?
    let isPicked: Bool
    let toggle: () -> Void
    let open: () -> Void

    /// 칸의 크기는 그대로라 표시도 그만큼만 커진다.
    private static let badgeTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        let isKept = item.isKept(photo)

        VStack(alignment: .leading, spacing: 4) {
            Button(action: open) {
                ThumbnailView(photoId: photo.id, editJson: photo.editJson, repository: repository, size: .large, fitsInside: true)
                    .aspectRatio(1, contentMode: .fit)
                    .background(Theme.Colors.surface)
                    .photoZoomSource(photo.id)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .overlay { if isPicked { PickedCellRing() } }
            .overlay(alignment: .topLeading) {
                if isKept { CellTag(text: "남김") }
            }
            .overlay(alignment: .bottomLeading) {
                if let badge = badgeText {
                    MetaBadge(text: badge).padding(6).dynamicTypeSize(Self.badgeTypeSizes).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                Button(action: toggle) {
                    CheckBox(isOn: isPicked)
                        .padding(6)
                        .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget, alignment: .topTrailing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .dynamicTypeSize(Self.badgeTypeSizes)
            }
            Text(metaText)
                .font(Theme.Fonts.meta(.small))
                .foregroundStyle(Theme.Colors.pencil)
                .lineLimit(1)
                .shrinksToMinimum(from: .small)
            if item.isCopyGroup {
                Text(detailText)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
                    .lineLimit(1)
                    .shrinksToMinimum(from: .small)
            }
        }
        // VoiceOver에서는 칸 하나가 한 요소다. 두 번 누르면 고르고, 동작으로 크게 본다. 고르는 것이 이 화면의 주된 일이다.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel(isKept: isKept))
        .accessibilityAddTraits(isPicked ? [.isSelected, .isButton] : .isButton)
        .accessibilityHint(isPicked ? "고르기 해제" : "고르기")
        .accessibilityAction(.default, toggle)
        .accessibilityAction(named: "크게 보기", open)
    }

    private var isPaired: Bool { item.isRawPair || item.hasPairedPhoto(photo) }

    /// 그리드의 칸처럼 RAW와 JPEG 묶음이면 "RAW"를 붙인다. 비슷한 사진 묶음에서는 짝이 함께 지워지거나 남는다는 표시다.
    private var badgeText: String? {
        let parts = [photo.shownDuration?.clockText, isPaired ? "RAW" : nil].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 한 장짜리 항목은 짝까지 더한 용량, 묶음의 칸은 그 사진(과 함께 가는 짝)의 용량이다.
    private var bytes: Int {
        guard item.isGroup else { return item.bytes }
        return (item.photos + item.pairedPhotos)
            .filter { $0.id == photo.id || (photo.bundleId != nil && $0.bundleId == photo.bundleId) }
            .reduce(0) { $0 + $1.bytes }
    }

    private var metaText: String {
        [showsKind ? item.id.kind.title : nil, bytes.byteText, DayText.dotted(photo.localDay(of: photo.takenAt))]
            .compactMap(\.self).joined(separator: " · ")
    }

    /// 사본 묶음의 둘째 줄. 어느 것을 지울지 고르는 근거라 해상도와 폴더를 적는다.
    private var detailText: String {
        ["\(photo.width)×\(photo.height)", folderName].compactMap(\.self).joined(separator: " · ")
    }

    private func spokenLabel(isKept: Bool) -> String {
        [
            showsKind ? item.id.kind.title : nil, photo.spokenSummary, photo.shownDuration?.spokenText,
            isPaired ? "RAW와 JPEG" : nil, isKept ? "남길 사진" : nil, bytes.byteText,
            item.isCopyGroup ? "\(photo.width) 곱하기 \(photo.height)" : nil, folderName,
        ].compactMap(\.self).joined(separator: ", ")
    }
}

/// 글자만 있는 작은 버튼. 보이는 것은 글자뿐이어도 누르는 자리는 44pt다.
struct TextButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
                .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// 고른 것이 있을 때 아래에 놓는 막대. 폴더의 선택 막대와 같은 모양이다.
struct CleanupSelectionBar<Buttons: View>: View {
    /// 막대 위쪽 줄. "5장 선택 · 18.4MB"
    let summary: String
    let clear: () -> Void
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(summary)
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.onInk)
                Spacer(minLength: 0)
                Button("고르기 해제", action: clear)
                    .buttonStyle(OutlineButtonStyle(
                        height: 32, prominence: .onInk(Theme.Colors.onInk), typeface: .body(Theme.Fonts.label)
                    ))
                    .padding(.vertical, (32 - Theme.Spacing.minTouchTarget) / 2)
            }
            HStack(spacing: 6) { buttons }
        }
        .selectionBarStyle()
    }
}

extension CleanupItem {
    /// 날짜 추천 항목에서 고른 추천. 고른 근거 사진이 추천에 없으면(다시 계산해 바뀜) 첫 추천이다.
    func chosenDateSuggestion(_ evidenceId: Photo.ID?) -> DateSuggestion {
        dateSuggestions.first { $0.id == evidenceId } ?? dateSuggestions[0]
    }

    var dayText: String { photos.first.map { DayText.dotted($0.localDay(of: $0.takenAt)) } ?? "" }
}
