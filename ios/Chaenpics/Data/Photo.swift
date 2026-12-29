import CoreLocation
import Foundation

/// `docs/PLAN.md` 데이터 모델의 `photos` 한 줄.
struct Photo: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        case photo, video, live, screenshot
        case screenRecording = "screen_recording"
        case filmScan = "film_scan"
    }

    enum Source: String, Sendable, Codable {
        case photoLibrary = "photo_library"
        case filmScan = "film_scan"
    }

    let id: String
    var folderId: String

    let sha256: String
    let r2Key: String
    let thumbSmKey: String
    let thumbLgKey: String
    let mime: String
    let bytes: Int
    let width: Int
    let height: Int
    let durationMs: Int?
    /// 라이브를 끄고 켜면 `photo`와 `live` 사이를 오간다.
    var kind: Kind
    /// 라이브 포토의 짧은 영상이 있는 R2 키. `live/{영상의 sha256}.mov`라 영상의 해시도 여기서 읽는다.
    /// 라이브 포토가 아니거나 영상 없이 기록했거나 라이브를 끈 사진이면 nil이다.
    var liveVideoKey: String?
    /// 함께 찍은 파일(RAW와 JPEG)의 묶음 번호. 같은 번호의 사진은 한 칸으로 묶어 보인다. 혼자인 사진은 nil이다.
    /// 묶음은 보이는 방식일 뿐이라 휴지통과 되살리기는 한 장씩이다(api/README "묶음").
    var bundleId: String? = nil
    /// 라이브를 끈 시각. 영상이 서버에 남아 다시 켤 수 있을 때만 있다. 끈 지 30일이 넘어 영상을 지우면 nil이라
    /// 영상 없이 기록한 사진과 구별되지 않는다(api/README "영상 끄기").
    var liveVideoOffAt: Date? = nil
    var favorite: Bool
    let filmStock: String?
    /// "07"처럼 앞의 0까지 보여주는 이름이라 숫자가 아니다.
    let rollNo: String?

    let takenAtOriginal: Date
    var takenAtOverride: Date?
    /// 찍은 곳의 UTC 기준 시차(분). 날짜는 `localDay(of:)`로 계산한다.
    let tzOffset: Int
    let lat: Double?
    let lng: Double?
    /// 위치가 없는 사진에 같은 날 사진의 장소를 빌려 오면 여기에만 쓴다. 파일의 `lat`, `lng`는 그대로다(AGENTS.md 0-4).
    var locationOverride: Coordinate?
    /// `location`의 짧은 이름. "애월"처럼 날짜 옆에 붙는다. 위치가 있어도 이름을 아직 찾지 못했으면 nil이다.
    var placeName: String?
    /// 지도에 쓰는 긴 이름. "애월읍 · 제주"처럼 읍·면·동과 시·도를 적는다. 없으면 nil이다.
    var placeDetail: String?

    let source: Source
    let sourceAssetId: String?
    /// 원본을 가져올 때의 이름. 저장 키는 내용 해시라 여기에만 남고, 서로 같을 수 있다.
    let fileName: String
    let importedAt: Date
    /// EXIF 원문. 고치거나 걸러내지 않고 문자열 그대로 둔다.
    let exifJson: String?
    var deletedAt: Date?
    /// 폰이 잰 선명도(`SharpnessAnalyzer`). 클수록 선명하다. 아직 재지 않았으면 nil이다.
    /// 사진 정보가 아니라 사진에서 계산한 값이라 되돌리지 않는다. 서버의 `revision`을 바꾸지 않아서 다음에 목록을 받을 때 맞춰진다.
    var blurScore: Double? = nil
    /// 서버가 정규화한 편집 글자(docs/PHOTO_EDIT.md 1-3). 편집이 없으면 nil이다. 풀지 않고 그대로 들고 있다가
    /// 그릴 때 `edit`로 풀고, 저장할 때 그대로 되돌려 보낸다. 모르는 버전이어도 목록과 캐시 읽기가 실패하지 않는다.
    var editJson: String? = nil
    /// "새 사진으로 저장"으로 만든 사진이면 바탕 사진의 id. 정보 화면에만 쓴다.
    var editedFromId: Photo.ID? = nil
    /// `takenAtOriginal`이 EXIF(영상은 QuickTime)의 촬영 시각에서 왔는지. DB 칸이 아니라 서버가 목록을 줄 때 계산한다(api/README "라우트").
    /// 이 값을 주기 전의 서버이거나 그 전에 받아 둔 줄이면 nil이고, 모르는 것으로 본다(`dateCertainty`).
    var takenAtFromExif: Bool? = nil
}

/// 사진 한 장의 선명도(`POST /photos/blur`의 한 줄).
struct BlurScore: Hashable, Sendable, Codable {
    let id: Photo.ID
    let blurScore: Double
}

struct Coordinate: Hashable, Sendable, Codable {
    let lat: Double
    let lng: Double

    /// 지구 표면을 따라 잰 곧은 거리(미터).
    func distance(to other: Coordinate) -> CLLocationDistance {
        CLLocation(latitude: lat, longitude: lng).distance(from: CLLocation(latitude: other.lat, longitude: other.lng))
    }
}

extension Photo {
    /// 화면에 보여줄 찍은 시각. 바꾼 값이 있으면 그 값이 먼저다.
    var takenAt: Date { takenAtOverride ?? takenAtOriginal }

    /// 화면에 보여줄 위치. 바꾼 값이 있으면 그 값이 먼저다.
    var location: Coordinate? {
        if let locationOverride { return locationOverride }
        guard let lat, let lng else { return nil }
        return Coordinate(lat: lat, lng: lng)
    }

