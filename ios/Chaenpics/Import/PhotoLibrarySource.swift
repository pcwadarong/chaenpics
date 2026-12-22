import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 아이폰 사진 앱. 읽기만 한다. 지우거나 고치는 길은 이 프로토콜에 두지 않는다.
protocol PhotoLibrarySource: Sendable {
    func access() async -> LibraryAccess
    /// 아직 묻지 않았을 때만 시스템 확인창이 뜬다. 이미 답했으면 그 답을 돌려준다.
    func requestAccess() async -> LibraryAccess
    /// 찍은 시각이 `period` 안인 것. 오래된 것부터.
    func assets(takenIn period: DateInterval) async throws -> [LibraryAsset]
    /// 직접 고른 것. 고른 순서를 지키고, 그사이 사진 앱에서 지워진 것은 빠진다.
    func assets(ids: [LibraryAsset.ID]) async throws -> [LibraryAsset]
    /// 원본 파일들. 고친 버전과 미리보기 파일은 빼고 찍은 그대로의 것만.
    func resources(of id: LibraryAsset.ID) async throws -> [LibraryResource]
    /// 원본 파일을 바이트 그대로 `url`에 쓴다. iCloud에만 있으면 받아서 쓴다.
    func write(_ resource: LibraryResource, of id: LibraryAsset.ID, to url: URL) async throws
    /// 사진 앱에서 지우면 서버에 없는 무언가를 잃을 수 있는 사진과 그 까닭. 없는 id는 답에 없다.
    /// 사진마다 파일 목록을 읽어 느리므로 사진 앱에서 지울 사진을 고를 때만 부른다.
    func deletionCautions(of ids: [LibraryAsset.ID]) async throws -> [LibraryAsset.ID: LibraryCaution]
    /// 필름 스캔인지 가를 파일 이름과 EXIF의 찍은 시각. 사진마다 파일을 열어 느리므로 묶일 만한 사진에만 부른다
    /// (`FilmScanBatch.possibleIds`). 읽지 못한 사진은 답에 없다. 모르는 사진을 필름으로 묶지 않는다.
    func filmScanItems(of assets: [LibraryAsset]) async throws -> [FilmScanBatch.Item]
    /// 묻는 화면에 보일 작은 그림. 읽지 못하면 nil이다.
    func thumbnail(of id: LibraryAsset.ID, side: CGFloat) async -> UIImage?
}

extension PhotoLibrarySource {
    /// 필름 스캔을 다루지 않는 사진 앱(시험용)은 아무것도 묶지 않는다.
    func filmScanItems(of assets: [LibraryAsset]) async throws -> [FilmScanBatch.Item] { [] }
    func thumbnail(of id: LibraryAsset.ID, side: CGFloat) async -> UIImage? { nil }
}

extension FilmScanBatch.Item {
    /// 사진 앱의 사진과 원본 파일로 만든다. 들어온 시각은 사진 앱의 날짜(`creationDate`)다. 공개 API에 넣은 시각이 따로 없고,
    /// 찍은 시각이 없는 파일은 사진 앱이 들어온 때를 날짜로 둔다.
    init(asset: LibraryAsset, fileName: String, original: CGImageSource?) {
        self.init(
            id: asset.id, fileName: fileName, addedAt: asset.takenAt ?? .distantPast,
            exifTakenAt: original.flatMap(Self.exifTakenAt), isScreenshot: asset.kind == .screenshot,
            isVideo: asset.kind == .video || asset.kind == .screenRecording
        )
    }

    /// EXIF의 찍은 시각(`DateTimeOriginal`). 스캐너가 쓰는 디지털화 시각(`DateTimeDigitized`)은 스캔한 때라 보지 않는다.
    /// 시각이 있는데 읽을 수 없는 모양이면 찍은 시각이 있는 사진으로 본다.
    static func exifTakenAt(_ source: CGImageSource) -> Date? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String
        else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = .gmt
        format.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return format.date(from: text) ?? .distantPast
    }
}

/// 사진 앱에서 지우면 잃는 것.
enum LibraryCaution: Hashable, Sendable {
    /// 사진 앱에서 고쳤다(자르기, 필터, 다듬은 동영상). 큐는 찍은 그대로의 원본만 올려 고친 모습은 서버에 없다.
    case edited
    /// 연속 촬영 묶음의 사진(대표든 아니든). 앱은 대표 한 장만 올리는데, 지우면 묶음 전체가 지워지는지 확인하지 못했다.
    case burst
    /// 사진 앱이 원본 파일 목록을 주지 않았다. 고쳤는지, 어떤 파일이 있는지 몰라 지우지 않는다.
    case filesUnknown
    /// 라이브 포토의 짧은 영상 파일이 있다. 사진 앱에서 라이브를 끄면 종류는 사진인데 이 파일이 남을 수 있다.
    /// 종류로는 알 수 없어 따로 알린다. 서버에도 영상이 있으면 지워도 된다.
    case pairedVideo
}

