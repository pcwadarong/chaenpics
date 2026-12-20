import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ExportCopyError: Error {
    /// 파일을 열 수 없거나, 이 형식의 정보를 바꿀 수 없다.
    case unsupported
    /// 쓰고 나서 다시 읽어 보니 바꾸려던 대로 되지 않았다.
    case notApplied
}

/// 사진의 사본을 만든다. 받은 파일은 읽기만 한다.
enum ImageCopy {
    private static let jpegQuality = 0.85

    static func hasLocation(_ url: URL) throws -> Bool {
        let source = try open(url)
        let isInMetadata = (0..<CGImageSourceGetCount(source)).contains { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return properties?[kCGImagePropertyGPSDictionary] != nil
                || CGImageSourceCopyMetadataAtIndex(source, index, nil).map { tags(of: $0).contains(where: isLocation) } == true
        }
        return try isInMetadata || LocationMarkers.isFound(in: Data(contentsOf: url, options: .alwaysMapped))
    }

    /// 픽셀은 다시 압축하지 않고 정보만 바꾼다.
    static func rewrite(_ url: URL, to copy: URL, date: ShotTime?, removesLocation: Bool) throws {
        let source = try open(url)
        guard let type = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithURL(copy as CFURL, type, 1, nil)
        else { throw ExportCopyError.unsupported }
        let metadata = try metadata(of: source, date: date, removesLocation: removesLocation)

        let isWritten: Bool
        switch UTType(type as String) {
        case .jpeg, .heic, .heif:
            let options = [kCGImageDestinationMetadata: metadata] as CFDictionary
            isWritten = CGImageDestinationCopyImageSource(destination, source, options, nil)
        case .png, .tiff:
            // 위의 방법은 성공했다고 하면서 PNG의 EXIF를 그대로 두고, TIFF 안에는 예전 위치가 든 바이트를 남긴다.
            // 둘 다 무손실이라 다시 써도 픽셀이 같다. 여러 장이 든 파일은 첫 장만 남게 되므로 바꾸지 않는다.
            guard CGImageSourceGetCount(source) == 1, let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { throw ExportCopyError.unsupported }
            // TIFF는 방향을 따로 주지 않으면 사진이 눕는다.
            let options = [kCGImagePropertyOrientation: orientation(of: source)] as CFDictionary
            CGImageDestinationAddImageAndMetadata(destination, image, metadata, options)
            isWritten = CGImageDestinationFinalize(destination)
        default:
            throw ExportCopyError.unsupported
        }
        guard isWritten else { throw ExportCopyError.notApplied }
        guard try shape(of: open(copy)) == shape(of: source) else { throw ExportCopyError.notApplied }
        try verify(copy, date: date, removesLocation: removesLocation)
    }

    static func compress(_ url: URL, to copy: URL, maxEdge: Int, date: ShotTime?, removesLocation: Bool) throws {
        guard maxEdge > 0 else { throw ExportCopyError.unsupported }
        let source = try open(url)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            // 방향을 픽셀에 적용한다. 아래에서 방향 정보도 똑바로 고친다.
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let destination = CGImageDestinationCreateWithURL(copy as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ExportCopyError.unsupported }
        let metadata = try metadata(of: source, date: date, removesLocation: removesLocation)
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber
        )
        CGImageDestinationAddImageAndMetadata(
            destination, image, metadata, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw ExportCopyError.notApplied }
        try verify(copy, date: date, removesLocation: removesLocation)
    }

    private static func open(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0
        else { throw ExportCopyError.unsupported }
        return source
    }

    private static func verify(_ copy: URL, date: ShotTime?, removesLocation: Bool) throws {
        if removesLocation, try hasLocation(copy) { throw ExportCopyError.notApplied }
        guard let date else { return }
        let properties = try CGImageSourceCopyPropertiesAtIndex(open(copy), 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        guard exif?[kCGImagePropertyExifDateTimeOriginal] as? String == date.exifText else { throw ExportCopyError.notApplied }
    }

    /// 사본이 원본과 같은 사진인지 보는 값. 장 수, 크기, 방향이다.
    private static func shape(of source: CGImageSource) -> [Int] {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return [CGImageSourceGetCount(source)]
            + [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].map { properties?[$0] as? Int ?? 0 }
            + [orientation(of: source)]
    }

    private static func orientation(of source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyOrientation] as? Int ?? 1
    }

    private static func metadata(of source: CGImageSource, date: ShotTime?, removesLocation: Bool) throws -> CGMutableImageMetadata {
        let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCreateMutableCopy)
            ?? CGImageMetadataCreateMutable()
        if removesLocation {
            for tag in tags(of: metadata) where isLocation(tag) {
                guard let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag),
                      CGImageMetadataRemoveTagWithPath(metadata, nil, "\(prefix):\(name)" as CFString)
                else { throw ExportCopyError.notApplied }
            }
        }
        if let date {
            // 디지털로 바꾼 시각(DateTimeDigitized)은 필름을 스캔한 때라서 그대로 둔다.
            let values = [
                kCGImagePropertyExifDateTimeOriginal: date.exifText,
                kCGImagePropertyExifOffsetTimeOriginal: date.offsetText,
            ]
            for (name, value) in values {
                guard CGImageMetadataSetValueMatchingImageProperty(
                    metadata, kCGImagePropertyExifDictionary, name, value as CFString
                ) else { throw ExportCopyError.notApplied }
            }
        }
        return metadata
    }

    private static func tags(of metadata: CGImageMetadata) -> [CGImageMetadataTag] {
        CGImageMetadataCopyTags(metadata) as? [CGImageMetadataTag] ?? []
    }

    /// 좌표와 함께 도시나 나라 이름도 위치로 본다. 드론처럼 회사마다 다른 이름도 있어 이름에 든 말로 찾는다.
    private static func isLocation(_ tag: CGImageMetadataTag) -> Bool {
        let name = (CGImageMetadataTagCopyName(tag) as String? ?? "").lowercased()
        if ["city", "state", "country", "countrycode"].contains(name)
            || ["gps", "latitude", "longitude", "longtitude", "location"].contains(where: name.contains) { return true }
        return switch CGImageMetadataTagCopyValue(tag) {
        case let list as [CGImageMetadataTag]: list.contains(where: isLocation)
        case let fields as [String: CGImageMetadataTag]: fields.values.contains(where: isLocation)
        default: false
        }
    }
}
