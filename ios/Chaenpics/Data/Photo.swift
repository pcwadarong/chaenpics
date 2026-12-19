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
    let folderId: String

    let sha256: String
    let r2Key: String
    let thumbSmKey: String
    let thumbLgKey: String
    let mime: String
    let bytes: Int
    let width: Int
    let height: Int
    let durationMs: Int?
    let kind: Kind
    let favorite: Bool
    let filmStock: String?
    /// "07"처럼 앞의 0까지 보여주는 이름이라 숫자가 아니다.
    let rollNo: String?

    let takenAtOriginal: Date
    let takenAtOverride: Date?
    /// 찍은 곳의 UTC 기준 시차(분). 날짜는 기기 시간대가 아니라 이 값으로 계산해야
    /// 다른 나라에서 열어도 찍은 날이 바뀌지 않는다.
    let tzOffset: Int
    let lat: Double?
    let lng: Double?
    let locationOverride: Coordinate?

    let source: Source
    let sourceAssetId: String?
    let importedAt: Date
    /// EXIF 원문. 고치거나 걸러내지 않고 문자열 그대로 둔다.
    let exifJson: String?
    let deletedAt: Date?
}

struct Coordinate: Hashable, Sendable, Codable {
    let lat: Double
    let lng: Double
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
}
