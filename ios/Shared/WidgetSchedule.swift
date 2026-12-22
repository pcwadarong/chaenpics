import Foundation

extension WidgetSource {
    /// `key`를 되돌린다. 모르는 글이면 nil이다.
    init?(key: String) {
        if key == "favorites" {
            self = .favorites
        } else if key.hasPrefix("folder:") {
            self = .folder(id: String(key.dropFirst("folder:".count)))
        } else if key.hasPrefix("tag:") {
            self = .tag(id: String(key.dropFirst("tag:".count)))
        } else {
            return nil
        }
    }
}

/// "위젯 편집"에서 고른 값.
struct WidgetSelection: Hashable, Sendable {
    /// 저장된 값을 알아보지 못하면 nil이다.
    var source: WidgetSource? = .favorites
    var onThisDayFirst = true
}

/// 위젯 한 칸에 그릴 것.
enum WidgetSlot: Hashable, Sendable {
    case photo(WidgetShownPhoto)
    case empty(WidgetEmpty)
    /// 시스템이 내용을 받기 전에 잠깐 그리는 모양. 빈 상태 문구 대신 사진 칸만 보인다.
    case placeholder
}

enum WidgetEmpty: Hashable, Sendable {
    /// 앱이 아직 목록을 쓴 적이 없다.
    case notReady
    /// 고른 곳에 사진이 없거나, 고른 태그의 인물을 숨겨 목록이 없다.
    case noPhotos

    var message: String {
        switch self {
        case .notReady: "앱을 한 번 열어 주세요"
        case .noPhotos: "보여줄 사진이 없어요"
        }
    }
}

struct WidgetShownPhoto: Hashable, Sendable {
    let photo: WidgetPhoto
    let source: WidgetSource
    /// 고른 곳의 이름. "즐겨찾기", "여행", "콩이"
    let sourceTitle: String
    /// 그날 기준으로 몇 년 전 오늘인지. 오늘과 달과 날이 다르면 nil이다.
    let yearsAgo: Int?

    /// 작은 위젯의 위 칩. "★ 즐겨찾기", "여행"
    var sourceChip: String { source == .favorites ? "★ \(sourceTitle)" : sourceTitle }

    /// 중간 위젯의 첫 줄. "여행 폴더에서", "1년 전 오늘 · 여행 폴더에서"
    var sourceLine: String {
        let from = switch source {
        case .favorites: "즐겨찾기에서"
        case .folder: "\(sourceTitle) 폴더에서"
        case .tag: "\(sourceTitle) 태그에서"
        }
        return yearsAgoText.map { "\($0) · \(from)" } ?? from
    }

    /// "1년 전 오늘"
    var yearsAgoText: String? { yearsAgo.map { "\($0)년 전 오늘" } }

    /// "2025.08.14"
    var dateText: String { photo.day.replacingOccurrences(of: "-", with: ".") }

    /// 위젯을 누르면 열 주소. 앱에서 여는 일은 #20의 다음 조각에서 한다.
    var url: URL? {
        var components = URLComponents()
        components.scheme = "chaenpics"
        components.host = "photo"
        components.queryItems = [URLQueryItem(name: "id", value: photo.photoId)]
        return components.url
    }
}

/// 앱이 써 둔 목록에서 시간마다 보여줄 사진을 고른다. 네트워크와 저장소를 쓰지 않는다.
enum WidgetSchedule {
    static let interval: TimeInterval = 3600
    /// 한 번에 넘기는 칸 수. 하루치다.
    static let slotsPerTimeline = 24

    /// 하루치 차례가 시작하는 시각(기기 시간대). "n년 전 오늘 먼저"를 켜면 이때부터 그 사진이 나온다.
    /// 자정부터 세면 앞의 몇 장이 자는 동안 지나간다.
    static let firstHour = 7

    /// `start`부터 1시간마다의 칸. 첫 칸은 `start`이고 다음 칸부터 정시에 바뀐다.
    /// 몇 번째 사진인지는 목록을 만든 날(`feeds.day`)의 자정부터 센다. 앱을 열고 닫아 그날 목록을 다시 써도
    /// 하루치 순서가 같아서, 같은 시각에는 같은 사진이 나온다. `hasThumbnail`이 false인 사진은 건너뛴다.
    static func slots(
        feeds: WidgetFeeds?,
        selection: WidgetSelection,
        from start: Date,
        timeZone: TimeZone,
        count: Int = slotsPerTimeline,
        hasThumbnail: (WidgetPhoto) -> Bool = { _ in true }
    ) -> [(date: Date, slot: WidgetSlot)] {
        guard let feeds else { return [(start, .empty(.notReady))] }
        // 숨긴 인물의 태그와 지운 폴더는 목록이 없다.
        guard let source = selection.source, let feed = feeds.feed(for: source),
              let anchor = midnight(of: feeds.day, in: timeZone)
        else { return [(start, .empty(.noPhotos))] }

        let first = max(0, Int((start.timeIntervalSince(anchor) / interval).rounded(.down)))
        return (0..<count).map { offset in
            let index = first + offset
            let date = offset == 0 ? start : anchor.addingTimeInterval(TimeInterval(index) * interval)
            let today = day(of: date, in: timeZone)
            let photos = order(feed, onThisDayFirst: selection.onThisDayFirst && feeds.day == today).filter(hasThumbnail)
            guard !photos.isEmpty else { return (date, .empty(.noPhotos)) }
            let photo = photos[(index - firstHour).positiveModulo(photos.count)]
            return (date, .photo(WidgetShownPhoto(
                photo: photo, source: source, sourceTitle: feed.title, yearsAgo: yearsAgo(photo.day, today: today)
            )))
        }
    }

    /// "n년 전 오늘"은 목록을 만든 날에만 앞에 놓는다. 앱을 며칠 안 열면 목록이 묵어서 다른 날의 사진이기 때문이다.
    /// 앞에 놓지 않을 때도 고른 곳의 사진이라 뒤에 넣는다.
    static func order(_ feed: WidgetFeed, onThisDayFirst: Bool) -> [WidgetPhoto] {
        onThisDayFirst ? feed.onThisDay + feed.picks : feed.picks + feed.onThisDay
    }

    /// `day`가 `today`와 달과 날이 같고 해가 앞서면 몇 년 전인지. 둘 다 "2026-12-22"다.
    static func yearsAgo(_ day: String, today: String) -> Int? {
        guard day.dropFirst(4) == today.dropFirst(4),
              let year = Int(day.prefix(4)), let thisYear = Int(today.prefix(4)), year < thisYear
        else { return nil }
        return thisYear - year
    }

    /// `timeZone` 기준의 "2026-12-22". 앱이 목록의 `day`를 정하는 기준(기기 시간대)과 같다.
    static func day(of date: Date, in timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "2026-12-22"의 `timeZone` 기준 0시. 글을 읽지 못하면 nil이다.
    static func midnight(of day: String, in timeZone: TimeZone) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}

private extension Int {
    func positiveModulo(_ divisor: Int) -> Int { (self % divisor + divisor) % divisor }
}
