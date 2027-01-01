import SwiftUI

/// 여행 폴더 안의 여행을 연도로 나눠 아래로 늘어놓는다. 여행이 100개여도 위아래로 훑고 연도 머리글로 찾는다.
struct TripList: View {
    let years: [TripYear]
    /// 여행 폴더까지의 경로. 누른 여행의 뒤로 가기와 경로에 쓴다.
    let parents: [Folder]
    let repository: any PhotoRepository
    /// 꾹 눌렀을 때의 메뉴. 폴더 카드와 같은 메뉴다.
    let menu: (Folder) -> FolderMenuItems

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(years) { year in
                Text(year.title)
                    .font(Theme.Fonts.label.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, year.id == years.first?.id ? 0 : 20)
                    .padding(.bottom, 8)
                VStack(spacing: 0) {
                    ForEach(year.trips) { trip in
                        if trip.id != year.trips.first?.id {
                            Theme.Colors.divider.frame(height: Theme.Shape.divider)
                        }
                        NavigationLink(value: FolderRoute.folder(trip.card.folder, parents: parents)) {
                            TripRow(
                                trip: trip, details: [trip.period?.text(in: year.year), trip.card.photoCount.photoCountText],
                                repository: repository
                            )
                        }
                        .buttonStyle(.plain)
                        .folderMenu(menu(trip.card.folder))
                    }
                }
                .card()
            }
        }
        .padding(.horizontal, Theme.Spacing.screenMargin)
    }
}

/// 대표 사진, 이름, 그 아래 한 줄. 여행 목록과 인물의 연결 보기가 같이 쓴다.
struct TripRow: View {
    let trip: Trip
    /// 이름 아래 줄에 " · "로 잇는 값. 여행 목록은 기간과 장 수다. nil은 뺀다.
    let details: [String?]
    let repository: any PhotoRepository
    var isSelected = false

    @ScaledMetric(relativeTo: .subheadline) private var coverSize: CGFloat = 52

    var body: some View {
        let details = details.compactMap(\.self)
        let hasBlog = trip.card.folder.blogLink != nil

        HStack(spacing: 12) {
            Group {
                if let cover = trip.card.coverPhotoIds.first {
                    ThumbnailView(photoId: cover, editJson: trip.card.coverEdits[cover], repository: repository)
                } else {
                    Theme.Colors.line
                }
            }
            .frame(width: coverSize, height: coverSize)
            .clipped()
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(trip.card.folder.name)
                        .font(Theme.Fonts.body.weight(.medium))
                        .foregroundStyle(Theme.Colors.ink)
                        .lineLimit(2)
                    // 글이 있는 여행. 제목 아래 줄과 같은 그림이다(`FolderBlogLinkRow`).
                    if hasBlog {
                        Image(systemName: "doc.text")
                            .font(Theme.Fonts.label)
                            .foregroundStyle(isSelected ? Theme.Colors.ink : Theme.Colors.pencil)
                    }
                }
                Text(details.joined(separator: " · "))
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(isSelected ? Theme.Colors.ink : Theme.Colors.pencil)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(8)
        .background(isSelected ? Theme.Colors.accent : .clear)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([trip.card.folder.name] + details + (hasBlog ? ["블로그 글 있음"] : [])).joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
