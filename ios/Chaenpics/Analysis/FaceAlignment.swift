import CoreGraphics
import Foundation

/// 얼굴 벡터 모델에 넣을 112×112 얼굴을 만든다. InsightFace(ArcFace)가 학습할 때와 같은 방법이다.
/// 눈 둘, 코끝, 입 양 끝의 다섯 점을 정해진 자리(`template`)로 옮기는 닮음 변환(돌리기, 키우기, 옮기기)을 구하고, 그 변환으로 사진을 다시 뽑는다.
/// 자리가 다르게 잘린 얼굴은 같은 사람이어도 벡터가 멀어진다.
///
/// 좌표는 모두 픽셀 단위이고 원점은 왼쪽 위, 픽셀 (0, 0)의 가운데가 (0, 0)이다(OpenCV `warpAffine`과 같다).
enum FaceAlignment {
    static let size = 112

    /// InsightFace `arcface_dst`. 사진에서 왼쪽에 보이는 눈, 오른쪽 눈, 코끝, 입 왼쪽 끝, 입 오른쪽 끝.
    static let template: [CGPoint] = [
        CGPoint(x: 38.2946, y: 51.6963), CGPoint(x: 73.5318, y: 51.5014), CGPoint(x: 56.0252, y: 71.7366),
        CGPoint(x: 41.5493, y: 92.3655), CGPoint(x: 70.7299, y: 92.2041),
    ]

    /// 얼굴 사각형만 알 때 다섯 점의 어림 자리(사각형에 대한 비율). Vision 얼굴 사각형은 눈썹 위에서 턱까지다.
    /// 얼굴 점을 찾지 못한 얼굴에만 쓴다. 고개를 돌린 얼굴은 덜 맞아 벡터가 덜 정확하다.
    private static let boxRatios: [CGPoint] = [
        CGPoint(x: 0.31, y: 0.38), CGPoint(x: 0.69, y: 0.38), CGPoint(x: 0.5, y: 0.57),
        CGPoint(x: 0.35, y: 0.78), CGPoint(x: 0.65, y: 0.78),
    ]

    /// 얼굴 사각형(사진에 대한 비율, 왼쪽 위 원점)에서 어림한 다섯 점.
    static func estimatedLandmarks(for box: FaceBox, width: Int, height: Int) -> [CGPoint] {
        boxRatios.map { ratio in
            CGPoint(
                x: (box.x + box.width * ratio.x) * Double(width) - 0.5,
                y: (box.y + box.height * ratio.y) * Double(height) - 0.5
            )
        }
    }

    /// `source`의 점들을 `target`의 점들에 가장 가깝게 옮기는 닮음 변환(최소제곱). 뒤집기는 하지 않는다.
    /// 점이 모두 한 자리에 있거나 수가 다르면 nil이다.
    static func similarity(from source: [CGPoint], to target: [CGPoint] = template) -> CGAffineTransform? {
        guard source.count == target.count, source.count >= 2 else { return nil }
        let count = Double(source.count)
        let sourceMean = CGPoint(x: source.map(\.x).reduce(0, +) / count, y: source.map(\.y).reduce(0, +) / count)
        let targetMean = CGPoint(x: target.map(\.x).reduce(0, +) / count, y: target.map(\.y).reduce(0, +) / count)
        var spread = 0.0, cosine = 0.0, sine = 0.0
        for (from, to) in zip(source, target) {
            let (px, py) = (from.x - sourceMean.x, from.y - sourceMean.y)
            let (qx, qy) = (to.x - targetMean.x, to.y - targetMean.y)
            spread += px * px + py * py
            cosine += px * qx + py * qy
            sine += px * qy - py * qx
        }
        guard spread > 1e-9, spread.isFinite else { return nil }
        let (a, b) = (cosine / spread, sine / spread)
        // x' = a·x − b·y + tx, y' = b·x + a·y + ty
        return CGAffineTransform(
            a: a, b: b, c: -b, d: a,
            tx: targetMean.x - (a * sourceMean.x - b * sourceMean.y),
            ty: targetMean.y - (b * sourceMean.x + a * sourceMean.y)
        )
    }

    /// 변환으로 112×112 얼굴을 뽑아 모델 입력으로 만든다. 값은 RGB 평면 순서([3, 112, 112])이고 (픽셀 − 127.5) / 127.5다.
    /// 사진 밖은 검은색(0)이다(OpenCV `warpAffine`의 기본값). 두 픽셀 사이는 선형으로 섞는다.
    static func tensor(from image: RGBAPixels, transform: CGAffineTransform) -> [Float] {
        let plane = size * size
        var values = [Float](repeating: 0, count: 3 * plane)
        let inverse = transform.inverted()
        for v in 0..<size {
            for u in 0..<size {
                let point = CGPoint(x: u, y: v).applying(inverse)
                let rgb = image.sample(x: point.x, y: point.y)
                let index = v * size + u
                values[index] = (rgb.r - 127.5) / 127.5
                values[plane + index] = (rgb.g - 127.5) / 127.5
                values[2 * plane + index] = (rgb.b - 127.5) / 127.5
            }
        }
        return values
    }
}

/// 사진을 RGBA 8비트 픽셀로 한 번 풀어 둔 것. 한 장의 얼굴 여러 개를 같은 픽셀에서 뽑는다.
struct RGBAPixels: Sendable {
    let width: Int
    let height: Int
    /// 위 줄부터, 픽셀마다 R, G, B, A.
    let bytes: [UInt8]

    init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 4)
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// sRGB로 그려 푼다. 투명한 곳은 검은 바탕에 얹은 색이 된다.
    init?(_ image: CGImage) {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.init(width: width, height: height, bytes: bytes)
    }

    /// 픽셀 가운데 좌표로 본 (x, y)의 색. 사진 밖의 픽셀은 0이다.
    func sample(x: Double, y: Double) -> (r: Float, g: Float, b: Float) {
        guard x.isFinite, y.isFinite, x > -1, y > -1, x < Double(width), y < Double(height) else { return (0, 0, 0) }
        let (x0, y0) = (Int(x.rounded(.down)), Int(y.rounded(.down)))
        let (fx, fy) = (Float(x - Double(x0)), Float(y - Double(y0)))
        var r: Float = 0, g: Float = 0, b: Float = 0
        func add(_ px: Int, _ py: Int, _ weight: Float) {
            guard weight > 0, px >= 0, py >= 0, px < width, py < height else { return }
            let offset = (py * width + px) * 4
            r += weight * Float(bytes[offset])
            g += weight * Float(bytes[offset + 1])
            b += weight * Float(bytes[offset + 2])
        }
        add(x0, y0, (1 - fx) * (1 - fy))
        add(x0 + 1, y0, fx * (1 - fy))
        add(x0, y0 + 1, (1 - fx) * fy)
        add(x0 + 1, y0 + 1, fx * fy)
        return (r, g, b)
    }
}
