// 사본 찾기의 기준값을 재는 맥 도구. 코드로 그린 시험 그림만 쓴다(AGENTS.md 0-8). 사진 파일은 읽지 않는다.
//
// 돌리기:
//   swiftc -O ios/tools/copy-lab/main.swift ios/Chaenpics/Analysis/CopySignature.swift -o /tmp/copy-lab && /tmp/copy-lab
//
// 그림마다 원본을 앱이 올릴 때처럼 512px 썸네일로 만들고(방향 정보 적용), 사본과 다른 사진도 같은 길로 만든 뒤
// 해시 거리, 격자 상관, Vision 특징값 거리(개정 2, 앱과 같은 설정)를 잰다. 맥의 Vision 값은 폰과 조금 다를 수 있다.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

// MARK: 그림

struct Random {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
}

func context(_ width: Int, _ height: Int) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
}

/// 작은 난수 그림을 크게 늘려 그리면 부드러운 얼룩이 된다. 사진의 하늘, 땅, 그림자 같은 큰 밝기 변화를 흉내 낸다.
func noise(_ random: inout Random, _ width: Int, _ height: Int, light: CGFloat) -> CGImage {
    let c = context(width, height)
    for y in 0..<height {
        for x in 0..<width {
            let v = { (r: inout Random) in min(max(r.unit() + light, 0), 1) }
            c.setFillColor(CGColor(srgbRed: v(&random), green: v(&random), blue: v(&random), alpha: 1))
            c.fill(CGRect(x: x, y: y, width: 1, height: 1))
        }
    }
    return c.makeImage()!
}

/// 사진 같은 장면. `shift`는 카메라가 옮긴 양(너비 비율), `light`는 밝기, `changed`는 다시 그린 도형 비율(사람과 물건이 바뀐 다른 날).
func scene(seed: UInt64, width: Int = 2016, height: Int = 1512, shift: CGFloat = 0, light: CGFloat = 0, changed: Double = 0) -> CGImage {
    var random = Random(state: seed)
    var other = Random(state: seed &* 31 &+ 7)
    let c = context(width, height)
    c.interpolationQuality = .high
    let dx = shift * CGFloat(width)
    let wide = CGRect(x: -CGFloat(width) * 0.1 + dx, y: -CGFloat(height) * 0.1, width: CGFloat(width) * 1.2, height: CGFloat(height) * 1.2)
    c.draw(noise(&random, 12, 9, light: light), in: wide)
    c.setAlpha(0.18)
    c.draw(noise(&random, 160, 120, light: light), in: wide)
    c.setAlpha(1)
    for index in 0..<16 {
        let redraw = Double(index) / 16 < changed
        var r = redraw ? other : random
        let color = CGColor(srgbRed: min(max(r.unit() + light, 0), 1), green: min(max(r.unit() + light, 0), 1), blue: min(max(r.unit() + light, 0), 1), alpha: 1)
        let rect = CGRect(
            x: r.unit() * CGFloat(width) * 0.9 + dx, y: r.unit() * CGFloat(height) * 0.9,
            width: 40 + r.unit() * CGFloat(width) * 0.3, height: 40 + r.unit() * CGFloat(height) * 0.3
        )
        if redraw { other = r } else { random = r }
        c.setFillColor(color)
        if index.isMultiple(of: 2) { c.fillEllipse(in: rect) } else { c.fill(rect) }
    }
    return c.makeImage()!
}

