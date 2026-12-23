import Accelerate
import CoreGraphics
import Foundation

/// 사진이 얼마나 선명한지 잰다. 흑백으로 바꾼 512px 썸네일에 라플라시안(가로세로 이웃과의 밝기 차)을 걸고 그 분산을 점수로 쓴다.
/// 흔들리거나 초점이 나가면 경계가 퍼져 이웃과의 차가 작아지고 점수가 낮다. 클수록 선명하고 0이 가장 낮다(무늬 없는 한 색).
///
/// - Vision이 아니라 Accelerate(vImage, vDSP)로 CPU에서 계산한다. 시뮬레이터에서도 폰과 같은 값이 나온다.
/// - 썸네일 크기를 늘 같게(긴 변 512px) 넘겨받아, 원본 해상도가 달라도 점수를 견줄 수 있다.
/// - 장부에는 점수를 Float64(리틀 엔디언) 8바이트로 남긴다. 서버에는 `BlurScoreUploader`가 `blur_score`로 올린다.
struct SharpnessAnalyzer: PhotoAnalyzer {
    static let step = "sharpness"
    /// 계산 방법을 바꾸면 올린다. 모든 사진을 다시 재고, 바뀐 점수를 서버에 다시 올린다.
    static let version = "laplacian-variance-gray-1"
    /// 이보다 낮으면 흐린 사진으로 본다. 합성 그림(`SyntheticScene`)으로 크기만 맞춘 임시 값이다. 그 그림은 선명하면 84~183,
    /// 가우시안 σ 1로 흐리면 7~12였다. 실제 사진으로 재는 기준값 실험실(#17 T1)에서 다시 정한다.
    /// 정리 화면의 흐린 사진 목록(#17 B4)이 쓴다. 남길 한 장 추천은 기준값 없이 점수의 크기만 견준다.
    static let blurryBelow = 50.0

    var step: String { Self.step }
    var version: String { Self.version }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        try Task.checkCancellation()
        return Self.encode(Self.score(of: image))
    }

    /// 라플라시안 분산. 밝기는 0~255로 본다. 3×3보다 작거나 흑백으로 그리지 못한 그림은 0이다.
    static func score(of image: CGImage) -> Double {
        let width = image.width, height = image.height
        guard width >= 3, height >= 3 else { return 0 }
        // 색 공간과 알파가 무엇이든 같은 흑백 8비트로 그린다. 투명한 곳은 검게 깔린다.
        var gray = [UInt8](repeating: 0, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }

        let count = width * height
        var source = [Float](repeating: 0, count: count)
        vDSP_vfltu8(gray, 1, &source, 1, vDSP_Length(count))
        var laplacian = [Float](repeating: 0, count: count)
        // 가장자리는 바깥을 같은 밝기로 늘려 본다. 그림의 테두리가 경계로 잡히지 않는다.
        let kernel: [Float] = [0, 1, 0, 1, -4, 1, 0, 1, 0]
        let status = source.withUnsafeMutableBytes { sourceBytes in
            laplacian.withUnsafeMutableBytes { destinationBytes in
                var input = vImage_Buffer(
                    data: sourceBytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                    rowBytes: width * MemoryLayout<Float>.size
                )
                var output = vImage_Buffer(
                    data: destinationBytes.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width),
                    rowBytes: width * MemoryLayout<Float>.size
                )
                return vImageConvolve_PlanarF(&input, &output, nil, 0, 0, kernel, 3, 3, 0, vImage_Flags(kvImageEdgeExtend))
            }
        }
        guard status == kvImageNoError else { return 0 }

        var mean: Float = 0
        var meanSquare: Float = 0
        vDSP_meanv(laplacian, 1, &mean, vDSP_Length(count))
        vDSP_measqv(laplacian, 1, &meanSquare, vDSP_Length(count))
        let variance = Double(meanSquare) - Double(mean) * Double(mean)
        return variance.isFinite ? max(0, variance) : 0
    }

    static func encode(_ score: Double) -> Data {
        withUnsafeBytes(of: score.bitPattern.littleEndian) { Data($0) }
    }

    /// 장부의 값을 점수로 되돌린다. 8바이트가 아니거나 음수, 무한대면 nil이다.
    static func decode(_ data: Data) -> Double? {
        guard data.count == 8 else { return nil }
        let bits = data.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * $1.offset) }
        let score = Double(bitPattern: bits)
        return score.isFinite && score >= 0 ? score : nil
    }
}