    /// 길게 눌러 재생할 짧은 영상이 있는지. 영상 없이 기록한 라이브 포토는 사진으로만 다룬다.
    var hasLiveVideo: Bool { kind == .live && liveVideoSha256 != nil }

    /// 받은 영상이 이 사진의 것인지 맞춰 볼 해시. 키의 모양이 다르면 맞춰 볼 수 없어서 영상이 없는 것으로 본다.
    var liveVideoSha256: String? {
        guard let liveVideoKey, liveVideoKey.hasPrefix("live/"), liveVideoKey.hasSuffix(".mov") else { return nil }
        let hash = liveVideoKey.dropFirst("live/".count).dropLast(".mov".count).lowercased()
        return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
    }

    /// 라이브를 끄고 켤 때 함께 바뀌는 값.
    struct LiveVideo: Hashable, Sendable {
        var kind: Kind
        var key: String?
        var offAt: Date?

        /// 끈 지 30일이 넘어 서버가 영상을 지운 뒤의 모습. 서버가 409 `live_video_erased`로 알려 주면 화면을 이렇게 맞춘다.
        static let erased = LiveVideo(kind: .photo, key: nil, offAt: nil)
    }

    var liveVideo: LiveVideo { LiveVideo(kind: kind, key: liveVideoKey, offAt: liveVideoOffAt) }

    /// 끈 라이브를 다시 켤 수 있는지. 영상을 지운 뒤에는 켤 수 없다.
    var canTurnLiveVideoOn: Bool { liveVideoOffAt != nil }

    /// 끈 영상이 지워지기까지 남은 날. 휴지통처럼 30일을 센다(`TrashedPhoto.status(at:)`). 끄지 않았으면 nil이고, 날이 지났으면 0이다.
    func liveVideoDaysLeft(at now: Date) -> Int? {
        guard let liveVideoOffAt else { return nil }
        let day: TimeInterval = 24 * 60 * 60
        return min(max(Int((30 - now.timeIntervalSince(liveVideoOffAt) / day).rounded(.up)), 0), 30)
    }

    /// 동영상과 화면 녹화의 길이.
    var duration: Duration? { durationMs.map { .milliseconds($0) } }

    /// 찍은 곳의 달력과 시계를 GMT로 옮긴 시각. 날짜 선택기를 GMT로 두면 어느 나라에서 열어도 찍은 곳의 날짜가 보인다.
    var localClock: Date { takenAt.addingTimeInterval(TimeInterval(tzOffset * 60)) }

    /// 시각은 지금 보이는 값 그대로 두고 날짜만 옮긴다. `day`는 `localClock`처럼 GMT로 읽는다.
    /// 파일에 찍힌 시각과 같아지면 바꾼 값을 남기지 않는다.
    func takenAtMoved(to day: Date) -> PhotoEdits.Override<Date> {
        let secondsPerDay: TimeInterval = 86_400
        let dayCount = { (date: Date) in (date.timeIntervalSince1970 / secondsPerDay).rounded(.down) }
        let moved = takenAt.addingTimeInterval((dayCount(day) - dayCount(localClock)) * secondsPerDay)
        return override(with: moved)
    }

    /// 지금 보이는 시각에서 `minutes`만큼 민다. 찍은 곳의 시차는 그대로라, 자정을 넘으면 날짜도 바뀐다.
    func takenAtShifted(byMinutes minutes: Int) -> PhotoEdits.Override<Date> {
        override(with: takenAt.shifted(byMinutes: minutes))
    }

    private func override(with date: Date) -> PhotoEdits.Override<Date> {
        date == takenAtOriginal ? .clear : .set(date)
    }

    /// `day`로 옮기면 보이는 날짜가 달라지는지.
    func changesDay(to day: Date) -> Bool { takenAtMoved(to: day) != takenAtMoved(to: localClock) }

    /// 찍은 곳 기준의 날짜. "2026-10-02" 형식이라 날짜 메모의 `targetId`와 바로 비교된다.
    /// 기기 시간대로 계산하면 다른 나라에서 열었을 때 찍은 날이 바뀐다.
    func localDay(of date: Date) -> String {
        date.addingTimeInterval(TimeInterval(tzOffset * 60)).gmtDay
    }

    /// 찍은 곳 기준의 날짜와 시각. "2026.10.02 14:30"
    func localTimeText(of date: Date) -> String {
        "\(DayText.dotted(localDay(of: date))) \(date.addingTimeInterval(TimeInterval(tzOffset * 60)).gmtClock)"
    }

    /// "2026.10.02 · 애월"처럼 사진 옆에 붙는 글. 장소 이름이 없으면 날짜만 나온다.
    var dayAndPlace: String {
        [DayText.dotted(localDay(of: takenAt)), placeName].compactMap(\.self).joined(separator: " · ")
    }

    /// 사진 칸과 큰 사진의 오른쪽 아래에 얹는 글. 동영상은 길이(자른 동영상은 자른 길이), 길게 눌러 재생할 영상이 있는 라이브 포토는 LIVE.
    var badgeText: String? {
        if let shownDuration { return shownDuration.clockText }
        return hasLiveVideo ? "LIVE" : nil
    }

    /// VoiceOver가 사진 칸에서 읽는 글.
    var spokenSummary: String {
        let kindName = switch kind {
        case .photo: "사진"
        case .live: hasLiveVideo ? "라이브 포토" : "사진"
        case .video: "동영상"
        case .screenshot: "스크린샷"
        case .screenRecording: "화면 녹화"
        case .filmScan: "필름 사진"
        }
        return "\(kindName), \(dayAndPlace)"
    }
}
