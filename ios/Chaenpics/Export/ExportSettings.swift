import Foundation

/// 내보내기 시트에서 고르는 값. 처음 값은 시안에서 골라져 있는 값이다.
struct ExportSettings: Hashable, Sendable {
    enum Quality: Hashable, Sendable {
        /// 받은 파일 그대로.
        case original
        /// 긴 변을 줄여 JPG로 만든다. 이보다 작은 사진은 키우지 않는다.
        case compressed(maxEdge: Int)
    }

    enum Packaging: Hashable, Sendable {
        case each
        case zip(keepsFolders: Bool)
    }

    enum Naming: Hashable, Sendable {
        /// 찍은 곳의 날짜와 시각. "20261002_1437.jpg"
        case takenAt
        /// 가져올 때의 파일 이름. "IMG_4007.HEIC"
        case original
    }

    static let maxEdges = [2048, 1600, 1080]

    var quality = Quality.compressed(maxEdge: maxEdges[0])
    var packaging = Packaging.zip(keepsFolders: true)
    /// 앱에서 바꾼 날짜가 있는 사진에만 쓴다. 바꾸지 않은 사진은 파일의 날짜가 그대로 남는다.
    var writesChangedDates = true
    var removesLocation = false
    var naming = Naming.takenAt
}

extension ExportSettings {
    /// 사진 한 장의 크기를 어떻게 할지.
    enum Treatment: Hashable, Sendable {
        case keep
        case compress(maxEdge: Int)
        /// 줄이기로 골랐지만 JPG로 만들 수 없는 동영상. 줄이지 않고 넣고 결과에 알린다.
        case keepVideo
    }

    /// 압축을 골랐을 때 동영상을 어떻게 할지는 여기서만 정한다.
    func treatment(of photo: Photo) -> Treatment {
        switch quality {
        case .original: .keep
        case .compressed where photo.isVideoFile: .keepVideo
        case .compressed(let maxEdge): .compress(maxEdge: maxEdge)
        }
    }

    /// 사본에 쓸 찍은 시각. 쓰지 않을 사진이면 nil이다.
    func dateToWrite(to photo: Photo) -> ShotTime? {
        writesChangedDates && photo.takenAtOverride != nil ? ShotTime(of: photo) : nil
    }

    func estimatedSize(of photos: [Photo]) -> ExportSize {
        photos.reduce(into: ExportSize(bytes: 0, isEstimate: packaging != .each)) { size, photo in
            switch treatment(of: photo) {
            case .keep, .keepVideo:
                size.bytes += photo.bytes
                // 정보만 바꿔도 파일 크기가 조금 달라진다.
                size.isEstimate = size.isEstimate || removesLocation || dateToWrite(to: photo) != nil
            case .compress(let maxEdge):
                let scale = min(1, Double(maxEdge) / Double(max(photo.width, photo.height, 1)))
                size.bytes += Int(Double(photo.width * photo.height) * scale * scale * Self.compressedBytesPerPixel)
                size.isEstimate = true
            }
        }
    }

    /// 시안의 예상 용량(14장에 14.6MB, 9.8MB, 4.9MB)을 픽셀 수로 나눈 값이 0.33에서 0.40이다.
    private static let compressedBytesPerPixel = 0.35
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
}
