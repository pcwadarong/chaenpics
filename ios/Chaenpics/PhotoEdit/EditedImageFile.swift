import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 원본 파일에 편집을 입혀 새 그림 파일을 쓰는 하나뿐인 길(docs/PHOTO_EDIT.md 3절, 5절).
/// 새 사진으로 저장, 원본 화질과 압축 내보내기가 같이 쓰고, 사진 복사도 이것을 쓴다.
/// 받은 원본은 읽기만 한다. 받은 원본의 해시 맞춰 보기는 부르는 쪽이 이 함수보다 먼저 한다. 그린 파일은 해시가 달라서다.
enum EditedImageFile {
    /// 원본 화질(새 사진으로 저장, 원본 화질 내보내기)의 품질.
    static let quality = 0.95

    /// 원본의 HDR 게인맵을 어떻게 했는지.
    enum HDR: String, Hashable, Sendable, Codable {
        /// 원본에 게인맵이 없거나, 게인맵을 남기지 않는 쓰기(압축)였다.
        case none
        /// 게인맵에도 같은 기하를 입혀 남겼다.
        case kept
        /// 색 보정이 있어 뺐다. 게인맵은 원본의 색에 맞춘 밝기라 색을 바꾼 그림과 맞지 않는다(4-4).
        case droppedByColor
        /// 게인맵을 쓰지 못해 뺐다. 보통 밝기 그림은 그대로 썼다.
        case notWritten
    }

    struct Written: Sendable {
        /// 쓴 그림의 픽셀 크기.
        let pixels: CGSize
        let hdr: HDR
        /// 원본에 든 그림의 수. 여러 장이어도 첫 장만 그린다.
        let imageCount: Int
    }

    /// 원본이 HEIC면 HEIC, 아니면 JPG다(PNG, TIFF도 JPG).
    static func type(of photo: Photo) -> UTType {
        guard let type = UTType(mimeType: photo.mime), type.conforms(to: .heic) || type.conforms(to: .heif) else { return .jpeg }
        return .heic
    }

    /// 파일 이름에 붙일 확장자. JPEG의 기본 확장자는 "jpeg"라 내보내기의 다른 JPG와 같게 "jpg"로 쓴다.
    static func fileExtension(of type: UTType) -> String { type == .heic ? "heic" : "jpg" }

