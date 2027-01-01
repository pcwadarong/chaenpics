import CoreGraphics
import Foundation

/// 내보내기 시트에서 고르는 값. 처음 값은 시안에서 골라져 있는 값이다. 저장 방식만 예외로 각각 저장이다(아래 `packaging`).
struct ExportSettings: Hashable, Sendable, Codable {
    enum Quality: Hashable, Sendable, Codable {
        /// 받은 파일 그대로.
        case original
        /// 긴 변을 줄여 JPG로 만든다. 이보다 작은 사진은 키우지 않는다.
        case compressed(maxEdge: Int)
    }

    enum Packaging: Hashable, Sendable, Codable {
        case each
        case zip(keepsFolders: Bool)
    }

    enum Naming: Hashable, Sendable, Codable {
        /// 찍은 곳의 날짜와 시각. "20261002_1437.jpg"
        case takenAt
        /// 가져올 때의 파일 이름. "IMG_4007.HEIC"
        case original
    }

    /// 압축을 골랐을 때 동영상의 화질. 사진의 긴 변과 따로 고른다.
    enum Video: String, Hashable, Sendable, CaseIterable, Codable {
        case p1080 = "1080p"
        case p720 = "720p"
        case original

        /// 화면을 이 상자 안에 맞춘다. 가로로 찍었든 세로로 찍었든 긴 변과 짧은 변으로 본다.
        var box: (long: Int, short: Int)? {
            switch self {
            case .p1080: (1920, 1080)
            case .p720: (1280, 720)
            case .original: nil
            }
        }
    }

    /// 원본 화질에서 편집한 사진을 무엇으로 넣을지(docs/PHOTO_EDIT.md 3절). 압축은 늘 편집한 모습이다.
    enum EditedPhotos: String, Hashable, Sendable, CaseIterable, Codable {
        /// 원본 해상도로 다시 그린 새 파일. 바이트가 원본과 다르다.
        case edited
        /// 받은 원본 그대로.
        case originalFile
    }

    static let maxEdges = [2048, 1600, 1080]

    var quality = Quality.compressed(maxEdge: maxEdges[0])
    /// 프리셋에 이 값이 없던 때의 기본값도 1080p다.
    var video = Video.p1080
    /// 각각 저장이 처음 값이다(소유자 결정, 2027-01-02. 시안의 ZIP보다 우선). 저장된 프리셋은 고른 값 그대로 읽는다.
    var packaging = Packaging.each
    /// 앱에서 바꾼 날짜가 있는 사진에만 쓴다. 바꾸지 않은 사진은 파일의 날짜가 그대로 남는다.
    var writesChangedDates = true
    var removesLocation = false
    var naming = Naming.takenAt
    /// 프리셋에 이 값이 없던 때의 기본값도 편집한 모습이다.
    var editedPhotos = EditedPhotos.edited
}

extension ExportSettings {
    private enum CodingKeys: String, CodingKey {
        case quality, video, packaging, writesChangedDates, removesLocation, naming, editedPhotos
    }

    /// 폰에 둔 프리셋(`ExportPresetStore`)을 읽는다. 영상 화질이 없던 프리셋은 1080p로 읽는다.
    /// 새 칸은 `decodeIfPresent`로만 읽는다. `decode`로 넣으면 그 칸이 없는 프리셋을 모두 읽지 못한다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        quality = try container.decode(Quality.self, forKey: .quality)
        video = try container.decodeIfPresent(Video.self, forKey: .video) ?? .p1080
        packaging = try container.decode(Packaging.self, forKey: .packaging)
        writesChangedDates = try container.decode(Bool.self, forKey: .writesChangedDates)
        removesLocation = try container.decode(Bool.self, forKey: .removesLocation)
        naming = try container.decode(Naming.self, forKey: .naming)
        editedPhotos = try container.decodeIfPresent(EditedPhotos.self, forKey: .editedPhotos) ?? .edited
    }
}

extension ExportSettings {
    /// 사진 한 장의 크기를 어떻게 할지.
    enum Treatment: Hashable, Sendable {
        case keep
        case compress(maxEdge: Int)
        /// 동영상을 H.264로 다시 압축해 이 상자 안에 맞춘다.
        case compressVideo(Video)
    }

    /// 압축을 골랐을 때 동영상을 어떻게 할지는 여기서만 정한다.
    func treatment(of photo: Photo) -> Treatment {
        switch quality {
        case .original: .keep
        case .compressed where photo.isVideoFile: video == .original ? .keep : .compressVideo(video)
        case .compressed(let maxEdge): .compress(maxEdge: maxEdge)
        }
    }

    /// 실제로 넣을 사진. 묶음은 표지 바로 뒤에 RAW를 두고, 압축이면 표지와 함께 고른 RAW는 뺀다.
    func exported(_ photos: [Photo]) -> [Photo] {
        quality == .original ? photos.bundleGroups.flatMap(\.self) : photos.withoutBundledRaws
    }

    /// 이 사진에 입혀 넣을 편집. 편집이 없거나 원본 파일 그대로 넣으면 nil이다.
    func editToApply(to photo: Photo) -> PhotoEdit? {
        guard let edit = photo.exportedEdit else { return nil }
        return quality == .original && editedPhotos == .originalFile ? nil : edit
    }

    /// 사본에 쓸 찍은 시각. 쓰지 않을 사진이면 nil이다.
    func dateToWrite(to photo: Photo) -> ShotTime? {
        writesChangedDates && photo.takenAtOverride != nil ? ShotTime(of: photo) : nil
    }

