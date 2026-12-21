import AVFoundation
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
@testable import Chaenpics

/// 시험용 원본의 사본을 만들어 준다. 실제 사진은 쓰지 않는다.
struct TestOriginals: OriginalFiles {
    var data: [Photo.ID: Data] = [:]
    /// 기기에 보관한 원본. 앱처럼 파일을 복사해서 준다.
    var files: [Photo.ID: URL] = [:]
    /// 이 사진에서 멈춰 서서 취소를 기다린다.
    var gate: Gate?
    var error: (any Error)?
    /// 라이브 포토의 짧은 영상.
    var liveVideos: [Photo.ID: Data] = [:]

    func copyLiveVideo(of photo: Photo, to url: URL) async throws {
        if let error { throw error }
        guard let data = liveVideos[photo.id] else { throw URLError(.notConnectedToInternet) }
        try data.write(to: url)
    }

    func copyOriginal(of photo: Photo, to url: URL) async throws {
        if let gate { _ = await gate.enter() }
        if let error { throw error }
        if let file = files[photo.id] { return try FileManager.default.copyItem(at: file, to: url) }
        guard let data = data[photo.id] else { throw URLError(.notConnectedToInternet) }
        try data.write(to: url)
    }
}

extension Photo {
    /// 2026-10-02 14:37:20, 한국에서 찍은 사진.
    static func exported(
        _ id: String, data: Data = Data(), fileExtension: String = "jpg", mime: String = "image/jpeg", kind: Kind = .photo,
        folderId: String = "folder", fileName: String? = nil, takenAt: Date = exportedAt, override: Date? = nil,
        tzOffset: Int = 540, width: Int = 4000, height: Int = 3000, durationMs: Int? = nil, liveVideo: Data? = nil
    ) -> Photo {
        let sha256 = data.sha256
        return Photo(
            id: id, folderId: folderId, sha256: sha256, r2Key: "originals/\(sha256).\(fileExtension)", thumbSmKey: "", thumbLgKey: "",
            mime: mime, bytes: data.count, width: width, height: height, durationMs: durationMs,
            kind: liveVideo == nil ? kind : .live, liveVideoKey: liveVideo.map { "live/\($0.sha256).mov" }, favorite: false,
            filmStock: nil, rollNo: nil, takenAtOriginal: takenAt, takenAtOverride: override, tzOffset: tzOffset,
            lat: nil, lng: nil, locationOverride: nil, placeName: nil, source: .photoLibrary, sourceAssetId: nil,
            fileName: fileName ?? "\(id).\(fileExtension)", importedAt: takenAt, exifJson: nil, deletedAt: nil
        )
    }

    static let exportedAt = Date(timeIntervalSince1970: 1_790_919_440)
}

