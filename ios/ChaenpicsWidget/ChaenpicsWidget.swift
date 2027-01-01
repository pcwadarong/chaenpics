import SwiftUI
import WidgetKit

@main
struct ChaenpicsWidgets: WidgetBundle {
    var body: some Widget {
        PhotoWidget()
    }
}

/// 사진만 가장자리까지 채운다(소유자 결정, 2026-12-30). 글과 테두리는 두지 않고, 모서리는 시스템이 자른다.
/// 앱이 공유 폴더에 써 둔 목록과 썸네일만 읽고 네트워크는 쓰지 않는다.
struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "PhotoWidget", intent: PhotoWidgetIntent.self, provider: PhotoProvider()) { entry in
            PhotoWidgetView(entry: entry)
        }
        .configurationDisplayName("사진")
        .description("즐겨찾기, 폴더, 태그·인물의 사진을 1시간마다 바꿔 보여줘요")
        .supportedFamilies([.systemSmall, .systemMedium])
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
        entries(for: configuration.selection, family: context.family, from: .now, count: 1)[0]
    }

    func timeline(for configuration: PhotoWidgetIntent, in context: Context) async -> Timeline<PhotoEntry> {
        Timeline(entries: entries(for: configuration.selection, family: context.family, from: .now), policy: .atEnd)
    }

    private func entries(
        for selection: WidgetSelection, family: WidgetFamily, from start: Date, count: Int = WidgetSchedule.slotsPerTimeline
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
            // 중간 것은 가로로 잘라 둔 썸네일을 쓴다. 앱이 아직 만들지 않았으면 정사각형을 늘려 그린다.
            let wide = WidgetStore.wideName(of: shown.photo.thumbnail)
            let name = family == .systemMedium && thumbnails.contains(wide) ? wide : shown.photo.thumbnail
            return PhotoEntry(date: date, slot: slot, imageURL: store?.thumbnailURL(name))
        }
    }
}

struct PhotoWidgetView: View {
    let entry: PhotoEntry

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .containerBackground(Theme.Colors.paper, for: .widget)
            // 앱의 테마와 상관없이 지금 모양 그대로 둔다. 사진만 보이는 위젯이라 빈 칸의 색만 달라진다.
            .environment(\.colorScheme, .light)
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
            ThumbnailImage(url: entry.imageURL)
                .accessibilityElement()
                .accessibilityLabel(shown.accessibilityLabel)
                .accessibilityAddTraits(.isImage)
                .widgetURL(shown.url)
        }
    }
}

/// 앱이 위젯 크기에 맞춰 잘라 둔 썸네일. 파일이 없으면 옅은 칸으로 둔다.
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
        // 최소를 0으로 두지 않으면 썸네일의 원래 픽셀 크기가 이겨서 위젯 밖으로 넘친다.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .clipped()
    }
}
