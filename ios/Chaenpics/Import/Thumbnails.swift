import AVFoundation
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
            try writeJPEG(frame, fittingIn: size, to: file)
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

    private static func imageFrame(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let image = ImageCopy.downscaled(source, maxEdge: ThumbnailSize.large.maxEdge)
        else { throw ThumbnailError.undecodable }
        return image
    }

    /// 웹처럼 첫 화면을 쓴다. 세로로 찍은 영상은 돌려 세운다.
    private static func videoFrame(_ url: URL) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let edge = ThumbnailSize.large.maxEdge
        generator.maximumSize = CGSize(width: edge, height: edge)
        do {
            return try await generator.image(at: .zero).image
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ThumbnailError.undecodable
        }
    }

    /// 흰 바탕에 그려 JPEG로 쓴다. 투명한 곳은 웹처럼 그리드 바탕과 같은 흰색이 된다.
    private static func writeJPEG(_ image: CGImage, fittingIn size: ThumbnailSize, to url: URL) throws {
        let (width, height) = size.fitted(width: image.width, height: image.height)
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
