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
    let hash: Int
    let turns: Int
    let correlation: Double
    let feature: Double
    let contrast: Double
    let aspect: Double

    /// `CopyRule.standard`로 사본이라고 볼지. 돌리지 않은 쌍만 특징값을 본다.
    var passes: Bool {
        hash <= 6 && correlation >= 0.99 && contrast >= 8 && aspect <= 0.03 && (turns != 0 || feature <= 0.3)
    }
}

/// 돌림 네 가지 중 해시가 가장 가까운 것으로 잰다(`CopyFinder`와 같다). 특징값은 돌리지 않은 그대로다.
func measure(_ a: CGImage, _ b: CGImage) -> Measure {
    let sa = CopySignature(image: a)!, sb = CopySignature(image: b)!
    let best = (0..<4).map { turns in (turns, sa.rotated(turns)) }
        .min { $0.1.hash.distance(sb.hash) < $1.1.hash.distance(sb.hash) }!
    return Measure(
        hash: best.1.hash.distance(sb.hash), turns: best.0, correlation: best.1.correlation(sb),
        feature: distance(featurePrint(a), featurePrint(b)), contrast: min(sa.contrast, sb.contrast),
        aspect: abs(best.1.logAspect - sb.logAspect)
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
    let hashes = row.values.map { Double($0.hash) }, correlations = row.values.map(\.correlation), features = row.values.map(\.feature)
    let contrasts = row.values.map(\.contrast)
    let turns = Set(row.values.map(\.turns)).sorted().map(String.init).joined(separator: ",")
    return "| \(row.label) | \(row.values.count) | \(range(hashes, "%.0f")) | \(range(correlations, "%.3f")) | \(range(features, "%.3f")) | \(range(contrasts, "%.0f")) | \(turns) | \(row.values.filter(\.passes).count) |"
}

// MARK: 돌리기

let seeds: [UInt64] = Array(1...12)
var rows: [Row] = []

func copies(_ label: String, _ make: (CGImage) -> CGImage) {
    rows.append(Row(label: label, values: seeds.map { seed in
        let original = scene(seed: seed)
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
others("다름: 서로 다른 장면") { (scene(seed: $0), scene(seed: $0 + 100)) }

print("| 쌍 | 수 | 해시 거리(112비트) | 격자 상관 | 특징값 거리 | 낮은 쪽 대비 | 고른 돌림 | 사본으로 봄 |")
print("| --- | --- | --- | --- | --- | --- | --- | --- |")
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
// `CopyFinder.candidates`와 같은 고리(비율로 정렬, 해시로 거르고 남은 쌍만 격자 상관)를 1만 6천 장에 돌린다.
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

let before = footprint()
var random = Random(state: 99)
let count = 16_000
let library = (0..<count).map { index in
    (id: String(format: "photo-%05d", index), data: CopySignature(width: 512, height: 384, grid: smoothGrid(&random)).data)
}
/// `CopyFinder.candidates`와 같은 고리. `fresh`의 사진만 조각이 같은 사진과 견준다.
func run(_ entries: [(id: String, aspect: Double, hash: CopyHash, signature: CopySignature, rank: Int)], fresh: [Int]) -> (compared: Int, kept: Int) {
    var buckets = Array(repeating: [UInt16: [Int]](), count: 7)
    for (index, entry) in entries.enumerated() {
        for (piece, value) in entry.hash.pieces.enumerated() { buckets[piece][value, default: []].append(index) }
    }
    var seen = Array(repeating: -1, count: entries.count), stamp = 0, compared = 0, kept = 0
    for q in fresh {
        let rank = entries[q].rank
        for turns in 0..<4 {
            let turned = entries[q].signature.rotated(turns)
            let hash = turned.hash
            stamp += 1
            for index in hash.pieces.enumerated().flatMap({ buckets[$0.offset][$0.element] ?? [] }) where seen[index] != stamp {
                seen[index] = stamp
                let entry = entries[index]
                guard entry.rank < rank, abs(entry.aspect - turned.logAspect) <= 0.03 else { continue }
                compared += 1
                if hash.distance(entry.hash) <= 6, turned.correlation(entry.signature) >= 0.99 { kept += 1 }
            }
        }
    }
    return (compared, kept)
}

let started = Date()
let signatures = Dictionary(uniqueKeysWithValues: library.map { ($0.id, CopySignature($0.data)!) })
let entries = signatures.filter { $0.value.contrast >= 8 }.sorted { $0.key < $1.key }.enumerated()
    .map { (id: $0.element.key, aspect: $0.element.value.logAspect, hash: $0.element.value.hash, signature: $0.element.value, rank: $0.offset) }
let first = run(entries, fresh: Array(entries.indices))
print("\n1만 6천 장 처음 견줌: \(String(format: "%.2f", Date().timeIntervalSince(started)))초(장부 값 풀기 포함), 조각이 같아 비율까지 본 쌍 \(first.compared), 남은 쌍 \(first.kept), 메모리 +\(String(format: "%.1f", footprint() - before))MB(그림 만들기 포함)")

// 사진이 100장 늘었을 때: 앞의 사진은 이미 견줬고(rank -1) 새 100장만 본다.
let grown = entries.enumerated().map { index, entry in (id: entry.id, aspect: entry.aspect, hash: entry.hash, signature: entry.signature, rank: index >= entries.count - 100 ? index : -1) }
let incremental = Date()
let second = run(grown, fresh: Array((entries.count - 100)..<entries.count))
print("100장 늘었을 때: \(String(format: "%.3f", Date().timeIntervalSince(incremental)))초, 비율까지 본 쌍 \(second.compared)")