extension Data {
    var sha256: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// 코드로 그린 작은 사진. 위치는 EXIF와 XMP(좌표, 도시, 드론 회사의 이름)에 모두 넣는다.
func imageData(_ type: UTType, width: Int = 320, height: Int = 240, hasLocation: Bool = true, hasGeoTags: Bool = false) -> Data {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    for index in 0..<30 {
        context.setFillColor(red: Double(index % 7) / 7, green: Double(index % 5) / 5, blue: Double(index % 3) / 3, alpha: 1)
        context.fill([CGRect(x: index * width / 30, y: index * 37 % height, width: width / 8, height: height / 3)])
    }
    let metadata = CGImageMetadataCreateMutable()
    func set(_ dictionary: CFString, _ name: CFString, _ value: Any) {
        CGImageMetadataSetValueMatchingImageProperty(metadata, dictionary, name, value as CFTypeRef)
    }
    set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, "2026:10:01 10:00:00")
    set(kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeDigitized, "2026:10:01 10:00:00")
    set(kCGImagePropertyExifDictionary, kCGImagePropertyExifLensModel, "Test Lens")
    set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFMake, "Test")
    set(kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFOrientation, 6)
    if hasLocation {
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitude, 33.46)
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLatitudeRef, "N")
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitude, 126.31)
        set(kCGImagePropertyGPSDictionary, kCGImagePropertyGPSLongitudeRef, "E")
        set(kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCity, "Jeju")
        CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://example.com/drone/" as CFString, "drone" as CFString, nil)
        CGImageMetadataSetValueWithPath(metadata, nil, "drone:GpsLatitude" as CFString, "33.46" as CFString)
    }
    if hasGeoTags {
        CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://www.w3.org/2003/01/geo/wgs84_pos#" as CFString, "geo" as CFString, nil)
        CGImageMetadataSetValueWithPath(metadata, nil, "geo:lat" as CFString, SecretPlace.latitude as CFString)
        CGImageMetadataSetValueWithPath(metadata, nil, "geo:long" as CFString, SecretPlace.longitude as CFString)
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImageAndMetadata(destination, context.makeImage()!, metadata, [kCGImagePropertyOrientation: 6] as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

/// 파일을 다시 읽어 본 값. 내보내는 코드의 판정을 쓰지 않고 따로 확인한다.
struct ReadImage {
    let properties: [CFString: Any]
    let pixels: Data
    let tagNames: [String]

    init(_ data: Data) throws {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        pixels = CGImageSourceCreateImageAtIndex(source, 0, nil)!.dataProvider!.data! as Data
        let tags = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap { CGImageMetadataCopyTags($0) as? [CGImageMetadataTag] }
        tagNames = (tags ?? []).compactMap { CGImageMetadataTagCopyName($0) as String? }
    }

    var exif: [CFString: Any] { properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:] }
    var shotAt: String? { exif[kCGImagePropertyExifDateTimeOriginal] as? String }
    var offset: String? { exif[kCGImagePropertyExifOffsetTimeOriginal] as? String }
    var size: [Int] { [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { properties[$0] as? Int } }
    var orientation: Int { properties[kCGImagePropertyOrientation] as? Int ?? 1 }
    var hasLocation: Bool {
        properties[kCGImagePropertyGPSDictionary] != nil
            || tagNames.contains { $0.lowercased().contains("gps") || $0 == "City" }
    }
}

/// 줄일 영상을 시험하는 원본. 잡음을 높은 비트레이트로 담아, 줄이면 원본보다 작아진다.
struct BigVideo {
    var width = 1920
    var height = 1080
    var frames = 30
    /// HLG로 찍은 HDR 영상처럼 색 정보를 적는다.
    var isHDR = false
}

/// 위치를 두 곳에 넣은 아주 짧은 동영상. 만든 시각은 2014년으로 적는다.
func videoData(
    _ type: AVFileType, hasLocation: Bool = true, onlyLocation: Bool = false, extra: ExtraTrack? = nil, frames: Int = 5,
    big: BigVideo? = nil
) async throws -> Data {
    let (width, height, frames) = big.map { ($0.width, $0.height, $0.frames) } ?? (320, 240, frames)
    let hasLocation = hasLocation && extra == nil
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(type == .mov ? "mov" : "mp4")")
    defer { try? FileManager.default.removeItem(at: url) }
    let writer = try AVAssetWriter(outputURL: url, fileType: type)
    func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }
    writer.metadata = hasLocation ? [item(.quickTimeUserDataLocationISO6709, "+33.4600+126.3100/")] : []
    if !onlyLocation {
        if hasLocation { writer.metadata.append(item(.quickTimeMetadataLocationISO6709, "+33.4600+126.3100/")) }
        writer.metadata += [item(.quickTimeMetadataCreationDate, "2026-10-01T10:00:00+0900"), item(.quickTimeMetadataMake, "Test")]
    }
    if case .placeName(let name) = extra {
        writer.metadata.append(item(AVMetadataIdentifier("mdta/com.apple.quicktime.location.name"), name))
    }
    var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height]
    if big != nil { settings[AVVideoCompressionPropertiesKey] = [AVVideoAverageBitRateKey: 60_000_000] }
    if big?.isHDR == true {
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
        ]
    }
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
    ])
    // 세로로 든 폰으로 찍은 것처럼 돌려 둔다.
    input.transform = CGAffineTransform(rotationAngle: .pi / 2)
    writer.add(input)
    let addExtra = try extra?.add(to: writer)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    try addExtra?()
    for frame in 0..<frames {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        if big != nil { fillWithNoise(buffer!) }
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
        adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
    }
    input.markAsFinished()
    await writer.finishWriting()
    try MovieFile(url).setCreationTime(MovieFile.movieTime(of: oldMovieDate))
    return try Data(contentsOf: url)
}

/// 잡음은 압축이 잘 안 돼서, 원본은 크고 줄이면 작아진다.
private func fillWithNoise(_ buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let count = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer) / 8
    let words = CVPixelBufferGetBaseAddress(buffer)!.bindMemory(to: UInt64.self, capacity: count)
    var generator = SystemRandomNumberGenerator()
    for index in 0..<count { words[index] = generator.next() }
}

let oldMovieDate = Date(timeIntervalSince1970: 1_400_000_000)

/// `mvhd`에 적힌 만든 시각.
func movieCreation(_ data: Data) -> Date {
    let header = data.range(of: Data("mvhd".utf8))!
    let seconds = data[header.upperBound + 4..<header.upperBound + 8].reduce(0) { $0 << 8 | Int($1) }
    return Date(timeIntervalSince1970: TimeInterval(seconds - 2_082_844_800))
}

/// 압축 없는 ZIP을 뒤쪽 목록부터 읽는다.
func readZip(_ url: URL) throws -> [String: Data] {
    let data = try Data(contentsOf: url)
    func number(_ start: Int, _ size: Int) -> Int { data[start..<start + size].reversed().reduce(0) { $0 << 8 | Int($1) } }
    let end = data.range(of: Data([0x50, 0x4B, 5, 6]), options: .backwards)!.lowerBound
    var position = number(end + 16, 4)
    var files: [String: Data] = [:]
    for _ in 0..<number(end + 10, 2) {
        precondition(number(position, 4) == 0x0201_4B50 && number(position + 8, 2) == 1 << 11)
        let (size, nameSize, extraSize, local) = (
            number(position + 24, 4), number(position + 28, 2), number(position + 30, 2), number(position + 42, 4)
        )
        let name = String(decoding: data[position + 46..<position + 46 + nameSize], as: UTF8.self)
        precondition(number(local, 4) == 0x0403_4B50 && number(local + 14, 4) == number(position + 16, 4))
        let content = local + 30 + number(local + 26, 2) + number(local + 28, 2)
        precondition(files.updateValue(data.subdata(in: content..<content + size), forKey: name) == nil)
        position += 46 + nameSize + extraSize
    }
    return files
}
