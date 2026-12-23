import SwiftUI
import WidgetKit

@main
struct ChaenpicsWidgets: WidgetBundle {
    var body: some Widget {
        PhotoWidget()
    }
}

/// 시안 `docs/mockups/Widget.dc.html`. 앱이 공유 폴더에 써 둔 목록과 썸네일만 읽고 네트워크는 쓰지 않는다.
struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PhotoWidget", intent: PhotoWidgetIntent.self, provider: PhotoProvider()) { entry in
            PhotoWidgetView(entry: entry)
        }
        .configurationDisplayName("사진")
        .description("즐겨찾기, 폴더, 태그·인물의 사진을 1시간마다 바꿔 보여줘요")
        .supportedFamilies([.systemSmall, .systemMedium])
        // 시안의 사진은 위젯 가장자리까지 닿는다.
        .contentMarginsDisabled()
    }
}

struct PhotoEntry: TimelineEntry {
    let date: Date
    let slot: WidgetSlot
    /// 썸네일 파일. 이미지는 그릴 때 읽는다. 하루치를 미리 읽어 두면 위젯 메모리 한도를 넘는다.
    let imageURL: URL?
}

struct PhotoProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry {
        PhotoEntry(date: .now, slot: .placeholder, imageURL: nil)
    }

    func snapshot(for configuration: PhotoWidgetIntent, in context: Context) async -> PhotoEntry {
        entries(for: configuration.selection, from: .now, count: 1)[0]
    }

    func timeline(for configuration: PhotoWidgetIntent, in context: Context) async -> Timeline<PhotoEntry> {
        Timeline(entries: entries(for: configuration.selection, from: .now), policy: .atEnd)
    }

    private func entries(
        for selection: WidgetSelection, from start: Date, count: Int = WidgetSchedule.slotsPerTimeline
    ) -> [PhotoEntry] {
        let store = WidgetStore.shared()
        let thumbnails = store.flatMap {
            try? FileManager.default.contentsOfDirectory(atPath: $0.thumbnailsURL.path(percentEncoded: false))
        }
        .map(Set.init) ?? []
        return WidgetSchedule.slots(
            feeds: try? store?.readFeeds(),
            selection: selection,
            from: start,
            timeZone: .current,
            count: count,
            hasThumbnail: { thumbnails.contains($0.thumbnail) }
        )
        .map { date, slot in
            guard case .photo(let shown) = slot else { return PhotoEntry(date: date, slot: slot, imageURL: nil) }
            return PhotoEntry(date: date, slot: slot, imageURL: store?.thumbnailURL(shown.photo.thumbnail))
        }
    }
}

struct PhotoWidgetView: View {
    let entry: PhotoEntry

    @Environment(\.widgetFamily) private var family

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                // 모서리는 시스템이 둥글게 자른다. 외곽선도 그 모양을 따라야 모서리에서 끊기지 않는다.
                ContainerRelativeShape().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline)
            }
            .foregroundStyle(Theme.Colors.ink)
            .containerBackground(Theme.Colors.paper, for: .widget)
    }

    @ViewBuilder
    private var content: some View {
        switch entry.slot {
        case .placeholder:
            ThumbnailImage(url: nil)
        case .empty(let empty):
            Text(empty.message)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .multilineTextAlignment(.center)
                .padding(12)
        case .photo(let shown):
            Group {
                switch family {
                case .systemMedium: MediumPhotoView(shown: shown, imageURL: entry.imageURL)
                default: SmallPhotoView(shown: shown, imageURL: entry.imageURL)
                }
            }
            .widgetURL(shown.url)
        }
    }
}

/// 작은 것. "n년 전 오늘"이면 사진 아래에 고른 곳과 몇 년 전인지를, 아니면 사진 위에 고른 곳과 날짜를 얹는다.
private struct SmallPhotoView: View {
    let shown: WidgetShownPhoto
    let imageURL: URL?

    var body: some View {
        if let yearsAgo = shown.yearsAgoText {
            VStack(spacing: 0) {
                ThumbnailImage(url: imageURL)
                Rectangle().fill(Theme.Colors.ink).frame(height: Theme.Shape.outline)
                VStack(alignment: .leading, spacing: 1) {
                    Text(shown.sourceTitle).font(Theme.Fonts.caption.weight(.bold))
                    Text(yearsAgo).font(Theme.Fonts.meta(.small)).foregroundStyle(Theme.Colors.pencil)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        } else {
            ThumbnailImage(url: imageURL)
                .overlay(alignment: .topLeading) {
                    Text(shown.sourceChip)
                        .font(Theme.Fonts.meta(.small))
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Theme.Colors.white)
                        .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.divider) }
                        .padding(8)
                }
                .overlay(alignment: .bottomLeading) {
                    MetaBadge(text: shown.dateText).padding(8)
                }
        }
    }
}

/// 중간 것. 왼쪽은 정사각형 사진, 오른쪽은 고른 곳, 사진이 든 폴더, 메모 한 줄, 필름 정보.
private struct MediumPhotoView: View {
    let shown: WidgetShownPhoto
    let imageURL: URL?

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                ThumbnailImage(url: imageURL).frame(width: proxy.size.height)
                Rectangle().fill(Theme.Colors.ink).frame(width: Theme.Shape.outline)
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(shown.sourceLine)
                            .font(Theme.Fonts.meta(.small))
                            .foregroundStyle(Theme.Colors.pencil)
                            .lineLimit(1)
                        Text(shown.photo.folderName)
                            .font(Theme.Fonts.widgetTitle)
                            // 시안의 -0.03em. 16pt 기준이다.
                            .tracking(-0.48)
                            .lineLimit(1)
                        if let memo = shown.photo.memo {
                            Text(memo).font(Theme.Fonts.caption).lineSpacing(4).lineLimit(3)
                        }
                    }
                    Spacer(minLength: 4)
                    if let film = shown.photo.film {
                        Text(film).font(Theme.Fonts.meta(.small)).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(12)
            }
        }
    }
}

/// 앱이 정사각형으로 잘라 둔 썸네일. 파일이 없으면 종이 바탕으로 둔다.
private struct ThumbnailImage: View {
    let url: URL?

    var body: some View {
        Group {
            if let url, let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.Colors.line
            }
        }
        // 최소를 0으로 두지 않으면 510px 썸네일의 원래 크기가 이겨서 아래 띠를 위젯 밖으로 밀어낸다.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}
