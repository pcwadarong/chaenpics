import SwiftUI

/// 그리드의 한 칸. 묶음은 대표 사진 한 장으로 겹쳐 보인다.
struct PhotoGridCell: Identifiable, Hashable {
    enum Stack: Hashable {
        case collapsed(id: SimilarGroup.ID, count: Int)
        /// 펼친 묶음의 첫 사진. 다시 접는 버튼이 붙는다.
        case expanded(id: SimilarGroup.ID)
    }

    let photo: Photo
    var stack: Stack?

    var id: Photo.ID { photo.id }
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
    var actions: Actions?

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 3)

    var body: some View {
        // 머리글을 LazyVGrid의 Section에 넣으면, 거르거나 펼쳐서 칸 수가 바뀔 때 화면 전체가 위아래로 밀린 채 멈춘다.
        LazyVStack(spacing: Theme.Spacing.photoGrid) {
            ForEach(sections) { section in
                if let header = section.header { headerRow(header) }
                LazyVGrid(columns: Self.columns, spacing: Theme.Spacing.photoGrid) {
                    ForEach(section.cells) {
                        PhotoCellView(cell: $0, repository: repository, actions: actions)
                    }
                }
            }
        }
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
        .font(Theme.Fonts.meta(11))
        .lineLimit(1)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension PhotoGrid {
    /// 머리글 없이 사진만 늘어놓는다.
    init(photos: [Photo], repository: any PhotoRepository) {
        self.init(
            sections: [PhotoGridSection(id: "photos", cells: photos.map { PhotoGridCell(photo: $0) })],
            repository: repository
        )
    }
}

private struct PhotoCellView: View {
    let cell: PhotoGridCell
    let repository: any PhotoRepository
    let actions: PhotoGrid.Actions?

    /// 시안의 칸. 390pt 폭을 간격 2pt로 셋으로 나눈 너비에 높이 122pt다.
    private static let aspectRatio: CGFloat = (390 - 2 * 2) / 3 / 122
    private static let badgeInset: CGFloat = 6
    /// 칸의 크기는 그대로라, 이보다 키우면 별과 "접기"가 한 칸에 같이 들어가지 않는다.
    private static let badgeTypeSizes = ...DynamicTypeSize.xxxLarge

    var body: some View {
        ThumbnailView(photoId: cell.photo.id, repository: repository)
            .aspectRatio(Self.aspectRatio, contentMode: .fit)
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
                if case .expanded(let id) = cell.stack, let actions {
                    Button {
                        actions.toggleStack(id)
                    } label: {
                        badge("▤ 접기")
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

    @ViewBuilder
    private var touchArea: some View {
        if let actions {
            Button {
                if case .collapsed(let id, _) = cell.stack {
                    actions.toggleStack(id)
                } else {
                    actions.open(cell.photo)
                }
            } label: {
                Color.clear.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(cell.spokenSummary)
        } else {
            Color.clear
                .accessibilityElement()
                .accessibilityLabel(cell.spokenSummary)
                .accessibilityAddTraits(.isImage)
        }
    }

    private var badges: some View {
        HStack(alignment: .bottom, spacing: 4) {
            if cell.photo.favorite {
                FavoriteBadge()
            }
            Spacer(minLength: 0)
            switch cell.stack {
            case .collapsed(_, let count): stackBadge(count)
            // 접는 버튼이 오른쪽 아래를 쓴다. 동영상 길이는 VoiceOver와 사진 정보에 남는다.
            case .expanded: EmptyView()
            case nil:
                if let duration = cell.photo.duration { badge(duration.clockText) }
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .centeredMetaFont(11)
            .foregroundStyle(Theme.Colors.white)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.Colors.ink)
    }

    /// 뒤에 한 장이 더 비쳐 보여 겹친 사진으로 읽힌다.
    private func stackBadge(_ count: Int) -> some View {
        badge("▤ \(count.countText)")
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
            .font(.system(size: 12 * scale))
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
        if case .collapsed(_, let count) = stack { parts.insert("묶음 \(count.photoCountText)", at: 0) }
        if let duration = photo.duration { parts.append(duration.spokenText) }
        if photo.favorite { parts.append("즐겨찾기") }
        return parts.joined(separator: ", ")
    }
}