/// 흰 종이에 글줄(회색 막대). 서로 다른 문서도 값이 비슷하게 나온다.
func document(seed: UInt64, width: Int = 1512, height: Int = 2016) -> CGImage {
    var random = Random(state: seed)
    let c = context(width, height)
    c.setFillColor(CGColor(gray: 0.97, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    c.setFillColor(CGColor(gray: 0.25, alpha: 1))
    var y = CGFloat(height) * 0.9
    while y > CGFloat(height) * 0.08 {
        let paragraphEnd = random.unit() < 0.2
        let length = paragraphEnd ? 0.2 + random.unit() * 0.5 : 0.75 + random.unit() * 0.1
        c.fill(CGRect(x: CGFloat(width) * 0.1, y: y, width: CGFloat(width) * length, height: CGFloat(height) * 0.012))
        y -= CGFloat(height) * (paragraphEnd ? 0.05 : 0.028)
    }
    return c.makeImage()!
}

/// 화면 캡처처럼 생긴 그림: 흰 바탕, 위 막대, 동그란 얼굴 칸과 글줄이 있는 목록.
func screenshot(seed: UInt64, width: Int = 1179, height: Int = 2556) -> CGImage {
    var random = Random(state: seed)
    let c = context(width, height)
    c.setFillColor(CGColor(gray: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    c.setFillColor(CGColor(gray: 0.94, alpha: 1))
    c.fill(CGRect(x: 0, y: CGFloat(height) * 0.9, width: CGFloat(width), height: CGFloat(height) * 0.1))
    var y = CGFloat(height) * 0.82
    while y > CGFloat(height) * 0.05 {
        c.setFillColor(CGColor(srgbRed: random.unit(), green: random.unit(), blue: random.unit(), alpha: 1))
        c.fillEllipse(in: CGRect(x: CGFloat(width) * 0.05, y: y, width: CGFloat(width) * 0.12, height: CGFloat(width) * 0.12))
        c.setFillColor(CGColor(gray: 0.2, alpha: 1))
        c.fill(CGRect(x: CGFloat(width) * 0.22, y: y + CGFloat(width) * 0.07, width: CGFloat(width) * (0.3 + random.unit() * 0.3), height: CGFloat(width) * 0.03))
        c.setFillColor(CGColor(gray: 0.6, alpha: 1))
        c.fill(CGRect(x: CGFloat(width) * 0.22, y: y + CGFloat(width) * 0.02, width: CGFloat(width) * (0.4 + random.unit() * 0.3), height: CGFloat(width) * 0.025))
        y -= CGFloat(width) * 0.18
    }
    return c.makeImage()!
}

/// 거의 한 색(벽, 하늘, 렌즈를 가린 사진). 아주 옅은 얼룩만 있다.
func flat(seed: UInt64, width: Int = 2016, height: Int = 1512) -> CGImage {
    var random = Random(state: seed)
    let c = context(width, height)
    let base = (random.unit(), random.unit(), random.unit())
    c.setFillColor(CGColor(srgbRed: base.0, green: base.1, blue: base.2, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    c.setAlpha(0.04)
    c.interpolationQuality = .high
    c.draw(noise(&random, 8, 6, light: 0), in: CGRect(x: 0, y: 0, width: width, height: height))
    return c.makeImage()!
}

/// 같은 양식의 문서(신청서, 영수증). 칸과 머리글은 `template`이 정하고, 칸에 적힌 글과 숫자만 `fill`마다 다르다.
func form(template: UInt64, fill: UInt64, width: Int = 1512, height: Int = 2016) -> CGImage {
    var layout = Random(state: template)
    var writing = Random(state: fill &* 977 &+ 13)
    let c = context(width, height)
    let w = CGFloat(width), h = CGFloat(height)
    c.setFillColor(CGColor(gray: 0.98, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    c.setFillColor(CGColor(gray: 0.3 + layout.unit() * 0.3, alpha: 1))
    c.fill(CGRect(x: w * 0.06, y: h * 0.88, width: w * 0.88, height: h * 0.06))
    let rows = 8 + Int(layout.unit() * 6)
    c.setStrokeColor(CGColor(gray: 0.35, alpha: 1))
    c.setLineWidth(3)
    for row in 0..<rows {
        let y = h * 0.82 - CGFloat(row) * h * 0.7 / CGFloat(rows)
        c.stroke(CGRect(x: w * 0.06, y: y - h * 0.7 / CGFloat(rows), width: w * 0.88, height: h * 0.7 / CGFloat(rows)))
        c.setFillColor(CGColor(gray: 0.45, alpha: 1))
        c.fill(CGRect(x: w * 0.08, y: y - h * 0.035, width: w * (0.1 + layout.unit() * 0.12), height: h * 0.012))
        // 칸에 적은 글과 숫자. 사람마다 다르다.
        c.setFillColor(CGColor(gray: 0.15, alpha: 1))
        c.fill(CGRect(x: w * 0.42, y: y - h * 0.035, width: w * (0.1 + writing.unit() * 0.4), height: h * 0.013))
    }
    return c.makeImage()!
}

/// 삼각대로 같은 자리에서 다른 날 찍은 사진. 구도는 그대로이고 빛(밝기, 한쪽에서 드는 그림자)과 사람(작은 도형)만 다르다.
func tripod(seed: UInt64, day: UInt64, width: Int = 2016, height: Int = 1512) -> CGImage {
    var people = Random(state: day &* 7919 &+ seed)
    let base = scene(seed: seed, width: width, height: height, light: day == 0 ? 0 : 0.06)
    let c = context(width, height)
    c.draw(base, in: CGRect(x: 0, y: 0, width: width, height: height))
    if day != 0 {
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 0, alpha: 0.25), CGColor(gray: 0, alpha: 0)] as CFArray, locations: [0, 1])!
        c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: CGFloat(width) * 0.6, y: 0), options: [])
    }
    for _ in 0..<4 {
        c.setFillColor(CGColor(srgbRed: people.unit(), green: people.unit(), blue: people.unit(), alpha: 1))
        let size = CGFloat(width) * (0.03 + people.unit() * 0.03)
        c.fillEllipse(in: CGRect(x: people.unit() * CGFloat(width) * 0.9, y: people.unit() * CGFloat(height) * 0.4, width: size, height: size * 2.5))
    }
    return c.makeImage()!
}

/// 어두운 바탕에 밝은 곳 하나(달, 무대 조명, 창문). 밝은 곳의 자리는 `seed`가 정하고, 모양과 무늬는 `variant`마다 조금 다르다.
func darkSpot(seed: UInt64, variant: UInt64, width: Int = 2016, height: Int = 1512) -> CGImage {
    var place = Random(state: seed)
    var look = Random(state: variant &* 104_729 &+ seed)
    let c = context(width, height)
    c.setFillColor(CGColor(gray: 0.04, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let center = CGPoint(x: (0.2 + place.unit() * 0.6) * CGFloat(width), y: (0.2 + place.unit() * 0.6) * CGFloat(height))
    let radius = CGFloat(height) * (0.12 + place.unit() * 0.1) * (0.93 + look.unit() * 0.14)
    c.setFillColor(CGColor(gray: 0.85 + look.unit() * 0.1, alpha: 1))
    c.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    c.setFillColor(CGColor(gray: 0.6, alpha: 1))
    for _ in 0..<6 {
        let spot = radius * (0.1 + look.unit() * 0.2)
        c.fillEllipse(in: CGRect(x: center.x + (look.unit() - 0.5) * radius, y: center.y + (look.unit() - 0.5) * radius, width: spot, height: spot))
    }
    c.setFillColor(CGColor(gray: 0.7, alpha: 1))
    for _ in 0..<30 { c.fill(CGRect(x: look.unit() * CGFloat(width), y: look.unit() * CGFloat(height), width: 4, height: 4)) }
    return c.makeImage()!
}

// MARK: 사본 만들기

/// 파일로 쓰고 앱처럼 다시 읽는다. `orientation`은 EXIF 방향 값이다(픽셀은 그대로).
func encode(_ image: CGImage, type: UTType, quality: Double, orientation: Int = 1) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality, kCGImagePropertyOrientation: orientation]
    CGImageDestinationAddImage(destination, image, options as CFDictionary)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

/// 앱이 쓰는 썸네일: 긴 변 512px, 방향 정보 적용(`SavedThumbnailSource`, `ImageCopy.downscaled`).
func thumbnail(_ file: Data) -> CGImage {
    let source = CGImageSourceCreateWithData(file as CFData, nil)!
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 512, kCGImageSourceShouldCacheImmediately: true,
    ]
    // 서버의 thumb_sm은 JPEG 0.85로 한 번 더 저장된 것이다.
    let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)!
    let saved = encode(small, type: .jpeg, quality: 0.85)
    return CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(saved as CFData, nil)!, 0, nil)!
}

func resized(_ image: CGImage, maxEdge: Int) -> CGImage {
    let scale = Double(maxEdge) / Double(max(image.width, image.height))
    let c = context(Int(Double(image.width) * scale), Int(Double(image.height) * scale))
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
    return c.makeImage()!
}

/// 가장자리를 `fraction`만큼 자른다. `oneSide`면 오른쪽과 아래만(메신저 편집의 대충 자르기).
func cropped(_ image: CGImage, _ fraction: Double, oneSide: Bool = false) -> CGImage {
    let w = Double(image.width), h = Double(image.height)
    let x = oneSide ? 0 : w * fraction, y = oneSide ? 0 : h * fraction
    let rect = CGRect(x: x, y: y, width: w * (1 - (oneSide ? fraction : 2 * fraction)), height: h * (1 - (oneSide ? fraction : 2 * fraction)))
    return image.cropping(to: rect.integral)!
}

func upright(_ image: CGImage) -> CGImage { thumbnail(encode(image, type: .jpeg, quality: 0.92)) }

// MARK: 재기

func featurePrint(_ image: CGImage) -> [Float] {
    let request = VNGenerateImageFeaturePrintRequest()
    request.revision = VNGenerateImageFeaturePrintRequestRevision2
    request.imageCropAndScaleOption = .scaleFill
    try! VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
    let observation = request.results!.first!
    return observation.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
}

func distance(_ a: [Float], _ b: [Float]) -> Double {
    Double(zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot())
}

struct Measure {
    /// 돌리지 않은 채 잰 값.
    let hash: Int
    let correlation: Double
    let feature: Double
    let contrast: Double
    /// 앱과 같은 판정(`CopyRule.judge`). nil이면 격자에서 떨어졌다.
    let judgement: CopyRule.Judgement?
    /// 고른 돌림(통과 못 했으면 돌리지 않음)에서 칸 밝기 차이(`CopySignature.difference`).
    let difference: Double

    /// 앱이 사본으로 볼지. 돌리지 않은 쌍은 특징값까지 본다.
    var passes: Bool {
        guard contrast >= CopyRule.standard.minContrast, let judgement else { return false }
        return !judgement.needsFeature || feature <= CopyRule.standard.maxFeatureDistance
    }
}

var rule = CopyRule.standard

func measure(_ a: CGImage, _ b: CGImage) -> Measure {
    let sa = CopySignature(image: a)!, sb = CopySignature(image: b)!
    return Measure(
        hash: sa.hash.distance(sb.hash), correlation: sa.correlation(sb),
        feature: distance(featurePrint(a), featurePrint(b)), contrast: min(sa.contrast, sb.contrast), judgement: rule.judge(sa, sb),
        difference: sa.rotated(rule.judge(sa, sb)?.turns ?? 0).difference(sb)
    )
}

struct Row {
    let label: String
    let values: [Measure]
}

func summary(_ row: Row) -> String {
    func range(_ xs: [Double], _ format: String) -> String {
        "\(String(format: format, xs.min()!))~\(String(format: format, xs.max()!))"
    }
    let turns = Set(row.values.compactMap { $0.judgement?.turns }).sorted().map(String.init).joined(separator: ",")
    return "| \(row.label) | \(row.values.count) | \(range(row.values.map { Double($0.hash) }, "%.0f")) | "
        + "\(range(row.values.map(\.correlation), "%.3f")) | \(range(row.values.map(\.feature), "%.3f")) | "
        + "\(range(row.values.map(\.contrast), "%.0f")) | \(range(row.values.map(\.difference), "%.1f")) | \(turns.isEmpty ? "-" : turns) | \(row.values.filter(\.passes).count) |"
}

// MARK: 돌리기

let seeds: [UInt64] = Array(1...12)
var rows: [Row] = []

func copies(_ label: String, of source: (UInt64) -> CGImage = { scene(seed: $0) }, _ make: (CGImage) -> CGImage) {
    rows.append(Row(label: label, values: seeds.map { seed in
        let original = source(seed)
        return measure(upright(original), make(original))
    }))
}

copies("사본: 1280px로 줄여 JPEG 0.7") { thumbnail(encode(resized($0, maxEdge: 1280), type: .jpeg, quality: 0.7)) }
copies("사본: 800px로 줄여 JPEG 0.4") { thumbnail(encode(resized($0, maxEdge: 800), type: .jpeg, quality: 0.4)) }
copies("사본: HEIC 0.6") { thumbnail(encode($0, type: .heic, quality: 0.6)) }
copies("사본: PNG") { thumbnail(encode($0, type: .png, quality: 1)) }
copies("사본: 가장자리 0.5%씩 자름") { upright(cropped($0, 0.005)) }
copies("사본: 가장자리 1%씩 자름") { upright(cropped($0, 0.01)) }
copies("사본: 가장자리 2%씩 자름") { upright(cropped($0, 0.02)) }
copies("사본: 가장자리 5%씩 자름") { upright(cropped($0, 0.05)) }
copies("사본: 오른쪽과 아래 8% 자름") { upright(cropped($0, 0.08, oneSide: true)) }
copies("사본: 방향 정보만 다름(90도)") { thumbnail(encode($0, type: .jpeg, quality: 0.9, orientation: 6)) }
copies("사본: 방향 정보만 다름(180도)") { thumbnail(encode($0, type: .jpeg, quality: 0.9, orientation: 3)) }

copies("사본: 양식 문서를 1280px JPEG 0.7", of: { form(template: $0, fill: $0) }) { thumbnail(encode(resized($0, maxEdge: 1280), type: .jpeg, quality: 0.7)) }
copies("사본: 어두운 바탕의 밝은 곳을 1280px JPEG 0.7", of: { darkSpot(seed: $0, variant: 0) }) { thumbnail(encode(resized($0, maxEdge: 1280), type: .jpeg, quality: 0.7)) }
copies("사본: 삼각대 장면을 1280px JPEG 0.7", of: { tripod(seed: $0, day: 0) }) { thumbnail(encode(resized($0, maxEdge: 1280), type: .jpeg, quality: 0.7)) }

func others(_ label: String, _ pair: (UInt64) -> (CGImage, CGImage)) {
    rows.append(Row(label: label, values: seeds.map { seed in
        let (a, b) = pair(seed)
        return measure(upright(a), upright(b))
    }))
}

others("다름: 연사(0.5% 옮김, 밝기 +0.03)") { (scene(seed: $0), scene(seed: $0, shift: 0.005, light: 0.03)) }
others("다름: 연사(1.5% 옮김, 밝기 +0.03)") { (scene(seed: $0), scene(seed: $0, shift: 0.015, light: 0.03)) }
others("다름: 연사(3% 옮김, 도형 1/8 바뀜)") { (scene(seed: $0), scene(seed: $0, shift: 0.03, changed: 0.125)) }
others("다름: 같은 곳 다른 날(밝기 -0.15, 도형 절반 바뀜)") { (scene(seed: $0), scene(seed: $0, shift: 0.02, light: -0.15, changed: 0.5)) }
others("다름: 흰 문서 둘") { (document(seed: $0), document(seed: $0 + 100)) }
others("다름: 흰 문서와 화면 캡처") { (document(seed: $0), screenshot(seed: $0)) }
others("다름: 화면 캡처 둘") { (screenshot(seed: $0), screenshot(seed: $0 + 100)) }
others("다름: 거의 한 색 둘") { (flat(seed: $0), flat(seed: $0 + 100)) }
others("다름: 같은 양식의 문서(글과 숫자만 다름)") { (form(template: $0, fill: $0), form(template: $0, fill: $0 + 100)) }
others("다름: 삼각대로 같은 곳 다른 날(빛과 사람만 다름)") { (tripod(seed: $0, day: 0), tripod(seed: $0, day: 1)) }
others("다름: 어두운 바탕에 밝은 곳 하나") { (darkSpot(seed: $0, variant: 0), darkSpot(seed: $0, variant: 1)) }
others("다름: 서로 다른 장면") { (scene(seed: $0), scene(seed: $0 + 100)) }

print("| 쌍 | 수 | 해시(돌리지 않음) | 격자 상관(돌리지 않음) | 특징값 거리 | 낮은 쪽 대비 | 밝기 차이 | 격자로 통과한 돌림 | 사본으로 봄 |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
for row in rows { print(summary(row)) }

// 서로 다른 장면 60장의 모든 쌍(1,770쌍)에서 해시 거리가 가장 가까운 것. 후보 거르기에서 몇 쌍이 남는지 본다.
let many = (UInt64(200)..<260).map { CopySignature(image: upright(scene(seed: $0)))! }
var closest: [Int] = []
for i in many.indices {
    for j in many.indices where j > i {
        closest.append((0..<4).map { many[i].rotated($0).hash.distance(many[j].hash) }.min()!)
    }
}
closest.sort()
print("\n서로 다른 장면 1,770쌍의 해시 거리: 최소 \(closest[0]), 1% \(closest[closest.count / 100]), 중앙 \(closest[closest.count / 2])")
for limit in [8, 12, 16, 20, 24] { print("  \(limit) 이하: \(closest.filter { $0 <= limit }.count)쌍") }

// MARK: 1만 6천 장의 시간과 메모리
//
// `CopyFinder.Index`와 같은 고리(비율로 정렬, 해시로 거르고 남은 쌍만 격자 상관)를 1만 6천 장에 돌린다.
// 가장 나쁜 경우로 모두 4:3, 처음 견줌(모든 사진이 새 사진)이다. 격자는 4×4 난수를 부드럽게 늘린 것이다.

func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1_048_576
}

func smoothGrid(_ random: inout Random) -> [UInt8] {
    let coarse = (0..<25).map { _ in Double(random.unit()) * 255 }
    return (0..<256).map { index in
        let y = Double(index / 16) / 15 * 4, x = Double(index % 16) / 15 * 4
        let x0 = min(Int(x), 3), y0 = min(Int(y), 3), fx = x - Double(x0), fy = y - Double(y0)
        let v = coarse[y0 * 5 + x0] * (1 - fx) * (1 - fy) + coarse[y0 * 5 + x0 + 1] * fx * (1 - fy)
            + coarse[(y0 + 1) * 5 + x0] * (1 - fx) * fy + coarse[(y0 + 1) * 5 + x0 + 1] * fx * fy
        return UInt8(min(max(v + Double(random.unit()) * 20 - 10, 0), 255))
    }
}

var random = Random(state: 99)
/// `CopyFinder.Index`와 같은 고리. `fresh`의 사진만, 네 방향 해시의 조각이 같은 사진과 `CopyRule.judge`로 견주고
/// 한 사진에 격자 후보를 `maxCandidatesPerPhoto`개까지 남긴다. 특징값은 보지 않는다(맥에서 1만 6천 개를 만들 수 없다).
/// 앱은 이 후보를 256장씩 특징값으로 거른 뒤 한 사진에 짝을 `maxMatchesPerPhoto`개까지 장부에 남긴다.
func run(_ entries: [(id: String, signature: CopySignature, rank: Int)], fresh: [Int]) -> (judged: Int, kept: Int) {
    var buckets = Array(repeating: [UInt16: [Int]](), count: 7)
    for (index, entry) in entries.enumerated() {
        for (piece, value) in entry.signature.hash.pieces.enumerated() { buckets[piece][value, default: []].append(index) }
    }
    let hashes = entries.map(\.signature.hash), aspects = entries.map(\.signature.logAspect)
    var seen = Array(repeating: -1, count: entries.count), judged = 0, kept = 0
    for q in fresh {
        let rank = entries[q].rank
        var mine = 0
        let query = CopyRule.Query(entries[q].signature)
        for hash in query.hashes {
            for (piece, value) in hash.pieces.enumerated() {
                for index in buckets[piece][value] ?? [] where seen[index] != q {
                    seen[index] = q
                    guard entries[index].rank < rank,
                          rule.mightMatch(query, hash: hashes[index], logAspect: aspects[index]) else { continue }
                    judged += 1 // 비트와 비율을 넘어 격자 판정까지 간 쌍
                    if rule.judge(entries[q].signature, entries[index].signature) != nil { mine += 1 }
                }
            }
        }
        kept += min(mine, rule.maxCandidatesPerPhoto)
    }
    return (judged, kept)
}

func timed(_ label: String, _ signatures: [CopySignature], fresh: Int) {
    let start = footprint()
    let started = Date()
    let decoded = signatures.map { CopySignature($0.data)! }.filter { $0.contrast >= rule.minContrast }
    let entries = decoded.enumerated().map { (id: String(format: "photo-%05d", $0.offset), signature: $0.element, rank: $0.offset >= decoded.count - fresh ? $0.offset : -1) }
    let result = run(entries, fresh: Array((entries.count - fresh)..<entries.count))
    print("\(label): \(String(format: "%.3f", Date().timeIntervalSince(started)))초, 격자 판정까지 간 쌍 \(result.judged), 남긴 후보 \(result.kept), 메모리 +\(String(format: "%.1f", footprint() - start))MB")
}

let library = (0..<16_000).map { _ in CopySignature(width: 512, height: 384, grid: smoothGrid(&random)) }
print("")
timed("1만 6천 장 처음 견줌", library, fresh: library.count)
timed("1만 6천 장에서 100장 늘었을 때", library, fresh: 100)
let same = Array(repeating: CopySignature(image: upright(scene(seed: 5)))!, count: 1_000)
timed("똑같은 사진 1,000장 처음 견줌", same, fresh: same.count)
