import AVFoundation
import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 목데이터의 원본 파일. 실제 사진 대신 썸네일과 같은 색 하나로 그리고, 찍은 때와 위치를 사진처럼 적는다.
/// 인코더는 같은 그림도 다른 바이트로 만들 수 있어서, 한 번 만든 파일을 앱이 켜져 있는 동안 들고 있는다.
actor MockOriginals {
    private var files: [Photo.ID: Data] = [:]
    private var liveVideos: [Photo.ID: Data] = [:]

    func data(of photo: Photo, color: UIColor) async throws -> Data {
        if let data = files[photo.id] { return data }
        let data = photo.isVideoFile
            ? try await Self.video(
                of: photo, colors: Self.shades(of: color, seconds: Self.seconds(of: photo)), size: (photo.width, photo.height),
                type: photo.mime == "video/mp4" ? .mp4 : .mov, marksTime: true
            )
            : try autoreleasepool { try Self.image(of: photo, color: color) }
        // 기다리는 동안 먼저 만든 것이 있으면 그 파일의 해시가 이미 나갔다.
        if let first = files[photo.id] { return first }
        files[photo.id] = data
        return data
    }

    /// 라이브 포토의 짧은 영상. 재생되는 것이 눈에 보이게 사진보다 어두운 색과 밝은 색이 번갈아 나온다.
    /// 영상이 없는 사진이면 nil이다.
    func liveVideo(of photo: Photo, color: UIColor) async throws -> Data? {
        guard photo.kind == .live, photo.liveVideoKey != nil else { return nil }
        if let data = liveVideos[photo.id] { return data }
        // 사진 앱의 라이브 포토 영상처럼 긴 변을 1440으로 줄인다. 사진 크기 그대로면 H.264가 받지 않는 크기다.
        let scale = 1440 / Double(max(photo.width, photo.height, 1))
        let size = (width: Int((Double(photo.width) * scale / 2).rounded()) * 2, height: Int((Double(photo.height) * scale / 2).rounded()) * 2)
        let colors = [0.7, 1.15, 0.7].map { color.scaled(by: $0) }
        let data = try await Self.video(of: photo, colors: colors, size: size, type: .mov)
        if let first = liveVideos[photo.id] { return first }
        liveVideos[photo.id] = data
        return data
    }

    private static func image(of photo: Photo, color: UIColor) throws -> Data {
        guard let type = UTType(mimeType: photo.mime),
              let context = CGContext(
                  data: nil, width: photo.width, height: photo.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { throw CocoaError(.fileWriteUnknown) }
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: photo.width, height: photo.height))
        if photo.editJson != nil { markEdited(context, width: photo.width, height: photo.height) }
        if MockText.lines[photo.id] != nil {
            // UIKit 글자는 위에서 아래로 그려 뒤집어 둔다.
            context.translateBy(x: 0, y: CGFloat(photo.height))
            context.scaleBy(x: 1, y: -1)
            UIGraphicsPushContext(context)
            MockText.draw(on: photo.id, in: CGSize(width: photo.width, height: photo.height))
            UIGraphicsPopContext()
        }

        let time = shotTime(of: photo)
        var properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: time.exifText,
                kCGImagePropertyExifOffsetTimeOriginal: time.offsetText,
            ],
        ]
        if let lat = photo.lat, let lng = photo.lng {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: abs(lat), kCGImagePropertyGPSLatitudeRef: lat < 0 ? "S" : "N",
                kCGImagePropertyGPSLongitude: abs(lng), kCGImagePropertyGPSLongitudeRef: lng < 0 ? "W" : "E",
            ] as [CFString: Any]
        }
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    /// 동영상의 길이(초). 목데이터의 길이를 따르되 30초에서 자른다. 그래서 긴 목 동영상은 서버 길이(`duration_ms`)와 파일 길이가 달라,
    /// 길이 자르기가 둘 중 짧은 쪽을 쓰는지 화면에서도 보인다(`VideoTrim`).
    static func seconds(of photo: Photo) -> Int {
        min(max(1, (photo.durationMs ?? 1_000) / 1_000), 30)
    }

    /// 1초마다 밝기가 바뀌는 색. 길이를 자를 때 끄는 순간의 화면이 달라 보인다.
    private static func shades(of color: UIColor, seconds: Int) -> [UIColor] {
        (0..<seconds).map { color.scaled(by: 0.6 + 0.6 * CGFloat($0 % 6) / 5) }
    }

    /// 1초에 한 장씩 `colors`의 색을 칠한다. `marksTime`이면 흰 막대가 왼쪽에서 오른쪽으로 지나가 몇 초인지 보인다.
    private static func video(
        of photo: Photo, colors: [UIColor], size: (width: Int, height: Int), type: AVFileType, marksTime: Bool = false
    ) async throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "mock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.metadata = [item(.quickTimeMetadataCreationDate, shotTime(of: photo).quickTimeText)]
        if let lat = photo.lat, let lng = photo.lng {
            writer.metadata.append(item(.quickTimeMetadataLocationISO6709, String(format: "%+08.4f%+09.4f/", lat, lng)))
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        for (second, color) in colors.enumerated() {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            let bar = marksTime ? CGFloat(second) / CGFloat(max(1, colors.count - 1)) : nil
            guard let pool = adaptor.pixelBufferPool, let frame = frame(from: pool, color: color, marksEdit: photo.editJson != nil, bar: bar),
                  adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        // 마지막 장도 1초를 채워 길이가 장 수와 같게 한다.
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(colors.count), timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: url)
    }

    private static func frame(from pool: CVPixelBufferPool, color: UIColor, marksEdit: Bool, bar: CGFloat? = nil) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let (width, height) = (CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
        context?.setFillColor(color.cgColor)
        context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if marksEdit, let context { markEdited(context, width: width, height: height) }
        if let bar, let context {
            let barWidth = CGFloat(width) / 12
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: (CGFloat(width) - barWidth) * bar, y: 0, width: barWidth, height: CGFloat(height)))
        }
        return buffer
    }

    /// 썸네일(`MockPhotoRepository`)처럼 편집한 사진은 왼쪽 위 4분의 1을 어둡게 그린다. 한 색이면 확대한 원본과
    /// 라이브 포토 영상에서 돌리고 자른 것이 보이지 않는다. `CGContext`는 y가 위라 위쪽 절반이 `height / 2`부터다.
    private static func markEdited(_ context: CGContext, width: Int, height: Int) {
        context.setFillColor(UIColor(white: 0.1, alpha: 0.35).cgColor)
        context.fill(CGRect(x: 0, y: CGFloat(height) / 2, width: CGFloat(width) / 2, height: CGFloat(height) / 2))
    }

    private static func item(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    /// 앱에서 바꾼 날짜는 파일에 없다.
    private static func shotTime(of photo: Photo) -> ShotTime {
        var original = photo
        original.takenAtOverride = nil
        return ShotTime(of: original)
    }
}