    /// `source`(방향을 적용하기 전의 원본 파일)에 편집을 입혀 `output`에 쓴다.
    ///
    /// - `maxEdge`: 나올 그림의 긴 변. 주지 않으면 원본 해상도 그대로다. 주면 원본을 그만큼만 줄여 풀어 원본 크기의 픽셀을 들지 않는다.
    /// - `keepsHDR`: 원본에 게인맵이 있고 색 보정이 없으면 게인맵에도 같은 기하를 입혀 남긴다(4-4).
    ///
    /// 정보는 원본의 EXIF, GPS, TIFF, IPTC를 옮기고 방향은 1, EXIF 크기는 그린 크기다. 제조사 칸(HDR 밝기 값 등)과 XMP는
    /// 그린 그림과 맞지 않아 옮기지 않는다. 위치 빼기와 날짜 쓰기는 부르는 쪽이 이 파일에 다시 거친다(`ImageCopy.rewrite`).
    /// 4,800만 화소 원본이면 풀린 원본과 그린 그림이 각각 약 192MB(8비트 RGBA)이고, Core Image의 중간 버퍼와 인코더 몫까지 더해
    /// 최고 0.5~0.9GB로 추정한다(게인맵은 원본보다 작아 거의 더하지 않는다). 실기기에서 재지 않았다.
    /// 한 번에 한 장만 그리고, 돌아올 때 모두 놓는다.
    static func write(
        _ source: URL, edit: PhotoEdit, to output: URL, type: UTType, quality: Double = quality,
        maxEdge: Int? = nil, keepsHDR: Bool = true
    ) throws -> Written {
        guard let imageSource = CGImageSourceCreateWithURL(source as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(imageSource) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
              let oriented = orientedSize(properties)
        else { throw EditCopyError.notRendered }
        let imageCount = CGImageSourceGetCount(imageSource)
        let pixels = edit.outputPixels(of: oriented, maxEdge: maxEdge.map { CGFloat($0) } ?? .greatestFiniteMagnitude)
        let metadata = metadata(properties, pixels: pixels, quality: quality)

        let hasGainMap = keepsHDR && maxEdge == nil && hasGainMap(imageSource)
        if hasGainMap, !edit.changesColor {
            let isKept = try autoreleasepool {
                try writeHDR(source, imageSource, edit: edit, pixels: pixels, metadata: metadata, to: output, type: type, quality: quality)
            }
            if isKept { return Written(pixels: pixels, hdr: .kept, imageCount: imageCount) }
        }
        try autoreleasepool {
            guard let image = decoded(source, imageSource, oriented: oriented, edit: edit, maxEdge: maxEdge) else {
                throw EditCopyError.notRendered
            }
            let drawn = PhotoEdit.render(edit.applied(to: image, pixels: pixels), colorSpace: edit.outputColorSpace(image.colorSpace))
            guard let drawn, let destination = CGImageDestinationCreateWithURL(output as CFURL, type.identifier as CFString, 1, nil)
            else { throw EditCopyError.notRendered }
            CGImageDestinationAddImage(destination, drawn, metadata as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw EditCopyError.notRendered }
        }
        try verify(output, pixels: pixels)
        let hdr: HDR = !hasGainMap ? .none : edit.changesColor ? .droppedByColor : .notWritten
        return Written(pixels: pixels, hdr: hdr, imageCount: imageCount)
    }

    /// 원본의 EXIF, GPS, TIFF, IPTC를 옮긴다. 그림을 이미 돌려 그렸으니 방향은 1(그대로)이고, EXIF의 크기는 그린 크기다.
    static func metadata(_ properties: [CFString: Any], pixels: CGSize, quality: Double) -> [CFString: Any] {
        var metadata: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: 1]
        for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] { metadata[key] = properties[key] }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            metadata[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif[kCGImagePropertyExifPixelXDimension] = Int(pixels.width)
            exif[kCGImagePropertyExifPixelYDimension] = Int(pixels.height)
            metadata[kCGImagePropertyExifDictionary] = exif
        }
        return metadata
    }

    /// 원본의 애플 게인맵에 그림과 같은 편집(돌리기, 반전, 각도, 자르기)을 입혀 붙이고, 얼마나 밝힐지 적은 제조사 칸의
    /// 두 값(33, 48)을 옮긴다(`CIImageRepresentationOption.hdrGainMapImage`). 게인맵은 원본보다 작아 같은 비율로 그린다.
    /// 애플 게인맵과 밝기 값이 없는 사진(ISO 게인맵만 있는 사진 등)이나, 쓴 파일에서 둘을 다시 읽지 못하면 false를 돌려주고
    /// 부르는 쪽이 보통 밝기로 다시 쓴다.
    ///
    /// 문서(4-4)의 처음 안은 HDR로 푼 그림을 주고 Core Image가 게인맵을 새로 만들게 하는 것(`hdrImage`)이었다. 그렇게 쓴 파일은
    /// 게인맵(ISO)이 붙어도 다시 HDR로 읽으면 밝기 여유가 1.0이라(iOS 26.5 시뮬레이터, 편집 없이 써도 같음) 밝게 보이는지
    /// 확인할 수 없어 쓰지 않는다. 원본의 게인맵을 옮기는 쪽은 HDR로 푼 원본 크기 그림(16비트)이 필요 없어 메모리도 덜 든다.
    private static func writeHDR(
        _ source: URL, _ imageSource: CGImageSource, edit: PhotoEdit, pixels: CGSize, metadata: [CFString: Any],
        to output: URL, type: UTType, quality: Double
    ) throws -> Bool {
        guard CGImageSourceCopyAuxiliaryDataInfoAtIndex(imageSource, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil,
              let brightness = AppleHDR(imageSource),
              let sdr = CIImage(contentsOf: source, options: [.applyOrientationProperty: true]),
              let gainMap = CIImage(contentsOf: source, options: [.applyOrientationProperty: true, .auxiliaryHDRGainMap: true]),
              !gainMap.extent.isEmpty
        else { return false }
        var properties = metadata
        properties[kCGImageDestinationLossyCompressionQuality] = nil
        properties[kCGImagePropertyMakerAppleDictionary] = brightness.makerAppleDictionary
        // 원본의 정보(방향 포함)가 따라오지 않게 정보를 바꿔 끼운다. 그대로 두면 이미 돌려 그린 그림이 한 번 더 돈다.
        let image = edit.applied(to: sdr, pixels: pixels).settingProperties(properties as [String: Any])
        let mapped = edit.applied(to: gainMap, pixels: edit.outputPixels(of: gainMap.extent.size)).settingProperties(gainMap.properties)
        let space = sdr.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? PhotoColor.sRGB
        let options: [CIImageRepresentationOption: Any] = [
            .hdrGainMapImage: mapped,
            CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality,
        ]
        try? FileManager.default.removeItem(at: output)
        do {
            if type == .heic {
                try PhotoEdit.context.writeHEIFRepresentation(of: image, to: output, format: .RGBA8, colorSpace: space, options: options)
            } else {
                try PhotoEdit.context.writeJPEGRepresentation(of: image, to: output, colorSpace: space, options: options)
            }
        } catch {
            try? FileManager.default.removeItem(at: output)
            if error.isOutOfSpace { throw error }
            return false
        }
        guard (try? verify(output, pixels: pixels)) != nil,
              let written = CGImageSourceCreateWithURL(output as CFURL, nil),
              CGImageSourceCopyAuxiliaryDataInfoAtIndex(written, 0, kCGImageAuxiliaryDataTypeHDRGainMap) != nil,
              AppleHDR(written) == brightness
        else {
            try? FileManager.default.removeItem(at: output)
            return false
        }
        return true
    }

    /// 그릴 원본. 긴 변을 정했으면 편집한 그림에 필요한 만큼만 줄여 푼다(확대의 `ZoomedOriginal.decodedEdge`와 같은 셈).
    private static func decoded(
        _ url: URL, _ source: CGImageSource, oriented: CGSize, edit: PhotoEdit, maxEdge: Int?
    ) -> CIImage? {
        guard let maxEdge else { return CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) }
        let longest = max(oriented.width, oriented.height)
        let output = edit.croppedSize(of: oriented)
        let shrink = min(1, CGFloat(maxEdge) / max(output.width, output.height))
        // 각도를 주면 그림을 `s`배 키워서, 같은 출력 픽셀을 채우려면 `s`배 더 풀어야 한다.
        let needed = (longest * shrink * edit.angleScale(in: edit.turnedSize(of: oriented))).rounded(.up)
        return ImageCopy.downscaled(source, maxEdge: max(1, Int(min(needed, longest)))).map { CIImage(cgImage: $0) }
    }

    /// 방향을 적용한 원본의 크기.
    private static func orientedSize(_ properties: [CFString: Any]) -> CGSize? {
        guard let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        // 5~8은 90도 돌아간 방향이라 가로세로가 바뀐다.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    static func hasGainMap(_ source: CGImageSource) -> Bool {
        var types = [kCGImageAuxiliaryDataTypeHDRGainMap]
        if #available(iOS 18, *) { types.append(kCGImageAuxiliaryDataTypeISOGainMap) }
        return types.contains { CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, $0) != nil }
    }

    /// ImageIO는 공간이 모자라 빈 파일을 만들고도 성공했다고 한다. 다시 열어 그린 크기인지 본다.
    private static func verify(_ output: URL, pixels: CGSize) throws {
        guard let written = CGImageSourceCreateWithURL(output as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(written) == .statusComplete,
              let properties = CGImageSourceCopyPropertiesAtIndex(written, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == Int(pixels.width),
              properties[kCGImagePropertyPixelHeight] as? Int == Int(pixels.height)
        else { throw EditCopyError.notRendered }
    }
}
