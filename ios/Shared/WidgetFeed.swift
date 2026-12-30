import Foundation

/// 위젯이 사진을 고르는 곳. 시안의 "위젯 편집"에 나오는 세 가지다.
enum WidgetSource: Hashable, Sendable, Codable {
    case favorites
    /// 하위 폴더의 사진까지 들어 있다. 시안의 "여행 폴더에서"가 하위 폴더 `2026.10 제주`의 사진을 보여준다.
    case folder(id: String)
    /// 사람과 반려동물도 태그다.
    case tag(id: String)

    /// 파일 이름이나 난수의 씨앗처럼 글자로 써야 할 때의 값. "favorites", "folder:folder-travel"
    var key: String {
        switch self {
        case .favorites: "favorites"
        case .folder(let id): "folder:\(id)"
        case .tag(let id): "tag:\(id)"
        }
    }
}

/// 위젯에 놓을 사진 한 장. 위젯은 사진만 그리고, 날짜는 VoiceOver로만 읽는다.
/// 예전 목록에 있던 `folderName`, `memo`, `film`은 읽을 때 건너뛴다.
struct WidgetPhoto: Hashable, Sendable, Codable {
    let photoId: String
    /// 작은 위젯의 정사각형 썸네일. `WidgetStore.thumbnailURL(_:)`에 넣는 파일 이름이다.
    /// 중간 위젯의 가로 썸네일 이름은 여기서 정한다(`WidgetStore.wideName(of:)`).
    let thumbnail: String
    /// 찍은 곳 기준의 날짜. "2026-10-02"
    let day: String
}

struct WidgetFeed: Hashable, Sendable, Codable {
    let source: WidgetSource
    /// 고른 곳의 이름. "즐겨찾기", "여행", "콩이"
    let title: String
    /// `WidgetFeeds.day`와 달과 날이 같고 해가 앞선 사진. 최근 해가 먼저다. "n년 전 오늘 먼저"를 켰을 때 앞에 놓는다.
    let onThisDay: [WidgetPhoto]
    /// 하루 동안 1시간마다 넘겨 보여줄 사진. `onThisDay`의 사진은 들어 있지 않다.
    let picks: [WidgetPhoto]
    /// 위젯 편집의 목록에 쓸 이름. 하위 폴더는 상위 폴더 이름을 붙인다. "2026.10 제주 / 1일차"
    /// 없으면 `title`을 쓴다. 이 칸이 없던 목록도 그대로 읽힌다.
    var choiceTitle: String? = nil
}

/// 앱이 공유 폴더에 쓰는 위젯 목록 전체. 썸네일을 다 쓴 뒤에 한 파일로 바꿔 넣어서, 위젯이 반쯤 쓴 목록을 읽지 않는다.
struct WidgetFeeds: Hashable, Sendable, Codable {
    static let currentVersion = 1

    /// 모양이 바뀌면 올린다. 위젯은 모르는 판이면 읽지 않는다.
    let version: Int
    let generatedAt: Date
    /// 목록을 만든 날. 기기 시간대 기준의 "2026-12-22"다. `onThisDay`는 이 날에만 맞다.
    let day: String
    let feeds: [WidgetFeed]

    func feed(for source: WidgetSource) -> WidgetFeed? { feeds.first { $0.source == source } }
}

/// 앱과 위젯이 같이 쓰는 폴더. App Group 안에 있다.
struct WidgetStore: Sendable {
    /// 번들 id `com.pcwadarong.chaenpics`를 따른다. `project.yml`의 두 entitlements와 같아야 한다.
    static let appGroupId = "group.com.pcwadarong.chaenpics"

    let root: URL

    /// App Group을 쓸 수 없는 빌드면 nil이다.
    static func shared() -> WidgetStore? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupId)
            .map { WidgetStore(root: $0.appending(path: "Widget", directoryHint: .isDirectory)) }
    }

    var feedsURL: URL { root.appending(path: "feeds.json") }
    /// 위젯 썸네일만 두는 곳. 앱은 이 폴더 안의 `.jpg`만 지운다.
    var thumbnailsURL: URL { root.appending(path: "Thumbnails", directoryHint: .isDirectory) }

    func thumbnailURL(_ name: String) -> URL { thumbnailsURL.appending(path: name) }

    /// 정사각형 썸네일 `abc.jpg`와 같은 사진의 가로 썸네일 `abc-wide.jpg`. 목록에 칸을 더하지 않고 이름으로 짝을 지어서,
    /// 가로 썸네일이 생기기 전의 목록도 그대로 읽히고 위젯은 정사각형으로 대신 그린다.
    static func wideName(of thumbnail: String) -> String {
        let base = thumbnail.hasSuffix(".jpg") ? String(thumbnail.dropLast(4)) : thumbnail
        return base + "-wide.jpg"
    }

    /// 아직 쓴 적이 없거나 판이 다르면 nil이다.
    func readFeeds() throws -> WidgetFeeds? {
        guard FileManager.default.fileExists(atPath: feedsURL.path(percentEncoded: false)) else { return nil }
        let feeds = try Self.decoder.decode(WidgetFeeds.self, from: Data(contentsOf: feedsURL))
        return feeds.version == WidgetFeeds.currentVersion ? feeds : nil
    }

    static let decoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let encoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
}
