import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ExportCopyError: Error {
    /// 파일을 열 수 없거나, 이 형식의 정보를 바꿀 수 없다.
    case unsupported
    /// 쓰고 나서 다시 읽어 보니 바꾸려던 대로 되지 않았다.
    case notApplied
    /// 사본에 남기기로 한 것 말고 다른 정보가 있다.
    case otherInfoRemains
}

/// 사진의 사본을 만든다. 받은 파일은 읽기만 한다.
enum ImageCopy {
    /// 웹 업로드와 썸네일도 같은 값을 쓴다.
    static let jpegQuality = 0.85

    /// 픽셀은 다시 압축하지 않고 정보만 바꾼다. 위치를 빼면 `KeptImageInfo`만 남긴다.
    /// HDR을 얼마나 밝게 보일지 적은 값을 사본에 옮기지 못했으면 false를 돌려준다.
    static func rewrite(_ url: URL, to copy: URL, date: ShotTime?, removesLocation: Bool) throws -> Bool {
        let source = try open(url)
        guard let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }),
              [.jpeg, .heic, .heif, .png, .tiff].contains(type) else { throw ExportCopyError.unsupported }
        guard let destination = CGImageDestinationCreateWithURL(copy as CFURL, type.identifier as CFString, 1, nil)
        else { throw ExportCopyError.notApplied }
        let metadata = try metadata(of: source, date: date, removesLocation: removesLocation)

        let isWritten: Bool
        var keepsHDR = true
        switch type {
        case .jpeg, .heic, .heif:
            // ImageIO는 제조사 정보나 사진 뒤에 붙은 영상처럼 모르는 것을 그대로 옮긴다. 그래서 모두 지운 것에 새로 적는다.
            let bytes = removesLocation ? [UInt8](try Data(contentsOf: url)) : []
            let base = removesLocation
                ? try ImageInfoBlocks.erased(bytes, type: type).flatMap { CGImageSourceCreateWithData(Data($0) as CFData, nil) }
                : source
            guard let base, CGImageSourceGetCount(base) > 0 else { throw ExportCopyError.unsupported }
            let options = [kCGImageDestinationMetadata: metadata] as CFDictionary
            isWritten = CGImageDestinationCopyImageSource(destination, base, options, nil)
            if isWritten, removesLocation, gainMaps(of: source).contains(1), let hdr = AppleHDR(source) {
                keepsHDR = try addHDR(hdr, to: copy, original: bytes, type: type)
            }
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
        guard try shape(of: reopen(copy)) == shape(of: source) else { throw ExportCopyError.notApplied }
        // 원본부터 구조를 따라갈 수 없는 파일이면 사본이 잘렸는지도 이 방법으로는 알 수 없다.
        let isReadable = !removesLocation && (try? ImageInfoBlocks([UInt8](Data(contentsOf: url)), type: type)) != nil
        try verify(copy, type: type, date: date, removesLocation: removesLocation, isReadable: isReadable)
        return keepsHDR
    }

    /// ImageIO가 쓴 EXIF에 밝기 값을 더해, 정보를 지운 원본의 EXIF 자리에 적는다. EXIF가 길어지면 사진의 위치가 밀려서 원래 자리에만 적는다.
    private static func addHDR(_ hdr: AppleHDR, to copy: URL, original: [UInt8], type: UTType) throws -> Bool {
        guard let exif = try readingCopy({ try ImageInfoBlocks.firstEXIF([UInt8](Data(contentsOf: copy)), type: type) }).flatMap(hdr.added),
              let bytes = try ImageInfoBlocks.erased(original, type: type, writing: exif) else { return false }
        try Data(bytes).write(to: copy)
        guard try AppleHDR(reopen(copy)) == hdr else { throw ExportCopyError.notApplied }
        return true
    }

    /// 파일에 든 사진의 수를 돌려준다. 여러 장이어도 JPG에는 첫 장만 들어간다.
    static func compress(_ url: URL, to copy: URL, maxEdge: Int, date: ShotTime?, removesLocation: Bool) throws -> Int {
        guard maxEdge > 0 else { throw ExportCopyError.unsupported }
        let source = try open(url)
        // 아래에서 방향 정보도 똑바로 고친다.
        guard let image = downscaled(source, maxEdge: maxEdge) else { throw ExportCopyError.unsupported }
        guard let destination = CGImageDestinationCreateWithURL(copy as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ExportCopyError.notApplied }
        let metadata = try metadata(of: source, date: date, removesLocation: removesLocation)
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 1 as CFNumber
        )
        CGImageDestinationAddImageAndMetadata(
            destination, image, metadata, [kCGImageDestinationLossyCompressionQuality: jpegQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw ExportCopyError.notApplied }
        try verify(copy, type: .jpeg, date: date, removesLocation: removesLocation)
        return CGImageSourceGetCount(source)
    }

    /// 첫 장을 긴 변 `maxEdge` 안으로 줄이고 방향을 픽셀에 적용한다. 원래 더 작으면 키우지 않는다.
    /// JPEG와 HEIC는 줄인 크기로 바로 풀어서, 원본이 아주 커도 원본 크기의 픽셀을 메모리에 올리지 않는다.
    static func downscaled(_ source: CGImageSource, maxEdge: Int) -> CGImage? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let longest = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { properties?[$0] as? Int }.max()
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            // 원본보다 크게 주면 ImageIO가 오류를 남긴다. 키우지는 않는다.
            kCGImageSourceThumbnailMaxPixelSize: min(maxEdge, longest ?? maxEdge),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func open(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete, CGImageSourceGetCount(source) > 0
        else { throw ExportCopyError.unsupported }
        return source
    }

    /// 방금 쓴 사본이 열리지 않으면 형식이 아니라 쓰기의 문제다.
    private static func reopen(_ copy: URL) throws -> CGImageSource {
        do { return try open(copy) } catch { throw ExportCopyError.notApplied }
    }

    /// 사본의 구조를 읽지 못하는 것도 쓰기의 문제다. `unsupported`로 두면 빈 공간을 보지 않고 그 사진만 뺀다.
    private static func readingCopy<Value>(_ read: () throws -> Value) throws -> Value {
        do { return try read() } catch ExportCopyError.unsupported { throw ExportCopyError.notApplied }
    }

    /// ImageIO는 공간이 모자라 빈 파일을 만들고도 성공했다고 한다. 그래서 바꾼 것이 없어도 사본을 다시 읽는다.
    /// 잘린 JPG와 HEIC도 ImageIO로는 열려서, `isReadable`이면 구조가 끝까지 있는지도 본다.
    static func verify(_ copy: URL, type: UTType, date: ShotTime?, removesLocation: Bool, isReadable: Bool = true) throws {
        let source = try reopen(copy)
        try readingCopy {
            let data = try Data(contentsOf: copy, options: .mappedIfSafe)
            if removesLocation {
                guard try ImageInfoBlocks.hasOnlyKept(data, type: type) else { throw ExportCopyError.otherInfoRemains }
            } else if isReadable {
                _ = try ImageInfoBlocks([UInt8](data), type: type)
            }
        }
        guard let date else { return }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let exif = properties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        guard exif?[kCGImagePropertyExifDateTimeOriginal] as? String == date.exifText else { throw ExportCopyError.notApplied }
    }

    /// 사본이 원본과 같은 사진인지 보는 값. 장 수, 크기, 방향, HDR 게인맵이 있는지다.
    private static func shape(of source: CGImageSource) -> [Int] {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return [CGImageSourceGetCount(source)]
            + [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].map { properties?[$0] as? Int ?? 0 }
            + [orientation(of: source)]
            + gainMaps(of: source)
    }

    private static func gainMaps(of source: CGImageSource) -> [Int] {
        var types = [kCGImageAuxiliaryDataTypeHDRGainMap]
        if #available(iOS 18, *) { types.append(kCGImageAuxiliaryDataTypeISOGainMap) }
        return types.map { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) == nil ? 0 : 1 }
    }

    private static func orientation(of source: CGImageSource) -> Int {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyOrientation] as? Int ?? 1
    }

    private static func metadata(of source: CGImageSource, date: ShotTime?, removesLocation: Bool) throws -> CGMutableImageMetadata {
        let original = CGImageSourceCopyMetadataAtIndex(source, 0, nil)
        let metadata = removesLocation
            ? try KeptImageInfo.filtered(original)
            : original.flatMap(CGImageMetadataCreateMutableCopy) ?? CGImageMetadataCreateMutable()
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
}
