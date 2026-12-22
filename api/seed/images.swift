// 목데이터의 단색 사진과 동영상 파일을 만든다. `images.ts`가 실행한다.
// HEIC와 H.264는 Node에 만드는 기능이 없어서 macOS의 ImageIO와 AVFoundation을 쓴다.
import AVFoundation
import ImageIO

struct Job: Decodable {
    let path: String
    let mime: String
    let width: Int
    let height: Int
    /// 0xRRGGBB
    let color: Int
    let durationMs: Int?
    /// 파일 안에 적어 두는 이름. 사진과 역할마다 달라서 같은 색과 크기여도 파일의 바이트가 겹치지 않는다.
    let tag: String
}

struct Failure: Error, CustomStringConvertible {
    let description: String
}

func fill(_ context: CGContext, _ job: Job) {
    let part = { (shift: Int) in CGFloat(job.color >> shift & 0xFF) / 255 }
    context.setFillColor(red: part(16), green: part(8), blue: part(0), alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: job.width, height: job.height))
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let opaque = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

func writeImage(_ job: Job, type: String) throws {
    // PNG는 TIFF 설명을 적는 자리가 달라서 따로 둔다.
    let properties: [CFString: Any] =
        type == "public.png"
        ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGDescription: job.tag]]
        : [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: job.tag]]
    guard
        let context = CGContext(
            data: nil, width: job.width, height: job.height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: opaque),
        let destination = CGImageDestinationCreateWithURL(URL(filePath: job.path) as CFURL, type as CFString, 1, nil)
    else { throw Failure(description: "\(job.path)를 만들 수 없다") }
    fill(context, job)
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw Failure(description: "\(job.path)를 쓰지 못했다") }
}

/// 처음과 끝에만 프레임을 둔다. 길이는 목데이터와 같고 파일은 작다.
func writeVideo(_ job: Job, type: AVFileType) async throws {
    let writer = try AVAssetWriter(outputURL: URL(filePath: job.path), fileType: type)
    let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: job.width, AVVideoHeightKey: job.height,
        ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    let title = AVMutableMetadataItem()
    title.identifier = .commonIdentifierTitle
    title.value = job.tag as NSString
    writer.metadata = [title]
    guard writer.startWriting() else { throw writer.error! }
    writer.startSession(atSourceTime: .zero)

    var pixels: CVPixelBuffer?
    CVPixelBufferCreate(nil, job.width, job.height, kCVPixelFormatType_32BGRA, nil, &pixels)
    guard let pixels else { throw Failure(description: "\(job.path)의 프레임을 만들 수 없다") }
    CVPixelBufferLockBaseAddress(pixels, [])
    fill(
        CGContext(
            data: CVPixelBufferGetBaseAddress(pixels), width: job.width, height: job.height, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: sRGB, bitmapInfo: opaque)!, job)
    CVPixelBufferUnlockBaseAddress(pixels, [])

    let end = CMTime(value: CMTimeValue(job.durationMs ?? 1000), timescale: 1000)
    for time in [.zero, end - CMTime(value: 33, timescale: 1000)] {
        while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
        guard adaptor.append(pixels, withPresentationTime: time) else { throw writer.error! }
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: end)
    await writer.finishWriting()
    if let error = writer.error { throw error }
}

let decoder = JSONDecoder()
let jobs = try decoder.decode([Job].self, from: FileHandle.standardInput.readDataToEndOfFile())
for job in jobs {
    switch job.mime {
    case "image/jpeg": try writeImage(job, type: "public.jpeg")
    case "image/png": try writeImage(job, type: "public.png")
    case "image/heic": try writeImage(job, type: "public.heic")
    // DNG를 쓰는 기능이 없다. DNG도 TIFF 구조라 목 RAW로는 TIFF를 쓴다.
    case "image/x-adobe-dng": try writeImage(job, type: "public.tiff")
    case "video/quicktime": try await writeVideo(job, type: .mov)
    case "video/mp4": try await writeVideo(job, type: .mp4)
    default: throw Failure(description: "모르는 형식: \(job.mime)")
    }
}
