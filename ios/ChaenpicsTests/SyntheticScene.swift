import CoreGraphics
import Foundation

/// 실제 사진 대신 쓰는 합성 장면(AGENTS.md 0-8). 같은 `seed`는 같은 도형을 같은 자리에 그린다.
/// `shift`로 조금 옮기고 `light`로 밝기를 바꿔 "같은 자리에서 다시 찍은 사진"을 흉내 낸다.
enum SyntheticScene {
    static func image(seed: UInt64, width: Int = 512, height: Int = 384, shift: CGFloat = 0, light: CGFloat = 0) -> CGImage {
        var random = SplitMix(state: seed)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let size = CGSize(width: width, height: height)
        context.setFillColor(color(&random, light))
        context.fill(CGRect(origin: .zero, size: size))
        for index in 0..<14 {
            context.setFillColor(color(&random, light))
            let rect = CGRect(
                x: random.unit * size.width * 0.9 + shift, y: random.unit * size.height * 0.9,
                width: 30 + random.unit * size.width * 0.4, height: 30 + random.unit * size.height * 0.4
            )
            if index.isMultiple(of: 2) { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }
        return context.makeImage()!
    }

    private static func color(_ random: inout SplitMix, _ light: CGFloat) -> CGColor {
        let clamp = { (value: CGFloat) in min(max(value + light, 0), 1) }
        return CGColor(srgbRed: clamp(random.unit), green: clamp(random.unit), blue: clamp(random.unit), alpha: 1)
    }
}

/// 시드로 정해지는 난수. 테스트마다 같은 그림이 나오게 한다.
private struct SplitMix {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }

    /// 0 이상 1 미만.
    var unit: CGFloat {
        mutating get { CGFloat(next() >> 11) / CGFloat(1 << 53) }
    }
}
