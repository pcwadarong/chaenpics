import SwiftUI
import WidgetKit

// 앱이 쓴 목록을 위젯이 읽는지 보는 자리다. 시안의 화면과 "위젯 편집"은 다음 작업(#20 위젯 화면)에서 이 자리를 바꾼다.

@main
struct ChaenpicsWidgets: WidgetBundle {
    var body: some Widget {
        PhotoWidget()
    }
}

struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PhotoWidget", provider: PhotoProvider()) { entry in
            PhotoWidgetView(entry: entry)
        }
        .configurationDisplayName("사진")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PhotoEntry: TimelineEntry {
    let date: Date
    let photo: WidgetPhoto?
    let image: UIImage?
}

struct PhotoProvider: TimelineProvider {
    func placeholder(in context: Context) -> PhotoEntry { PhotoEntry(date: .now, photo: nil, image: nil) }

    func getSnapshot(in context: Context, completion: @escaping (PhotoEntry) -> Void) {
        completion(entries(from: .now).first ?? placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PhotoEntry>) -> Void) {
        let entries = entries(from: .now)
        completion(Timeline(entries: entries.isEmpty ? [placeholder(in: context)] : entries, policy: .atEnd))
    }

    /// 즐겨찾기를 1시간마다 한 장씩 넘긴다.
    private func entries(from start: Date) -> [PhotoEntry] {
        guard let store = WidgetStore.shared(), let feed = try? store.readFeeds()?.feed(for: .favorites) else { return [] }
        return (feed.onThisDay + feed.picks).enumerated().map { index, photo in
            PhotoEntry(
                date: start.addingTimeInterval(TimeInterval(index * 3600)),
                photo: photo,
                image: UIImage(contentsOfFile: store.thumbnailURL(photo.thumbnail).path(percentEncoded: false))
            )
        }
    }
}

struct PhotoWidgetView: View {
    let entry: PhotoEntry

    var body: some View {
        Group {
            if let image = entry.image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text("사진 없음").font(.caption)
            }
        }
        .containerBackground(Color(white: 0.96), for: .widget)
    }
}
