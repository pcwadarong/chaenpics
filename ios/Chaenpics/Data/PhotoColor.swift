import CoreImage
import CoreImage.CIFilterBuiltins
import os

/// 색 보정(docs/PHOTO_EDIT.md 4-1). 애플 필터 대신 문서의 식으로 33칸 표(3D LUT)를 만들어 입힌다.
/// 웹도 같은 식과 같은 표로 그려서 두 곳의 색이 같다. 값은 `PhotoEdit.color`의 0이 아닌 것만 쓴다.
enum PhotoColor {
    /// 칸 수(4-1-1). 칸 (i, j, k)의 입력은 (i/32, j/32, k/32)다.
    static let dimension = 33

    /// 항목. 순서는 1-2 표의 순서이고 편집 화면의 아이콘 줄과 정규화한 글자도 이 순서다. 저장 키(`rawValue`)는 1-2 표의 이름이다.
    enum Item: String, CaseIterable, Sendable {
        case brightness, contrast, saturation, highlights, shadows, warmth

        var title: String {
            switch self {
            case .brightness: "밝기"
            case .contrast: "대비"
            case .saturation: "채도"
            case .highlights: "하이라이트"
            case .shadows: "그림자"
            case .warmth: "따뜻함"
            }
        }

        var symbol: String {
            switch self {
            case .brightness: "sun.max"
            case .contrast: "circle.lefthalf.filled"
            case .saturation: "drop.halffull"
            case .highlights: "circle.lefthalf.striped.horizontal"
            case .shadows: "circle.lefthalf.striped.horizontal.inverse"
            case .warmth: "thermometer.medium"
            }
        }
    }

    // MARK: - 색 식 (4-1, 버전 1)

    /// 색 하나에 식을 입힌다. 입력과 출력은 sRGB 감마 값 0~1이다. 시험이 고정값과 견주는 기준이다.
    static func apply(_ color: [String: Int], to rgb: SIMD3<Double>) -> SIMD3<Double> {
        let values = Values(color)
        return values.finish(SIMD3(values.channel(rgb.x, warmth: 1), values.channel(rgb.y, warmth: 0), values.channel(rgb.z, warmth: -1)))
    }

    /// 100으로 나눈 -1~1의 값.
    private struct Values {
        let brightness, contrast, saturation, highlights, shadows, warmth: Double

        init(_ color: [String: Int]) {
            func value(_ item: Item) -> Double { Double(color[item.rawValue] ?? 0) / 100 }
            brightness = value(.brightness)
            contrast = value(.contrast)
            saturation = value(.saturation)
            highlights = value(.highlights)
            shadows = value(.shadows)
            warmth = value(.warmth)
        }

        /// 1~3단계(따뜻함, 밝기, 대비). 채널마다 따로라 표를 만들 때 33개씩만 계산한다.
        /// `warmth`는 r이 1, g가 0, b가 -1이다.
        func channel(_ value: Double, warmth sign: Double) -> Double {
            var c = clamp(value + 0.08 * self.warmth * sign)
            if c > 0 { c = pow(c, pow(2, -0.6 * brightness)) }
            return clamp(0.5 + (c - 0.5) * (1 + 0.6 * contrast))
        }

        /// 4~5단계(하이라이트와 그림자, 채도). 세 채널을 같이 본다.
        func finish(_ rgb: SIMD3<Double>) -> SIMD3<Double> {
            let (r, g, b) = finish(rgb.x, rgb.y, rgb.z)
            return SIMD3(r, g, b)
        }

        /// 표를 만들 때 칸마다 부른다. 디버그 빌드에서 SIMD와 배열이 느려 숫자 셋으로 바로 계산한다.
        func finish(_ r: Double, _ g: Double, _ b: Double) -> (Double, Double, Double) {
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let d = 0.25 * highlights * smoothstep(0.5, 1, y) + 0.25 * shadows * (1 - smoothstep(0, 0.5, y))
            let r2 = clamp(r + d), g2 = clamp(g + d), b2 = clamp(b + d)
            let y2 = 0.2126 * r2 + 0.7152 * g2 + 0.0722 * b2
            let s = 1 + saturation
            return (clamp(y2 + (r2 - y2) * s), clamp(y2 + (g2 - y2) * s), clamp(y2 + (b2 - y2) * s))
        }

        private func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = clamp((x - a) / (b - a))
            return t * t * (3 - 2 * t)
        }

        private func clamp(_ x: Double) -> Double { min(max(x, 0), 1) }
    }

    // MARK: - 표 (4-1-1)

    /// 32비트 float RGBA, r이 가장 빨리 바뀌고 그다음 g, b다(`CIColorCube`의 `cubeData` 헤더 문서의 순서).
    /// 칸 (i, j, k)는 `((k × 33 + j) × 33 + i) × 4`번째 값부터다.
    static func cube(_ color: [String: Int]) -> Data {
        if let data = cubes.withLock({ $0.data(for: color) }) { return data }
        let values = Values(color)
        let n = dimension
        let steps = (0..<n).map { Double($0) / Double(n - 1) }
        // 1~3단계는 채널마다 따로라 r, g, b 각각 33개만 계산하고, 칸마다 4~5단계만 한다. 결과는 칸마다 식을 다 하는 것과 같다.
        let reds = steps.map { values.channel($0, warmth: 1) }
        let greens = steps.map { values.channel($0, warmth: 0) }
        let blues = steps.map { values.channel($0, warmth: -1) }
        var data = Data(count: n * n * n * 4 * MemoryLayout<Float>.size)
        data.withUnsafeMutableBytes { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            var at = 0
            for k in 0..<n {
                for j in 0..<n {
                    for i in 0..<n {
                        let (r, g, b) = values.finish(reds[i], greens[j], blues[k])
                        floats[at] = Float(r)
                        floats[at + 1] = Float(g)
                        floats[at + 2] = Float(b)
                        floats[at + 3] = 1
                        at += 4
                    }
                }
            }
        }
        let built = data
        cubes.withLock { $0.keep(built, for: color) }
        return built
    }

    /// 최근에 만든 표 몇 개. 눈금자를 오가며 같은 값으로 돌아오거나 목록의 여러 장이 같은 색을 쓰면 다시 만들지 않는다.
    private static let cubes = OSAllocatedUnfairLock(initialState: RecentCubes())

    private struct RecentCubes: Sendable {
        private var entries: [(color: [String: Int], data: Data)] = []
        private static let limit = 8

        func data(for color: [String: Int]) -> Data? { entries.first { $0.color == color }?.data }

        mutating func keep(_ data: Data, for color: [String: Int]) {
            entries.removeAll { $0.color == color }
            entries.insert((color, data), at: 0)
            if entries.count > Self.limit { entries.removeLast() }
        }
    }

    // MARK: - 입히기

    /// 썸네일의 색 공간(Display P3 등)에서 표의 색 공간(sRGB)으로 바꾸고 표를 입힌다.
    /// `extrapolate`를 꺼서 sRGB 밖의 색(0~1 밖)은 끝 칸으로 잘린다(4-4).
    static func applied(_ color: [String: Int], to image: CIImage) -> CIImage {
        let filter = CIFilter.colorCubeWithColorSpace()
        filter.inputImage = image
        filter.cubeDimension = Float(dimension)
        filter.cubeData = cube(color)
        filter.extrapolate = false
        filter.colorSpace = sRGB
        return filter.outputImage ?? image
    }

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
}
