import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// 크기는 웹 업로드(`web/src/upload/media.ts`의 `THUMB_EDGES`)와 같다. 형식은 JPEG, 화질은 `ImageCopy.jpegQuality`다.
extension ThumbnailSize {
    /// 긴 변을 `maxEdge`에 맞춘 크기. 원래 더 작으면 키우지 않는다. 웹의 `fitInside`와 같게 반올림한다.
    func fitted(width: Int, height: Int) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > maxEdge else { return (width, height) }
        let scale = Double(maxEdge) / Double(longest)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }
}

enum ThumbnailError: Error, Equatable {
    /// 사진이나 동영상의 화면을 열지 못했다. 웹처럼 썸네일 없이 올리지 않는다.
    case undecodable
    /// 썸네일 파일을 쓰지 못했다.
    case notWritten
}

/// 썸네일 두 장을 만든다. 원본 파일은 읽기만 한다.
enum Thumbnails {
    /// 사진 앱에서 꺼낸 사진의 썸네일을 그 사진의 폴더에 쓴다. 파일은 `thumb_sm.jpg`, `thumb_lg.jpg`다(`POST /uploads`의 키 이름).
    static func make(for asset: ReadAsset) async throws -> [ThumbnailSize: URL] {
        let file = picture(in: asset)
        return try await make(from: file.url, isVideo: isVideo(file.uti), in: asset.folder)
    }

    static func make(from url: URL, isVideo: Bool, in directory: URL) async throws -> [ThumbnailSize: URL] {
        // 큰 것을 한 번만 풀고 작은 것은 거기서 줄인다. RAW나 동영상을 두 번 풀지 않는다.
        let frame = try await isVideo ? videoFrame(url) : imageFrame(url)
        var files: [ThumbnailSize: URL] = [:]
        for size in [ThumbnailSize.small, .large] {
            let file = directory.appending(path: "\(size.file.rawValue).jpg")
            // 크기는 푼 그림이 아니라 원본에서 정한다. ImageIO는 4000 × 2999를 1600 × 1199로 줄이는데, 웹은 1600 × 1200이다.
            let fitted = size.fitted(width: frame.width, height: frame.height)
            try writeJPEG(frame.image, width: fitted.width, height: fitted.height, to: file)
            files[size] = file
        }
        return files
    }

    /// 썸네일을 만들 파일. 라이브 포토는 사진 쪽이다.
    /// RAW와 JPEG를 같이 찍었으면 JPEG나 HEIC로 만든다. RAW를 푸는 것보다 가볍고, 사진 앱에 보이는 것도 그쪽이다.
    static func picture(in asset: ReadAsset) -> ReadFile {
        let original = asset.original
        guard isRaw(original.uti),
              let processed = asset.files.first(where: { $0.role == .alternate && isImage($0.uti) && !isRaw($0.uti) })
        else { return original }
        return processed
    }

    /// 큰 썸네일 크기 이하로 푼 그림과, 방향을 적용한 원본의 크기.
    private struct Frame {
        let image: CGImage
        let width: Int
        let height: Int
    }

    private static func imageFrame(_ url: URL) throws -> Frame {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
        else { throw ThumbnailError.undecodable }
        let isRawFile = (CGImageSourceGetType(source) as String?).map(isRaw) ?? false
        guard let image = (isRawFile ? rawFrame(url, longest: max(width, height)) : nil)
            ?? ImageCopy.downscaled(source, maxEdge: ThumbnailSize.large.maxEdge)
        else { throw ThumbnailError.undecodable }
        // 5~8은 90도 돌아간 방향이라 가로세로가 바뀐다.
        let isTurned = (5 ... 8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        return Frame(image: image, width: isTurned ? height : width, height: isTurned ? width : height)
    }

    /// RAW는 ImageIO로 줄여 달라고 해도 원본 크기로 현상한 뒤 줄인다. 4800만 화소 ProRAW면 그것만 수백 MB다.
    /// CIRAWFilter는 줄인 크기로 바로 현상한다(`scaleFactor`, 초안 모드). 방향도 적용한다.
    /// 이 길로 열지 못하는 RAW는 nil을 돌려 ImageIO로 푼다.
    private static func rawFrame(_ url: URL, longest: Int) -> CGImage? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        filter.scaleFactor = Float(min(1, Double(ThumbnailSize.large.maxEdge) / Double(longest)))
        filter.isDraftModeEnabled = true
        guard let output = filter.outputImage, !output.extent.isEmpty else { return nil }
        return CIContext(options: [.cacheIntermediates: false]).createCGImage(
            output, from: output.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)
        )
    }

    /// 웹처럼 첫 화면을 쓴다. 세로로 찍은 영상은 돌려 세운다.
    private static func videoFrame(_ url: URL) async throws -> Frame {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let edge = ThumbnailSize.large.maxEdge
        generator.maximumSize = CGSize(width: edge, height: edge)
        do {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw ThumbnailError.undecodable }
            let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
            let turned = natural.applying(transform)
            // 크기가 0인 화면은 그릴 곳이 없어 JPEG를 쓰다 실패한다. 파일이 못 쓰인 게 아니라 열 수 없는 영상이다.
            guard abs(turned.width) >= 1, abs(turned.height) >= 1 else { throw ThumbnailError.undecodable }
            let image = try await generator.image(at: .zero).image
            return Frame(image: image, width: Int(abs(turned.width).rounded()), height: Int(abs(turned.height).rounded()))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ThumbnailError.undecodable
        }
    }

    /// 흰 바탕에 그려 JPEG로 쓴다. 투명한 곳은 웹처럼 그리드 바탕과 같은 흰색이 된다.
    private static func writeJPEG(_ image: CGImage, width: Int, height: Int, to url: URL) throws {
        guard let context = canvas(width: width, height: height, like: image) else { throw ThumbnailError.notWritten }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw ThumbnailError.notWritten }
        CGImageDestinationAddImage(
            destination, drawn, [kCGImageDestinationLossyCompressionQuality: ImageCopy.jpegQuality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { throw ThumbnailError.notWritten }
    }

    /// 원본의 색 공간(Display P3 등)을 지킨다. 8비트로 그릴 수 없는 공간(HDR, 흑백, CMYK)이면 sRGB로 바꾼다.
    private static func canvas(width: Int, height: Int, like image: CGImage) -> CGContext? {
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            )
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let space = image.colorSpace,
              space.model == .rgb, !CGColorSpaceUsesExtendedRange(space), !CGColorSpaceUsesITUR_2100TF(space)
        else { return context(srgb) }
        return context(space) ?? context(srgb)
    }

    private static func isVideo(_ uti: String) -> Bool { UTType(uti)?.conforms(to: .movie) == true }
    private static func isImage(_ uti: String) -> Bool { UTType(uti)?.conforms(to: .image) == true }
    private static func isRaw(_ uti: String) -> Bool { UTType(uti)?.conforms(to: .rawImage) == true }
}
