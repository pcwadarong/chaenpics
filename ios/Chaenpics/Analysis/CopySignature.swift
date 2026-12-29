import CoreGraphics
import Foundation

/// 날짜가 달라진 같은 사진(메신저로 받은 사본, 다시 저장한 사진)을 알아볼 작은 값. 512px 썸네일에서 계산한다.
///
/// 그림을 16×16칸으로 나눠 칸마다 밝기 평균(0~255)을 둔다. 크기를 줄이거나 다시 압축하거나 형식이 바뀌어도
/// 칸의 평균은 거의 그대로라 같은 사진이면 두 격자가 거의 같다. 썸네일은 방향 정보를 적용해 세운 것이다(`AnalysisImageSource`).
///
/// - 격자에서 112비트 해시(`hash`)를 만들어 후보를 먼저 거른다. 1만 6천 장을 모두 쌍으로 보면 1억 2천만 쌍이라
///   특징값(768개 숫자)으로는 견줄 수 없고, 해시는 두 번의 비트 세기로 끝난다.
/// - 남은 쌍은 격자의 상관(`correlation`)과 특징값 거리로 다시 본다(`CopyFinder`).
/// - 격자를 90도씩 돌려 견줄 수 있어 방향 정보만 다른 사본도 찾는다.
///
/// 앱 타입에 기대지 않는다. 맥에서 기준값을 재는 도구(`ios/tools/copy-lab`)가 같은 파일을 쓴다.
struct CopySignature: Equatable, Sendable {
    static let side = 16
    static let cells = side * side
    /// 값의 모양. 바꾸면 장부의 버전(`CopySignatureAnalyzer.version`)도 올린다.
    static let format: UInt8 = 1

    /// 계산한 썸네일의 크기. 가로세로 비율로 자른 사진과 돌린 사진을 가른다.
    let width: Int
    let height: Int
    /// 위에서 아래로, 왼쪽에서 오른쪽으로 칸마다 밝기 평균.
    let grid: [UInt8]

    init(width: Int, height: Int, grid: [UInt8]) {
        self.width = width
        self.height = height
        self.grid = grid
    }

