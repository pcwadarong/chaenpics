import CoreGraphics
import ImageIO
import UIKit

/// 계산에 넘길 사진. 모든 계산이 같은 조건에서 돌도록 긴 변 512px(작은 썸네일)로 정한다.
protocol AnalysisImageSource: Sendable {
    /// 지금 읽을 수 없으면 nil이다. 그 사진은 장부에 적지 않고 다음에 다시 해 본다.
    func image(for photoId: Photo.ID) async throws -> CGImage?
    /// 지금 읽을 파일이 있는지. 풀지 않고 파일만 본다. 1만 6천 장을 자주 훑어서 가벼워야 한다.
    func isSaved(_ photoId: Photo.ID) async -> Bool
}

extension AnalysisImageSource {
    func isSaved(_ photoId: Photo.ID) async -> Bool { true }
}

/// 서버 저장소가 폰에 받아 둔 작은 썸네일 파일(`PhotoFileCache.kept`)만 읽는다. 서버에는 묻지 않는다.
/// 그래서 네트워크가 없어도 계산이 끝난다. 아직 받지 않은 사진은 Wi-Fi일 때 `AnalysisRunner`가 뒤에서 받아 두거나(`AnalysisThumbnailFetcher`),
/// 그리드가 보여 받아 둔 뒤에 계산한다.
struct SavedThumbnailSource: AnalysisImageSource {
    let files: PhotoFileCache
    /// 사진의 원본 해시. 파일 이름에 들어 있다(`PhotoFileCache`). 모르는 사진이면 nil이고 읽지 않는다.
    let contentHash: @Sendable (Photo.ID) async -> String?

    func image(for photoId: Photo.ID) async throws -> CGImage? {
        guard let hash = await contentHash(photoId), let url = files.existing(photoId, sha256: hash, .thumbSm) else { return nil }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // 512px보다 크면 줄여서, 아니면 그대로 푼다. 방향 정보가 있으면 똑바로 세운다.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: ThumbnailSize.small.maxEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    func isSaved(_ photoId: Photo.ID) async -> Bool {
        guard let hash = await contentHash(photoId) else { return false }
        return files.existing(photoId, sha256: hash, .thumbSm) != nil
    }
}

/// 목데이터 저장소가 그려 주는 단색 썸네일. 목데이터 빌드는 서버가 없어 받아 둔 파일도 없다.
struct RepositoryThumbnailSource: AnalysisImageSource {
    let repository: any PhotoRepository

    func image(for photoId: Photo.ID) async throws -> CGImage? {
        let image: UIImage
        do {
            image = try await repository.thumbnail(for: photoId, size: .small)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
        return image.cgImage.flatMap { Self.fitting($0, maxEdge: ThumbnailSize.small.maxEdge) }
    }

    /// 긴 변이 `maxEdge`보다 크면 줄인다. 작으면 그대로 돌려준다.
    static func fitting(_ image: CGImage, maxEdge: Int) -> CGImage? {
        let longest = max(image.width, image.height)
        guard longest > maxEdge else { return image }
        let scale = Double(maxEdge) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
