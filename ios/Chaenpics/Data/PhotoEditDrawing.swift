import AVFoundation
import CoreImage
import UIKit

// 편집을 입혀 그리는 하나뿐인 길(docs/PHOTO_EDIT.md 2절). 목록과 크게 보기의 썸네일, 확대한 원본, 위젯,
// 라이브 포토 영상이 모두 `applied(to:pixels:)`로 그린다. 색 보정도 이 함수가 기하 뒤에 입힌다(1-4의 ⑤).

extension PhotoEdit {
    /// 나올 그림의 픽셀 크기. `size`(방향을 적용한 그림)를 1-4대로 자른 크기이고, 긴 변이 `maxEdge`를 넘으면 비율을 지켜 줄인다.
    func outputPixels(of size: CGSize, maxEdge: CGFloat = .greatestFiniteMagnitude) -> CGSize {
        let output = croppedSize(of: size)
        let longest = max(output.width, output.height)
        let scale = longest > maxEdge ? maxEdge / longest : 1
        return CGSize(width: max(1, (output.width * scale).rounded()), height: max(1, (output.height * scale).rounded()))
    }

    /// 방향을 적용한 그림에 돌리기, 반전, 각도, 자르기를 입혀 `pixels` 크기로 맞추고, 색 보정이 있으면 표를 입힌다.
    /// 나온 그림의 원점은 (0, 0)이다. 색 값이 모두 0이면 표를 입히지 않는다.
    /// 반올림한 `pixels`에 맞추느라 1픽셀이 안 되게 늘거나 줄 수 있다. 비율은 그대로 보인다.
    ///
    /// Core Image는 y가 위로 간다. 화면 좌표(y가 아래)의 `transform(for:)`를 위아래로 뒤집어 감싸서,
    /// 각도의 부호를 따로 바꾸지 않는다(1-4의 함정을 식 하나로 막는다).
    func applied(to image: CIImage, pixels: CGSize) -> CIImage {
        let origin = image.extent.origin
        let source = image.transformed(by: CGAffineTransform(translationX: -origin.x, y: -origin.y))
        let size = source.extent.size
        let output = croppedSize(of: size)
        let fromCoreImage = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
        let toCoreImage = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: output.height)
        let fit = CGAffineTransform(scaleX: pixels.width / output.width, y: pixels.height / output.height)
        let geometry = fromCoreImage.concatenating(transform(for: size)).concatenating(toCoreImage).concatenating(fit)
        // 가장자리를 바깥으로 늘여 둔다. 그대로 두면 틀 끝의 픽셀이 투명과 섞여 테두리가 생긴다.
        let placed = source.clampedToExtent().transformed(by: geometry).cropped(to: CGRect(origin: .zero, size: pixels))
        return changesColor ? PhotoColor.applied(color, to: placed) : placed
    }

    /// 그린 그림을 쓸 색 공간. 색 보정을 했으면 표의 색 공간(sRGB)이고, 아니면 원본의 색 공간(Display P3 등)을 그대로 둔다(4-4).
    func outputColorSpace(_ source: CGColorSpace?) -> CGColorSpace? {
        changesColor ? PhotoColor.sRGB : source
    }

    /// GPU로 그려 비트맵으로 받는다. 그린 뒤 중간 결과를 들고 있지 않는다.
    static func render(_ image: CIImage, colorSpace: CGColorSpace?) -> CGImage? {
        let space = colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        return context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
    }

    /// 그린 뒤 중간 결과를 들고 있지 않는다. 편집한 그림 파일(`EditedImageFile`)도 이것으로 쓴다.
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// `UIImage`의 방향을 적용한 그림.
    static func upright(_ image: UIImage) -> CIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let orientation: CGImagePropertyOrientation = switch image.imageOrientation {
        case .up: .up
        case .down: .down
        case .left: .left
        case .right: .right
        case .upMirrored: .upMirrored
        case .downMirrored: .downMirrored
        case .leftMirrored: .leftMirrored
        case .rightMirrored: .rightMirrored
        @unknown default: .up
        }
        return CIImage(cgImage: cgImage).oriented(orientation)
    }
}

// MARK: - 라이브 포토 영상

extension PhotoEdit {
    /// 라이브 포토의 짧은 영상에 사진과 같은 편집을 입히는 `videoComposition`. `AVPlayerItem`에 붙여 재생한다.
    /// 영상의 화면 크기는 편집한 사진과 같은 비율이다. 영상 트랙이 없거나 `videoComposition`을 만들지 못하면 던진다.
    /// 쓰는 쪽은 편집 전 영상을 대신 틀지 않는다.
    func videoComposition(for asset: AVAsset) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CocoaError(.fileReadCorruptFile) }
        let (natural, preferred) = try await track.load(.naturalSize, .preferredTransform)
        // 1-4의 좌표는 방향을 적용한 영상이 바탕이다. 사진의 width, height와 같은 공간이다.
        let turned = CGRect(origin: .zero, size: natural).applying(preferred).size
        let oriented = CGSize(width: abs(turned.width).rounded(), height: abs(turned.height).rounded())
        let pixels = outputPixels(of: oriented)
        let edit = self
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
            // 받는 그림은 이미 방향을 적용한 프레임이다(`PhotoEditVideoTests`가 세로로 찍힌 영상으로 본다).
            request.finish(with: edit.applied(to: request.sourceImage, pixels: pixels), context: nil)
        }
        guard let mutable = composition.mutableCopy() as? AVMutableVideoComposition else { throw CocoaError(.fileReadCorruptFile) }
        mutable.renderSize = pixels
        return mutable
    }
}