    /// 그림을 흑백 64×64로 줄여 그린 뒤 4×4씩 평균을 낸다. 가로세로 비율은 무시하고 늘려 그린다(비율은 따로 둔다).
    init?(image: CGImage) {
        let drawn = 64
        var pixels = [UInt8](repeating: 0, count: drawn * drawn)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: drawn, height: drawn, bitsPerComponent: 8, bytesPerRow: drawn,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: drawn, height: drawn))
            return true
        }
        guard ok, image.width > 0, image.height > 0 else { return nil }
        let block = drawn / Self.side
        var grid = [UInt8](repeating: 0, count: Self.cells)
        for row in 0..<Self.side {
            for column in 0..<Self.side {
                var sum = 0
                for y in 0..<block {
                    for x in 0..<block { sum += Int(pixels[(row * block + y) * drawn + column * block + x]) }
                }
                grid[row * Self.side + column] = UInt8((sum + block * block / 2) / (block * block))
            }
        }
        self.init(width: image.width, height: image.height, grid: grid)
    }

    /// 1바이트 모양, 가로와 세로(각 2바이트, 리틀 엔디언), 격자 256바이트.
    var data: Data {
        var data = Data([Self.format])
        for value in [width, height] {
            let clamped = UInt16(clamping: value)
            data.append(UInt8(clamped & 0xFF))
            data.append(UInt8(clamped >> 8))
        }
        data.append(contentsOf: grid)
        return data
    }

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count == 5 + Self.cells, bytes[0] == Self.format else { return nil }
        let width = Int(bytes[1]) | Int(bytes[2]) << 8
        let height = Int(bytes[3]) | Int(bytes[4]) << 8
        guard width > 0, height > 0 else { return nil }
        self.init(width: width, height: height, grid: Array(bytes[5...]))
    }

    /// 가로 ÷ 세로의 로그. 돌리면 부호만 바뀐다.
    var logAspect: Double { log(Double(width) / Double(height)) }

    /// 시계 방향으로 90도 × `quarterTurns` 돌린 격자.
    func rotated(_ quarterTurns: Int) -> CopySignature {
        let turns = ((quarterTurns % 4) + 4) % 4
        var grid = grid, width = width, height = height
        let side = Self.side
        for _ in 0..<turns {
            var next = grid
            for row in 0..<side {
                for column in 0..<side { next[row * side + column] = grid[(side - 1 - column) * side + row] }
            }
            grid = next
            swap(&width, &height)
        }
        return CopySignature(width: width, height: height, grid: grid)
    }

    /// 칸 밝기의 표준편차(0~255). 작으면 거의 한 색이라 해시가 잡음에 흔들려 사본을 가릴 수 없다.
    var contrast: Double {
        let values = grid.map(Double.init)
        let mean = values.reduce(0, +) / Double(values.count)
        return (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot()
    }

    /// 112비트 해시. 격자를 2×2씩 묶은 8×8에서 옆 칸보다 밝은지(56비트), 아래 칸보다 밝은지(56비트).
    var hash: CopyHash {
        var small = [Int](repeating: 0, count: 64)
        for row in 0..<8 {
            for column in 0..<8 {
                let top = row * 2 * Self.side + column * 2
                small[row * 8 + column] = Int(grid[top]) + Int(grid[top + 1]) + Int(grid[top + Self.side]) + Int(grid[top + Self.side + 1])
            }
        }
        var across: UInt64 = 0, down: UInt64 = 0, bit = 0
        for row in 0..<8 {
            for column in 0..<7 {
                if small[row * 8 + column] < small[row * 8 + column + 1] { across |= 1 << UInt64(bit) }
                if small[column * 8 + row] < small[(column + 1) * 8 + row] { down |= 1 << UInt64(bit) }
                bit += 1
            }
        }
        return CopyHash(across: across, down: down)
    }

    /// 두 격자의 칸 밝기 차이의 제곱평균제곱근(0~255). 상관은 밝기를 통째로 올리거나 대비를 바꿔도 1이라,
    /// 어두운 바탕에 밝은 곳 하나인 사진처럼 모양만 같은 다른 사진을 가르지 못한다. 사본은 밝기까지 거의 그대로다.
    func difference(_ other: CopySignature) -> Double {
        var sum = 0.0
        for index in 0..<Self.cells {
            let delta = Double(grid[index]) - Double(other.grid[index])
            sum += delta * delta
        }
        return (sum / Double(Self.cells)).squareRoot()
    }

    /// 두 격자의 피어슨 상관(-1~1). 한쪽이 한 색이면 0이다.
    func correlation(_ other: CopySignature) -> Double {
        let n = Double(Self.cells)
        var sumA = 0.0, sumB = 0.0, sumAA = 0.0, sumBB = 0.0, sumAB = 0.0
        for index in 0..<Self.cells {
            let a = Double(grid[index]), b = Double(other.grid[index])
            sumA += a
            sumB += b
            sumAA += a * a
            sumBB += b * b
            sumAB += a * b
        }
        let covariance = sumAB - sumA * sumB / n
        let spread = ((sumAA - sumA * sumA / n) * (sumBB - sumB * sumB / n)).squareRoot()
        return spread > 0 ? covariance / spread : 0
    }
}

/// 격자에서 만든 112비트(56 + 56).
struct CopyHash: Equatable, Hashable, Sendable {
    let across: UInt64
    let down: UInt64

    static let bits = 112

    /// 16비트씩 7조각. 다른 비트가 6개 이하인 두 해시는 7조각 중 하나가 반드시 같다(비둘기집).
    /// 그래서 조각마다 같은 값끼리 모아 두면 모든 쌍을 세지 않고 후보만 꺼낸다.
    var pieces: [UInt16] {
        // 112비트를 앞 64비트(across 56 + down의 아래 8)와 뒤 48비트(down의 나머지)로 나눠 16비트씩 자른다.
        let front = across | (down << 56), back = down >> 8
        return [0, 16, 32, 48].map { UInt16(truncatingIfNeeded: front >> $0) } + [0, 16, 32].map { UInt16(truncatingIfNeeded: back >> $0) }
    }

