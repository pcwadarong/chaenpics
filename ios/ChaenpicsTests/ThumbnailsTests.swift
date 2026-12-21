import AVFoundation
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 썸네일 두 장의 크기, 방향, 형식을 본다. 사진과 동영상은 여기서 그려 만들고 실제 사진은 쓰지 않는다.
@Suite(.timeLimit(.minutes(1)))
struct ThumbnailsTests {
    private let directory = URL.temporaryDirectory.appending(path: "thumbs-test-\(UUID().uuidString)", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func write(_ data: Data, _ name: String) throws -> URL {
        let url = directory.appending(path: name)
        try data.write(to: url)
        return url
    }

    @Test func sizesFollowTheLongEdgeLikeTheWebUpload() {
        #expect(ThumbnailSize.small.fitted(width: 4000, height: 3000) == (512, 384))
        #expect(ThumbnailSize.large.fitted(width: 4000, height: 3000) == (1600, 1200))
        #expect(ThumbnailSize.large.fitted(width: 3000, height: 4000) == (1200, 1600))
        // 웹의 fitInside처럼 반올림한다. 1000 × 512 / 3000 = 170.67
        #expect(ThumbnailSize.small.fitted(width: 3000, height: 1000) == (512, 171))
        // 아주 긴 파노라마도 짧은 변이 0이 되지 않는다.
        #expect(ThumbnailSize.small.fitted(width: 100_000, height: 10) == (512, 1))
        // 작은 사진은 키우지 않는다.
        #expect(ThumbnailSize.large.fitted(width: 1600, height: 900) == (1600, 900))
        #expect(ThumbnailSize.small.fitted(width: 300, height: 200) == (300, 200))
    }

    @Test func photoGetsTwoJPEGsWithTheLongEdgeAtEachSize() async throws {
        let original = try write(halves(.heic, width: 4000, height: 3000, orientation: 1), "0.heic")
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)

        #expect(try shape(of: files[.small]) == Shape(type: .jpeg, width: 512, height: 384))
        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: 1600, height: 1200))
        #expect(files[.small]?.lastPathComponent == "thumb_sm.jpg")
        #expect(files[.large]?.lastPathComponent == "thumb_lg.jpg")
    }

    /// ImageIO는 짧은 변을 내림하고 웹은 반올림한다. 크기는 원본에서 정해 웹과 같게 한다.
    /// 마지막 두 경우는 픽셀을 눕혀 저장하고 방향(6)으로 세운 사진이다.
    @Test(arguments: [
        (4000, 2999, 1, 1600, 1200, 512, 384),
        (4032, 3023, 1, 1600, 1200, 512, 384),
        (5000, 3333, 1, 1600, 1067, 512, 341),
        (2999, 4000, 6, 1600, 1200, 512, 384),
        (3333, 5000, 6, 1600, 1067, 512, 341),
    ])
    func sizeMatchesTheWebUploadWhenImageIORoundsDown(_ size: (Int, Int, Int, Int, Int, Int, Int)) async throws {
        let (width, height, orientation, largeWidth, largeHeight, smallWidth, smallHeight) = size
        let original = try write(halves(.jpeg, width: width, height: height, orientation: orientation), "0.jpg")
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)

        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: largeWidth, height: largeHeight))
        #expect(try shape(of: files[.small]) == Shape(type: .jpeg, width: smallWidth, height: smallHeight))
    }

    @Test func smallPhotoIsNotEnlarged() async throws {
        let original = try write(halves(.jpeg, width: 320, height: 240, orientation: 1), "0.jpg")
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)

        #expect(try shape(of: files[.small]) == Shape(type: .jpeg, width: 320, height: 240))
        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: 320, height: 240))
    }

    /// 폰을 세워 찍으면 픽셀은 눕혀 두고 EXIF 방향(6, 시계 방향 90도)으로 세운다. 썸네일은 픽셀째 서 있어야 한다.
    @Test(arguments: [UTType.jpeg, .heic])
    func photoTakenUprightStaysUpright(_ type: UTType) async throws {
        let original = try write(halves(type, width: 640, height: 320, orientation: 6), "0.\(type.preferredFilenameExtension!)")
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)

        for (size, url) in files {
            let expected = size == .small ? Shape(type: .jpeg, width: 256, height: 512) : Shape(type: .jpeg, width: 320, height: 640)
            #expect(try shape(of: url) == expected)
            // 저장된 왼쪽(빨강)이 위로, 오른쪽(파랑)이 아래로 온다.
            let (top, bottom) = try (pixel(of: url, x: 0.5, y: 0.1), pixel(of: url, x: 0.5, y: 0.9))
            #expect(top.isRed && bottom.isBlue, "\(size): 위 \(top), 아래 \(bottom)")
        }
    }

    /// 투명한 곳이 검게 나오지 않고 웹처럼 흰색이 된다.
    @Test func transparentAreaBecomesWhite() async throws {
        let original = try write(transparentPNG(), "0.png")
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)

        let url = try #require(files[.small])
        let (corner, center) = try (pixel(of: url, x: 0.05, y: 0.05), pixel(of: url, x: 0.5, y: 0.5))
        #expect(corner.isWhite, "모서리 \(corner)")
        #expect(center.isRed, "가운데 \(center)")
    }

    /// 세로로 찍은 영상(320 × 240을 90도 돌려 둠)의 첫 화면이 서 있다.
    @Test(arguments: [AVFileType.mov, .mp4])
    func videoGetsUprightFirstFrame(_ type: AVFileType) async throws {
        let original = try write(try await videoData(type, hasLocation: false), "0.\(type == .mov ? "mov" : "mp4")")
        let files = try await Thumbnails.make(from: original, isVideo: true, in: directory)

        #expect(try shape(of: files[.small]) == Shape(type: .jpeg, width: 240, height: 320))
        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: 240, height: 320))
    }

    @Test(arguments: [false, true])
    func unreadableFileThrowsInsteadOfWritingThumbnails(_ isVideo: Bool) async throws {
        let original = try write(Data(repeating: 7, count: 2048), isVideo ? "0.mov" : "0.heic")

        await #expect(throws: ThumbnailError.undecodable) {
            try await Thumbnails.make(from: original, isVideo: isVideo, in: directory)
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: "thumb_sm.jpg").path))
    }

    /// 크기가 0인 파일은 iCloud에서 받다 만 것처럼 열 수 없는 파일이다. 저장 공간 문제(`notWritten`)로 읽히면 다시 시도만 되풀이한다.
    @Test(arguments: [false, true])
    func emptyFileIsUndecodable(_ isVideo: Bool) async throws {
        let original = try write(Data(), isVideo ? "0.mov" : "0.heic")

        await #expect(throws: ThumbnailError.undecodable) {
            try await Thumbnails.make(from: original, isVideo: isVideo, in: directory)
        }
    }

    /// 썸네일은 서버의 다른 경로로도 나간다. 원본에 찍힌 곳이 있어도 썸네일에는 남지 않는다.
    @Test(arguments: ["jpeg", "heic", "mov"])
    func thumbnailsCarryNoLocation(_ format: String) async throws {
        let data: Data = switch format {
        case "jpeg": imageData(.jpeg, hasLocation: true)
        case "heic": imageData(.heic, hasLocation: true)
        default: try await videoData(.mov, hasLocation: true)
        }
        if format != "mov" { #expect(try ReadImage(data).hasLocation, "원본에 위치가 있어야 시험이 된다") }
        let original = try write(data, "0.\(format)")

        let files = try await Thumbnails.make(from: original, isVideo: format == "mov", in: directory)

        for size in [ThumbnailSize.small, .large] {
            let thumbnail = try Data(contentsOf: try #require(files[size]))
            #expect(try !ReadImage(thumbnail).hasLocation, "\(size)")
            #expect(thumbnail.range(of: Data("Jeju".utf8)) == nil, "\(size)")
        }
    }

    // MARK: - 어느 파일로 만드나

    @Test func rawWithJPEGUsesTheJPEG() {
        let asset = readAsset(.photo, [(.original, "public.camera-raw-image"), (.alternate, "public.jpeg")])
        #expect(Thumbnails.picture(in: asset).uti == "public.jpeg")

        let dng = readAsset(.photo, [(.original, "com.adobe.raw-image"), (.alternate, "public.heic")])
        #expect(Thumbnails.picture(in: dng).uti == "public.heic")
    }

    @Test func rawAloneUsesTheRaw() {
        let asset = readAsset(.photo, [(.original, "com.adobe.raw-image")])
        #expect(Thumbnails.picture(in: asset).uti == "com.adobe.raw-image")
    }

    /// JPEG가 원본이고 RAW가 짝이면 원본 그대로다.
    @Test func jpegWithRawUsesTheJPEG() {
        let asset = readAsset(.photo, [(.original, "public.jpeg"), (.alternate, "com.adobe.raw-image")])
        #expect(Thumbnails.picture(in: asset).uti == "public.jpeg")
    }

    @Test func livePhotoUsesTheStill() {
        let asset = readAsset(.live, [(.original, "public.heic"), (.pairedVideo, "com.apple.quicktime-movie")])
        #expect(Thumbnails.picture(in: asset).uti == "public.heic")
    }

    /// 사진 앱에서 꺼낸 동영상은 폴더 안에 썸네일을 쓴다. 파일 형식(UTI)으로 동영상인지 안다.
    @Test func readVideoWritesThumbnailsIntoItsFolder() async throws {
        let movie = try write(try await videoData(.mov, hasLocation: false), "0.mov")
        let asset = ReadAsset(
            asset: LibraryAsset(id: "v", kind: .screenRecording, takenAt: nil, width: 240, height: 320, duration: .seconds(1)),
            folder: directory,
            files: [ReadFile(role: .original, url: movie, sha256: "", md5: "", bytes: 0, fileName: "RPReplay.MOV", uti: "com.apple.quicktime-movie")]
        )
        let files = try await Thumbnails.make(for: asset)

        #expect(files[.large] == directory.appending(path: "thumb_lg.jpg"))
        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: 240, height: 320))
    }

    // MARK: - 메모리

    /// 1억 9천만 화소(16000 × 12000) JPEG. 원본 크기의 픽셀만 732MB다. 지금은 22~46MB 늘고, 원본 크기의 비트맵에 그리게 바꿔 보면 1,467MB 늘어 실패한다.
    /// 기준은 원본 크기의 픽셀 수(732MB)다. 내보내기 시험과 같이 돌면 앞 시험이 최고치를 470MB쯤 올려 두어서 절반으로는 잴 수 없었다.
    /// 가장 많이 쓴 값은 프로세스가 켜진 뒤로 줄지 않아서, 앞 시험이 기준보다 높여 두었으면
    /// 이 시험이 쓴 양을 알 수 없다. 그때는 통과도 실패도 아닌 건너뜀으로 남긴다.
    @Test(.timeLimit(.minutes(1)))
    func hugePhotoIsNotDecodedAtFullSize() async throws {
        let (width, height) = (16000, 12000)
        let limit = UInt64(width * height * 4)
        let original = directory.appending(path: "0.jpg")
        try hugeJPEG(width: width, height: height, to: original)

        let before = Footprint.now()
        let files = try await Thumbnails.make(from: original, isVideo: false, in: directory)
        let after = Footprint.now()

        #expect(try shape(of: files[.large]) == Shape(type: .jpeg, width: 1600, height: 1200))
        // 원본 크기로 풀었으면 최고치가 지금 값보다 732MB 넘게 올라간다. 앞 시험의 최고치가 높아도 이 값은 작아지지 않는다.
        let grown = after.peak.subtractingReportingOverflow(before.current).partialValue
        let report = "가장 많이 쓴 때가 \(grown >> 20)MB 늘었다 (전 \(before.current >> 20)MB, 최고 \(before.peak >> 20) → \(after.peak >> 20)MB)"
        if grown >= limit, after.peak == before.peak {
            // 이 시험 중에는 최고치가 오르지 않았다. 앞 시험이 남긴 값이라 이 시험이 쓴 양은 모른다.
            try Test.cancel("앞 시험의 최고치가 기준보다 높아 잴 수 없다. \(report)")
        }
        #expect(grown < limit, "\(report)")
    }

    // MARK: - 만들기와 읽기

    private struct Shape: Equatable {
        let type: UTType?
        let width: Int
        let height: Int
    }

    private struct RGB: CustomStringConvertible {
        let red: Int, green: Int, blue: Int
        var isRed: Bool { red > 200 && green < 60 && blue < 60 }
        var isBlue: Bool { blue > 200 && red < 60 && green < 60 }
        var isWhite: Bool { min(red, green, blue) > 245 }
        var description: String { "(\(red), \(green), \(blue))" }
    }

    /// 썸네일의 형식과 크기. 방향 정보가 있으면 1(그대로)이어야 크기를 그대로 믿는다.
    private func shape(of url: URL?) throws -> Shape {
        let url = try #require(url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect((properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1)
        return Shape(
            type: CGImageSourceGetType(source).flatMap { UTType($0 as String) },
            width: properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
            height: properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        )
    }

    /// `x`, `y`는 왼쪽 위에서 잰 비율.
    private func pixel(of url: URL, x: Double, y: Double) throws -> RGB {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // 비트맵의 첫 줄이 맨 위다.
        let index = (Int(y * Double(image.height - 1)) * image.width + Int(x * Double(image.width - 1))) * 4
        return RGB(red: Int(bytes[index]), green: Int(bytes[index + 1]), blue: Int(bytes[index + 2]))
    }

    /// 왼쪽 반은 빨강, 오른쪽 반은 파랑으로 저장하고 EXIF 방향을 적는다.
    private func halves(_ type: UTType, width: Int, height: Int, orientation: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return try encode(try #require(context.makeImage()), type, [kCGImagePropertyOrientation: orientation])
    }

    /// 가운데만 빨갛고 나머지는 투명하다.
    private func transparentPNG() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: 200, height: 200))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 50, y: 50, width: 100, height: 100))
        return try encode(try #require(context.makeImage()), .png, [:])
    }

    private func encode(_ image: CGImage, _ type: UTType, _ properties: [CFString: Any]) throws -> Data {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// 아주 큰 JPEG를 픽셀을 한꺼번에 메모리에 두지 않고 만든다. 픽셀은 줄 하나를 되풀이해 건네준다.
    private func hugeJPEG(width: Int, height: Int, to url: URL) throws {
        final class Rows {
            let row: [UInt8]
            var position = 0
            init(width: Int) {
                // 세로 줄무늬. 한 색으로 칠한 넓은 띠라 파일은 작다.
                row = (0 ..< width).flatMap { x -> [UInt8] in x / 400 % 2 == 0 ? [200, 120, 40, 255] : [40, 120, 200, 255] }
            }
        }
        let rows = Rows(width: width)
        var callbacks = CGDataProviderSequentialCallbacks(
            version: 0,
            getBytes: { info, buffer, count in
                let rows = Unmanaged<Rows>.fromOpaque(info!).takeUnretainedValue()
                var written = 0
                while written < count {
                    let offset = rows.position % rows.row.count
                    let length = min(count - written, rows.row.count - offset)
                    rows.row.withUnsafeBytes { (buffer + written).copyMemory(from: $0.baseAddress! + offset, byteCount: length) }
                    written += length
                    rows.position += length
                }
                return count
            },
            skipForward: { info, count in
                Unmanaged<Rows>.fromOpaque(info!).takeUnretainedValue().position += Int(count)
                return count
            },
            rewind: { info in Unmanaged<Rows>.fromOpaque(info!).takeUnretainedValue().position = 0 },
            releaseInfo: { info in Unmanaged<Rows>.fromOpaque(info!).release() }
        )
        let provider = try #require(CGDataProvider(sequentialInfo: Unmanaged.passRetained(rows).toOpaque(), callbacks: &callbacks))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }

    private func readAsset(_ kind: Photo.Kind, _ files: [(LibraryResource.Role, String)]) -> ReadAsset {
        ReadAsset(
            asset: LibraryAsset(id: "a", kind: kind, takenAt: nil, width: 4032, height: 3024, duration: nil),
            folder: directory,
            files: files.enumerated().map { index, file in
                ReadFile(role: file.0, url: directory.appending(path: "\(index)"), sha256: "", md5: "", bytes: 0, fileName: "\(index)", uti: file.1)
            }
        )
    }
}

/// 이 프로세스가 쓰는 메모리(Xcode의 메모리 게이지와 같은 값)와 지금까지 가장 많이 쓴 때.
private struct Footprint {
    let current: UInt64
    let peak: UInt64

    static func now() -> Footprint {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        precondition(result == KERN_SUCCESS)
        return Footprint(current: info.phys_footprint, peak: UInt64(info.ledger_phys_footprint_peak))
    }
}
