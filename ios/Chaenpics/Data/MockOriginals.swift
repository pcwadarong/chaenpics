import AVFoundation
import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 목데이터의 원본 파일. 실제 사진 대신 썸네일과 같은 색 하나로 그리고, 찍은 때와 위치를 사진처럼 적는다.
/// 인코더는 같은 그림도 다른 바이트로 만들 수 있어서, 한 번 만든 파일을 앱이 켜져 있는 동안 들고 있는다.
actor MockOriginals {
    private var files: [Photo.ID: Data] = [:]

    func data(of photo: Photo, color: UIColor) async throws -> Data {
        if let data = files[photo.id] { return data }
        let data = photo.isVideoFile
            ? try await Self.video(of: photo, color: color)
            : try autoreleasepool { try Self.image(of: photo, color: color) }
        // 기다리는 동안 먼저 만든 것이 있으면 그 파일의 해시가 이미 나갔다.
        if let first = files[photo.id] { return first }
        files[photo.id] = data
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

    private static func video(of photo: Photo, color: UIColor) async throws -> Data {
        let type = photo.mime == "video/mp4" ? AVFileType.mp4 : .mov
        let url = URL.temporaryDirectory.appending(path: "mock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.metadata = [item(.quickTimeMetadataCreationDate, shotTime(of: photo).quickTimeText)]
        if let lat = photo.lat, let lng = photo.lng {
            writer.metadata.append(item(.quickTimeMetadataLocationISO6709, String(format: "%+08.4f%+09.4f/", lat, lng)))
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: photo.width, AVVideoHeightKey: photo.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: photo.width, kCVPixelBufferHeightKey as String: photo.height,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        // 길이까지 맞추지는 않는다. 1초짜리 한 색 화면이다.
        for second in 0...1 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            guard let pool = adaptor.pixelBufferPool, let frame = frame(from: pool, color: color),
                  adaptor.append(frame, withPresentationTime: CMTime(value: CMTimeValue(second), timescale: 1))
            else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        return try Data(contentsOf: url)
    }

    private static func frame(from pool: CVPixelBufferPool, color: UIColor) -> CVPixelBuffer? {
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
        return buffer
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
    func matching(_ original: Data) -> Photo {
        Photo(
            id: id, folderId: folderId,
            sha256: SHA256.hash(data: original).map { String(format: "%02x", $0) }.joined(),
            r2Key: r2Key, thumbSmKey: thumbSmKey, thumbLgKey: thumbLgKey, mime: mime, bytes: bytes, width: width, height: height,
            durationMs: durationMs, kind: kind, favorite: favorite, filmStock: filmStock, rollNo: rollNo,
            takenAtOriginal: takenAtOriginal, takenAtOverride: takenAtOverride, tzOffset: tzOffset, lat: lat, lng: lng,
            locationOverride: locationOverride, placeName: placeName, placeDetail: placeDetail, source: source, sourceAssetId: sourceAssetId,
            fileName: fileName, importedAt: importedAt, exifJson: exifJson, deletedAt: deletedAt
        )
    }
}