    /// 다른 비트 수(0~112).
    func distance(_ other: CopyHash) -> Int {
        (across ^ other.across).nonzeroBitCount + (down ^ other.down).nonzeroBitCount
    }
}

extension CopyHash {
    /// 해시를 만드는 방법의 이름. 바꾸면 올리고 `CopyRule.methods`에 새 번호를 더한다.
    static let method = "grad8x8-112"
}

/// 사본으로 볼 기준. 코드로 그린 시험 그림으로 잰 값이다(`ios/tools/copy-lab`, PR 263의 표).
/// 값을 바꾸면 `CopyRule.methods`에 새 번호를 더한다.
struct CopyRule: Hashable, Sendable {
    /// 해시(112비트)에서 다른 비트가 이만큼 이하인 쌍만 다시 본다. 사본은 0~2, 서로 다른 장면은 32 이상이었다.
    /// 조각 색인(`CopyHash.pieces`)이 놓치지 않는 것은 6까지다.
    var maxHash = 6
    /// 격자의 상관이 이 값 이상이어야 한다. 줄이기, 다시 압축, 형식 바꿈은 1.000, 1.5% 옮긴 연사는 0.953~0.979였다.
    var minCorrelation = 0.99
    /// 칸 밝기 차이(`CopySignature.difference`, 0~255)가 이 값 이하여야 한다. 상관이 놓치는 밝기와 대비의 차이를 본다.
    /// 줄이기, 다시 압축, 형식 바꿈, 돌림 사본은 0.0~0.7, 어두운 바탕에 밝은 곳 하나인 다른 사진은 2.3~11.2, 0.5% 옮긴 연사는 7.4~8.1이었다.
    /// 대신 0.5%(1.9~2.8)와 1%(3.8~5.6)씩 자른 사본도 놓친다. 잘못 묶는 것이 놓치는 것보다 나빠서 골랐다.
    var maxDifference = 1.5
    /// 돌리지 않은 쌍은 특징값(`FeaturePrintAnalyzer`) 거리도 이 값 이하여야 한다. 시험 그림의 사본은 0.016~0.239였다.
    var maxFeatureDistance = 0.3
    /// 돌려야만 맞는 쌍의 해시. 특징값을 볼 수 없어서(돌리면 특징값이 달라진다) 돌리지 않은 쌍보다 조인다. 돌린 사본은 0~1이었다.
    var maxTurnedHash = 2
    /// 돌려야만 맞는 쌍의 격자 상관. 돌린 사본은 0.9995 이상이었다.
    var minTurnedCorrelation = 0.998
    /// 돌려야만 맞는 쌍에서, 사진을 그만큼 돌린 격자와 원래 격자의 상관이 이 값 이하여야 한다.
    /// 돌려도 비슷한 사진(위아래가 대칭에 가까운 사진)은 어느 쪽이 맞는지 가를 수 없어 짝으로 내지 않는다.
    var maxSelfSimilarity = 0.9
    /// 격자 밝기의 표준편차가 이보다 작은 사진(거의 한 색)은 견주지 않는다. 시험 그림은 한 색이 1~2, 문서와 화면 캡처가 23 이상이었다.
    var minContrast = 8.0
    /// 가로세로 비율(로그)의 차이가 이만큼 안이어야 한다. 썸네일의 반올림과 1% 안쪽으로 자른 것만 받는다.
    var aspectTolerance = 0.03
    /// 한 사진이 장부에 남기는 짝의 수. 특징값까지 본 뒤 상관이 높은 것부터 남긴다. 한 묶음이 10장까지라 넉넉하다.
    /// 넘쳐서 자른 사진은 남긴 짝이 휴지통에 가면 다시 견준다(`CopyFinder.scan`).
    var maxMatchesPerPhoto = 32
    /// 한 사진이 특징값을 보기 전에 남기는 격자 후보의 수. 똑같은 사진이 아주 많아도(1,000장) 후보가 사진 수의 제곱으로 늘지 않게 한다.
    /// 특징값에서 떨어질 후보가 진짜 짝을 밀어내지 않게 `maxMatchesPerPhoto`보다 넉넉히 둔다.
    var maxCandidatesPerPhoto = 256
    /// 찍은 시각이 이만큼(초) 안인 두 장은 보지 않는다. 비슷한 사진(`SimilarPhotoFinder`)이 맡는다.
    var window: TimeInterval = 30 * 60
    /// 한 묶음의 최대 장 수. 묶음 안의 모든 쌍을 내서 한 묶음이 45짝을 넘지 않는다.
    var maxGroupSize = 10

