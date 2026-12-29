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