    func estimatedSize(of photos: [Photo]) -> ExportSize {
        exported(photos).reduce(into: ExportSize(bytes: 0, isEstimate: packaging != .each)) { size, photo in
            switch treatment(of: photo) {
            case .keep:
                size.bytes += photo.bytes
                // 정보만 바꿔도 파일 크기가 조금 달라진다. 편집을 입히면 다시 그린 새 파일이다.
                let isEdited = editToApply(to: photo) != nil
                size.isEstimate = size.isEstimate || removesLocation || dateToWrite(to: photo) != nil || isEdited
                // 라이브 포토의 짧은 영상도 함께 넣는다. 편집한 모습이면 사진만 넣는다. 목록에는 영상의 크기가 없어서 어림한다.
                if photo.hasLiveVideo, !isEdited {
                    size.bytes += Self.liveVideoBytes
                    size.isEstimate = true
                }
            case .compress(let maxEdge):
                // 자른 사진은 자른 크기에서 줄인다.
                let full = CGSize(width: photo.width, height: photo.height)
                let pixels = editToApply(to: photo)?.croppedSize(of: full) ?? full
                let scale = min(1, Double(maxEdge) / Double(max(pixels.width, pixels.height, 1)))
                size.bytes += Int(Double(pixels.width * pixels.height) * scale * scale * Self.compressedBytesPerPixel)
                size.isEstimate = true
            case .compressVideo(let video):
                // 줄인 결과가 원본보다 크면 원본을 넣는다.
                let seconds = Double(photo.durationMs ?? 0) / 1000
                let bytes = Int(Double(video.bitRate(width: photo.width, height: photo.height)) * seconds / 8)
                size.bytes += photo.durationMs == nil ? photo.bytes : min(photo.bytes, bytes)
                size.isEstimate = true
            }
        }
    }

    /// 시안의 예상 용량(14장에 14.6MB, 9.8MB, 4.9MB)을 픽셀 수로 나눈 값이 0.33에서 0.40이다.
    private static let compressedBytesPerPixel = 0.35
    /// 사진 앱의 라이브 포토 영상은 3초 안팎이고 1.5MB에서 4MB쯤이다(어림).
    static let liveVideoBytes = 3_000_000
}

extension ExportSettings.Video {
    /// 화면을 맞출 크기. 원본보다 키우지 않고, 인코더가 받도록 짝수로 맞춘다.
    func size(fitting width: Int, _ height: Int) -> (width: Int, height: Int) {
        guard let box, width > 0, height > 0 else { return (width, height) }
        let (long, short) = (max(width, height), min(width, height))
        let scale = min(1, Double(box.long) / Double(long), Double(box.short) / Double(short))
        func even(_ value: Int) -> Int { max(2, Int((Double(value) * scale).rounded()) / 2 * 2) }
        return (even(width), even(height))
    }

    /// 화면과 소리를 합한 초당 비트 수. 1080p에서 화면 6Mbps, 720p는 픽셀 수에 비례해 약 2.7Mbps다.
    func bitRate(width: Int, height: Int) -> Int {
        videoBitRate(width: width, height: height) + Self.audioBitRate
    }

    func videoBitRate(width: Int, height: Int) -> Int {
        let fitted = size(fitting: width, height)
        return Int(6_000_000 * Double(fitted.width * fitted.height) / Double(1920 * 1080))
    }

    static let audioBitRate = 128_000
}

struct ExportSize: Hashable, Sendable {
    var bytes: Int
    /// 만들어 봐야 아는 크기. 거짓이면 저장된 파일 크기의 합이라 정확하다.
    var isEstimate: Bool
}

/// 파일에 쓰는 찍은 시각. 기기 시간대와 상관없이 찍은 곳의 시계로 적는다.
struct ShotTime: Hashable, Sendable {
    let date: Date
    /// "2026-10-02T14:37:00"
    let localText: String
    /// "+09:00"
    let offsetText: String

    init(of photo: Photo) {
        date = photo.takenAt
        localText = String(photo.localClock.formatted(Date.ISO8601FormatStyle(timeZone: .gmt)).prefix(19))
        let (hours, minutes) = abs(photo.tzOffset).quotientAndRemainder(dividingBy: 60)
        offsetText = (photo.tzOffset < 0 ? "-" : "+") + String(format: "%02d:%02d", hours, minutes)
    }

    /// EXIF의 "2026:10:02 14:37:00"
    var exifText: String { localText.replacing("-", with: ":").replacing("T", with: " ") }

    /// QuickTime의 "2026-10-02T14:37:00+0900"
    var quickTimeText: String { localText + offsetText.replacing(":", with: "") }

    /// 파일 이름의 "20261002_1437"
    var fileNameText: String {
        String(localText.prefix(16)).replacing("-", with: "").replacing(":", with: "").replacing("T", with: "_")
    }
}

extension Photo {
    var isVideoFile: Bool { mime.hasPrefix("video/") }

    /// 내보낼 때 입힐 수 있는 편집. 사진은 그림이 바뀌는 편집, 동영상은 줄인 길이나 돌리기, 반전, 자르기다. RAW(편집은 표지에만)는 없다.
    /// 앱이 모르는 편집은 화면처럼 원본 모습으로 넣는다(docs/PHOTO_EDIT.md 1-6).
    var exportedEdit: PhotoEdit? {
        guard !isRaw, case .edited(let edit) = edit else { return nil }
        if isVideoFile { return edit.trim != nil || VideoEditPlayer.geometry(of: edit).changesGeometry ? edit : nil }
        return edit.changesPicture ? edit : nil
    }
}