    static let standard = CopyRule()

    /// 견주는 기준. 바뀌면 모든 사진을 다시 견준다.
    var scanKey: String {
        "h\(maxHash)-c\(minCorrelation)-d\(maxDifference)-f\(maxFeatureDistance)-k\(minContrast)-a\(aspectTolerance)"
            + "|th\(maxTurnedHash)-tc\(minTurnedCorrelation)-s\(maxSelfSimilarity)-n\(maxMatchesPerPhoto)-p\(maxCandidatesPerPhoto)"
    }

    /// 견줄 사진 하나를 네 방향으로 돌린 해시와 비율. 후보마다 다시 만들지 않으려고 한 번만 계산한다.
    struct Query: Sendable {
        let signature: CopySignature
        let hashes: [CopyHash]
        let aspects: [Double]

        init(_ signature: CopySignature) {
            self.signature = signature
            let turned = (0..<4).map { signature.rotated($0) }
            hashes = turned.map(\.hash)
            aspects = turned.map(\.logAspect)
        }
    }

    /// 비트 세기와 비율만으로 볼 때 `judge`를 통과할 수도 있는지. 상관을 계산하기 전에 대부분을 싸게 거른다.
    func mightMatch(_ query: Query, hash: CopyHash, logAspect: Double) -> Bool {
        (0..<4).contains { turns in
            abs(query.aspects[turns] - logAspect) <= aspectTolerance
                && query.hashes[turns].distance(hash) <= (turns == 0 ? maxHash : maxTurnedHash)
        }
    }

    /// 두 격자를 견준 결과. 특징값을 봐야 하는지도 알려 준다.
    struct Judgement: Equatable, Sendable {
        /// `a`를 시계 방향으로 90도씩 돌린 횟수.
        let turns: Int
        let correlation: Double
        var needsFeature: Bool { turns == 0 }
    }

    /// `a`와 `b`가 격자로 보아 사본인지. 대비가 낮은 사진은 미리 빼고 부른다.
    ///
    /// 돌리지 않은 쪽이 먼저다. 돌리지 않고 격자를 통과하면 그쪽으로 판정하고(특징값까지 본다) 돌린 쪽은 보지 않는다.
    /// 돌린 쪽이 조금 더 비슷해도 돌린 쪽을 고르면 특징값을 건너뛰어, 위아래가 대칭에 가까운 다른 사진이 격자만으로 사본이 된다.
    /// 돌려야만 맞는 쌍은 더 조인 기준과 함께, 그 사진이 돌려도 비슷하지 않을 때만 받는다.
    func judge(_ a: CopySignature, _ b: CopySignature) -> Judgement? {
        let upright = a.correlation(b)
        if abs(a.logAspect - b.logAspect) <= aspectTolerance, a.hash.distance(b.hash) <= maxHash, upright >= minCorrelation,
           a.difference(b) <= maxDifference {
            return Judgement(turns: 0, correlation: upright)
        }
        // 돌리지 않은 쪽이 거의 맞았다면 돌린 쪽은 어느 쪽인지 가를 수 없다.
        guard upright <= maxSelfSimilarity else { return nil }
        var best: Judgement?
        for turns in 1...3 {
            let turned = a.rotated(turns)
            guard abs(turned.logAspect - b.logAspect) <= aspectTolerance, turned.hash.distance(b.hash) <= maxTurnedHash else { continue }
            let correlation = turned.correlation(b)
            guard correlation >= minTurnedCorrelation, turned.difference(b) <= maxDifference, turned.correlation(a) <= maxSelfSimilarity,
                  correlation > (best?.correlation ?? -1) else { continue }
            best = Judgement(turns: turns, correlation: correlation)
        }
        return best
    }
}