enum LibraryAccess: Sendable, Equatable {
    case notDetermined
    case authorized
    /// 사용자가 고른 사진만 보인다.
    case limited
    case denied

    var canRead: Bool { self == .authorized || self == .limited }
}

/// 사진 앱의 사진이나 동영상 하나.
/// 업로드 큐가 디스크에 남기므로 `Codable`이다.
struct LibraryAsset: Identifiable, Hashable, Sendable, Codable {
    /// 사진 앱이 붙인 id. 서버의 `source_asset_id`로 남아 같은 사진을 두 번 가져오지 않게 한다.
    let id: String
    let kind: Photo.Kind
    /// 사진 앱에 찍힌 시각이 없는 사진도 있다(에어드롭으로 받은 스캔 등).
    let takenAt: Date?
    let width: Int
    let height: Int
    let duration: Duration?
    /// 사진 앱이 아는 찍은 곳. 동영상도 있다. 서버의 `lat`, `lng`가 된다.
    var location: Coordinate? = nil

    /// `period`의 끝은 포함하지 않는다. 하루를 고르면 다음 날 0시에 찍은 사진은 빠진다.
    func isTaken(in period: DateInterval) -> Bool {
        guard let takenAt else { return false }
        return period.start <= takenAt && takenAt < period.end
    }
}

/// 사진 하나를 이루는 원본 파일 하나.
struct LibraryResource: Hashable, Sendable {
    enum Role: String, Hashable, Sendable, Codable {
        /// 사진이면 HEIC·JPEG·DNG, 동영상이면 MOV·MP4. 서버의 `sha256`은 이 파일의 해시다.
        case original
        /// RAW와 JPEG를 같이 찍었을 때 나머지 하나(`LibraryResource.rawPair`).
        case alternate
        /// 라이브 포토의 짧은 영상.
        case pairedVideo
    }

    let role: Role
    /// 사진 앱에 남은 원래 이름. "IMG_4021.HEIC"
    let fileName: String
    /// "public.heic", "com.apple.quicktime-movie"
    let uti: String
}

extension LibraryResource {
    var isRaw: Bool { UTType(uti)?.conforms(to: .rawImage) == true }

    /// RAW와 함께 찍은 사진의 두 파일. 원본과 짝(`alternate`) 중 하나가 RAW, 하나가 RAW가 아닌 사진일 때만이다.
    /// 사진 앱은 어느 쪽을 원본으로 둘지 사진마다 다르다(맥 사진 앱의 "RAW를 원본으로 사용"). 보이는 사진은 늘 JPEG 쪽이다.
    /// RAW 하나뿐인 사진(ProRAW)은 짝이 아니라 그 RAW가 원본이다.
    static func rawPair(in resources: [LibraryResource]) -> (picture: LibraryResource, raw: LibraryResource)? {
        let stills = resources.filter { $0.role == .original || $0.role == .alternate }
        guard stills.count == 2, stills.contains(where: { $0.role == .original }) else { return nil }
        let raws = stills.filter(\.isRaw)
        let pictures = stills.filter { !$0.isRaw && UTType($0.uti)?.conforms(to: .image) == true }
        guard raws.count == 1, pictures.count == 1 else { return nil }
        return (pictures[0], raws[0])
    }
}

enum LibraryReadError: Error, Equatable {
    /// 사진 앱에 접근할 수 없다.
    case noAccess
    /// 사진 앱에서 지워졌거나, 제한된 접근에서 빠졌다.
    case assetGone(LibraryAsset.ID)
    /// 원본 파일이 없다. 고친 버전만 남은 경우.
    case missingOriginal(LibraryAsset.ID)
    /// 원본이 둘 이상이다. 어느 쪽의 해시를 사진의 해시로 삼을지 정할 수 없다.
    case multipleOriginals(LibraryAsset.ID)
    /// 역할과 원래 이름이 같은 파일이 둘 이상이다. `write`에서 어느 쪽인지 가리킬 수 없다.
    case sameNamedResources(LibraryAsset.ID)
}