extension Photo {
    /// 목데이터의 해시는 지어낸 값이라, 만든 파일의 해시로 바꾼다. 실제 저장소의 해시는 처음부터 원본의 것이다.
    /// 라이브 포토의 영상 키도 영상의 해시로 정해지니 함께 바꾼다.
    func matching(_ original: Data, liveVideo: Data? = nil) -> Photo {
        let hash = { (data: Data) in SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        return Photo(
            id: id, folderId: folderId,
            sha256: hash(original),
            r2Key: r2Key, thumbSmKey: thumbSmKey, thumbLgKey: thumbLgKey, mime: mime, bytes: bytes, width: width, height: height,
            durationMs: durationMs, kind: kind, liveVideoKey: liveVideo.map { "live/\(hash($0)).mov" } ?? liveVideoKey, favorite: favorite, filmStock: filmStock, rollNo: rollNo,
            takenAtOriginal: takenAtOriginal, takenAtOverride: takenAtOverride, tzOffset: tzOffset, lat: lat, lng: lng,
            locationOverride: locationOverride, placeName: placeName, placeDetail: placeDetail, source: source, sourceAssetId: sourceAssetId,
            fileName: fileName, importedAt: importedAt, exifJson: exifJson, deletedAt: deletedAt
        )
    }
}

private extension UIColor {
    func scaled(by factor: CGFloat) -> UIColor {
        var (red, green, blue, alpha): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return UIColor(red: min(red * factor, 1), green: min(green * factor, 1), blue: min(blue * factor, 1), alpha: alpha)
    }
}

/// 사진 화면에서 글자 고르기를 띄워 볼 목데이터 사진의 글자(한글과 영어, 전화번호, 링크). 실제 사진 대신 단색 위에 그린다.
/// 받은 편지함의 3번은 라이브 포토, 7번은 돌리고 자른 사진, 9번은 편집하지 않은 사진이다.
enum MockText {
    static let lines: [Photo.ID: [String]] = [
        "photo-03": ["제주 애월 해안도로", "Aewol Coastal Road"],
        "photo-07": ["영수증 합계 12,000원", "Thank you"],
        "photo-09": ["카페 영업시간 10:00 - 22:00", "Open daily", "Tel 02-123-4567", "www.example.com"],
    ]

    /// 지금 그리는 곳(UIKit)의 가운데 위쪽에 흰 바탕 검은 글자로 그린다. 크기는 그림 폭에 맞춰 키운다.
    static func draw(on photoId: Photo.ID, in size: CGSize) {
        guard let lines = lines[photoId] else { return }
        let font = UIFont.systemFont(ofSize: size.width / 22, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.black]
        let lineHeight = font.lineHeight * 1.3
        let width = lines.map { ($0 as NSString).size(withAttributes: attributes).width }.max() ?? 0
        let box = CGRect(
            x: (size.width - width) / 2 - font.pointSize, y: size.height * 0.1,
            width: width + font.pointSize * 2, height: lineHeight * CGFloat(lines.count) + font.pointSize
        )
        UIColor.white.setFill()
        UIRectFill(box)
        for (index, line) in lines.enumerated() {
            (line as NSString).draw(
                at: CGPoint(x: box.minX + font.pointSize, y: box.minY + font.pointSize / 2 + lineHeight * CGFloat(index)),
                withAttributes: attributes
            )
        }
    }
}
