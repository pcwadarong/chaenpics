import CoreGraphics
import Foundation

/// 사본 찾기에 쓸 격자(`CopySignature`)를 계산한다. Vision을 쓰지 않아 시뮬레이터에서도 폰과 같은 값이다.
/// 장부에는 `CopySignature.data`(261바이트)를 남긴다. 1만 6천 장이면 4MB쯤이다.
struct CopySignatureAnalyzer: PhotoAnalyzer {
    static let step = "copysig"
    /// 격자를 만드는 방법이나 값의 모양을 바꾸면 올린다. 모든 사진을 다시 계산하고 사본도 다시 찾는다.
    static let version = "gray-grid16-\(CopySignature.format)"

    var step: String { Self.step }
    var version: String { Self.version }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        try Task.checkCancellation()
        guard let signature = CopySignature(image: image) else { throw CopySignatureFailure() }
        return signature.data
    }
}

/// 흑백으로 그리지 못했다. 다른 계산 실패처럼 하루에 한 번 센다(`AnalysisQueue`).
struct CopySignatureFailure: Error {}

/// 사본으로 볼 기준. 코드로 그린 시험 그림으로 잰 값이다(`ios/tools/copy-lab`, PR 본문의 표).
struct CopyRule: Hashable, Sendable {
    /// 해시(112비트)에서 다른 비트가 이만큼 이하인 쌍만 다시 본다. 사본은 0~2, 서로 다른 장면은 32 이상이었다.
    var maxHash = 6
    /// 격자의 상관이 이 값 이상이어야 한다. 줄이기, 다시 압축, 형식 바꿈, 방향만 다른 사본은 1.000,
    /// 1%씩 자른 사본은 0.988~0.994, 1.5% 옮긴 연사는 0.953~0.979였다. 연사와 겹치지 않게 자른 사본은 거의 포기했다.
    var minCorrelation = 0.99
    /// 돌리지 않은 쌍은 특징값(`FeaturePrintAnalyzer`) 거리도 이 값 이하여야 한다. 시험 그림의 사본은 0.016~0.239였다.
    /// 돌린 쌍은 특징값이 돌림을 따라 달라져(90도 사본이 0.318~0.472) 보지 않고 격자만 본다.
    var maxFeatureDistance = 0.3
    /// 격자 밝기의 표준편차가 이보다 작은 사진(거의 한 색)은 견주지 않는다. 시험 그림은 한 색이 1~2, 문서와 화면 캡처가 23 이상이었다.
    var minContrast = 8.0
    /// 가로세로 비율(로그)의 차이가 이만큼 안이어야 한다. 썸네일의 반올림과 1% 안쪽으로 자른 것만 받는다.
    var aspectTolerance = 0.03
    /// 찍은 시각이 이만큼(초) 안인 두 장은 보지 않는다. 비슷한 사진(`SimilarPhotoFinder`)이 맡는다.
    var window: TimeInterval = 30 * 60
    /// 한 묶음의 최대 장 수. 짝은 묶음마다 장 수 - 1개라 한 묶음이 9짝을 넘지 않는다.
    var maxGroupSize = 10

    static let standard = CopyRule()

    /// 짝을 찾는 기준. 바뀌면 모든 사진을 다시 견준다.
    var scanKey: String {
        "h\(maxHash)-c\(minCorrelation)-f\(maxFeatureDistance)-k\(minContrast)-a\(aspectTolerance)"
    }

    /// 짝을 고르는 기준까지 합친 것. 서버의 짝에 함께 보낸다. 바뀌면 서버가 옛 짝을 치운다.
    var version: String { "\(scanKeyVersion)-w\(Int(window))-m\(maxGroupSize)" }
}

/// 사본 한 짝. 서버(`photo_a < photo_b`)에 그대로 보낸다.
struct CopyPair: Hashable, Sendable {
    let photoA: Photo.ID
    let photoB: Photo.ID
    /// 1 - 격자 상관(0~0.01). 작을수록 같다. 돌린 쌍도 같은 잣대라 특징값 거리가 아니다.
    let distance: Double
    /// `CopyRule.version`.
    let version: String

    init(_ first: Photo.ID, _ second: Photo.ID, distance: Double, version: String) {
        photoA = min(first, second)
        photoB = max(first, second)
        self.distance = distance
        self.version = version
    }
}

/// 사본 묶음에서 가장 원본에 가까운 사진을 고르는 근거. 화면이 고를 때와 이유를 보여 줄 때 쓴다. 고르기만 하고 지우지 않는다.
/// 해상도가 큰 것, 촬영 정보(EXIF)가 있는 것, 파일이 큰 것 순이다. 메신저는 줄이고 촬영 정보를 지우고 다시 압축해서 셋이 보통 같은 쪽을 가리킨다.
struct CopyOriginalRank: Comparable, Sendable {
    /// 가로 × 세로 픽셀.
    let area: Int
    let hasExif: Bool
    /// 원본 파일 크기(바이트).
    let bytes: Int

    init(area: Int, hasExif: Bool, bytes: Int) {
        self.area = area
        self.hasExif = hasExif
        self.bytes = bytes
    }

    init(_ photo: Photo) {
        self.init(area: photo.width * photo.height, hasExif: photo.exifJson != nil, bytes: photo.bytes)
    }

    /// 원본에 가까운 쪽이 앞(작은 쪽)이다.
    static func < (lhs: CopyOriginalRank, rhs: CopyOriginalRank) -> Bool {
        (-lhs.area, lhs.hasExif ? 0 : 1, -lhs.bytes) < (-rhs.area, rhs.hasExif ? 0 : 1, -rhs.bytes)
    }

    /// 가장 원본에 가까운 사진. 셋이 모두 같으면 먼저 찍은 것, 그다음 id 순이다. 비었으면 nil이다.
    static func original(of photos: [Photo]) -> Photo? {
        photos.min { (CopyOriginalRank($0), $0.takenAt, $0.id) < (CopyOriginalRank($1), $1.takenAt, $1.id) }
    }
}

/// 날짜가 달라진 같은 사진을 찾는다. 장부의 격자와 특징값만 읽고 사진은 읽지 않는다. 서버에 보내지 않는다.
///
/// 1. 아직 견주지 않은 사진(새 사진, 기준이 바뀐 사진)만 견준다. 사진마다 찾은 짝을 장부에 `scannedStep`으로 적어서
///    사진이 조금 늘면 늘어난 것만 다른 모든 사진과 견준다.
/// 2. 견줄 때는 해시 조각이 하나라도 같은 사진만 꺼내(`CopyHash.pieces`) 가로세로 비율과 해시의 비트 차이로 거른다.
///    남은 쌍만 격자 상관과 특징값 거리로 다시 본다. 특징값(장마다 3KB)은 남은 쌍의 사진만 읽는다.
/// 3. 짝을 낼 때 날짜가 30분 안인 쌍, 같은 비슷한 사진 묶음에 든 쌍, 동영상과 스크린샷, RAW 짝의 RAW는 뺀다.
///    한 사진이 여러 묶음에 들지 않게 모두가 서로 짝인 사람끼리만 묶고, 묶음마다 장 수 - 1개의 짝만 낸다.
///
/// 특징값을 아직 계산하지 않았거나 이어서 실패해 끝난 사진은 견주지 않는다(헷갈리면 묶지 않는다). 그래서 특징값을 계산하지 않는 시뮬레이터에서는 짝이 없다.
actor CopyFinder {
    static let scannedStep = "copy.scanned"

    private let ledger: AnalysisLedger
    private let rule: CopyRule
    private let library: @Sendable () async throws -> SimilarLibrary

    init(ledger: AnalysisLedger, rule: CopyRule = .standard, library: @escaping @Sendable () async throws -> SimilarLibrary) {
        self.ledger = ledger
        self.rule = rule
        self.library = library
    }

    /// 새 사진을 견주고 지금 라이브러리의 짝을 모두 준다. 목록을 읽지 못하거나 취소되면 nil이다. 견준 것은 장부에 남는다.
    func pairs() async -> [CopyPair]? {
        guard await scan() else { return nil }
        guard let library = try? await library(), !Task.isCancelled else { return nil }
        let scanned = await ledger.results(step: Self.scannedStep, version: rule.scanKeyVersion)
        return Self.pairs(matches: Self.matches(in: scanned), library: library, rule: rule)
    }

    /// 아직 견주지 않은 사진을 견주고 장부에 적는다. 취소되면 적지 않고 false다.
    func scan() async -> Bool {
        let signatures = await ledger.results(step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version)
        let printed = await ledger.done(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        let scanned = Set(await ledger.results(step: Self.scannedStep, version: rule.scanKeyVersion).keys)
        let ready = signatures.compactMap { id, data in printed.contains(id) ? CopySignature(data).map { (id, $0) } : nil }
        let fresh = ready.filter { !scanned.contains($0.0) }.map(\.0).sorted()
        guard !fresh.isEmpty else { return true }

        let found = Self.candidates(Dictionary(uniqueKeysWithValues: ready), fresh: fresh, rule: rule)
        guard !Task.isCancelled else { return false }
        // 돌리지 않은 쌍만 특징값을 본다. 남은 쌍의 사진만 읽어 메모리를 적게 쓴다.
        let upright = found.filter { $0.turns == 0 }
        let vectors = await ledger.results(
            step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version,
            of: Array(Set(upright.flatMap { [$0.fresh, $0.other] }))
        ).compactMapValues(FeaturePrintAnalyzer.decode)
        var matches: [Photo.ID: [(Photo.ID, Double)]] = [:]
        for candidate in found {
            if candidate.turns == 0 {
                guard let a = vectors[candidate.fresh], let b = vectors[candidate.other],
                      FeaturePrintAnalyzer.distance(a, b) <= rule.maxFeatureDistance else { continue }
            }
            matches[candidate.fresh, default: []].append((candidate.other, 1 - candidate.correlation))
        }
        guard !Task.isCancelled else { return false }
        let rows = fresh.map { id in (photoId: id, result: Self.encode(matches[id] ?? [])) }
        do {
            try await ledger.record(rows, step: Self.scannedStep, version: rule.scanKeyVersion)
        } catch {
            // 다음에 다시 견준다. 사진은 그대로다.
        }
        return true
    }

    /// 해시와 격자로 거른 쌍. 특징값은 아직 보지 않았다.
    struct Candidate: Equatable, Sendable {
        /// 이번에 견준 사진.
        let fresh: Photo.ID
        let other: Photo.ID
        /// `fresh`를 시계 방향으로 90도씩 돌린 횟수.
        let turns: Int
        let correlation: Double
    }

    /// `fresh`의 사진마다 `signatures`의 다른 사진과 견준다. 이미 견준 사진과 `fresh`에서 앞선 사진만 보니 한 쌍은 한 번만 본다.
    /// 해시를 7조각으로 나눠 조각마다 같은 값의 사진을 모아 두고, 조각 하나라도 같은 사진만 꺼내 본다(`CopyHash.pieces`).
    /// 모든 쌍을 세면 1만 6천 장에 2억 번이 넘는다. 기준이 7비트 이상이면 조각으로 다 걸러지지 않아 모두 센다.
    static func candidates(_ signatures: [Photo.ID: CopySignature], fresh: [Photo.ID], rule: CopyRule) -> [Candidate] {
        let order = Dictionary(uniqueKeysWithValues: fresh.enumerated().map { ($0.element, $0.offset) })
        let entries = signatures.filter { $0.value.contrast >= rule.minContrast }.sorted { $0.key < $1.key }
            .map { (id: $0.key, aspect: $0.value.logAspect, hash: $0.value.hash, signature: $0.value, rank: order[$0.key] ?? -1) }
        let usesPieces = rule.maxHash < 7
        var buckets = Array(repeating: [UInt16: [Int]](), count: 7)
        if usesPieces {
            for (index, entry) in entries.enumerated() {
                for (piece, value) in entry.hash.pieces.enumerated() { buckets[piece][value, default: []].append(index) }
            }
        }
        var seen = Array(repeating: -1, count: entries.count)
        var stamp = 0
        var found: [Candidate] = []
        for (rank, id) in fresh.enumerated() {
            if rank.isMultiple(of: 256), Task.isCancelled { return [] }
            guard let signature = signatures[id], signature.contrast >= rule.minContrast else { continue }
            // 정사각형이면 네 방향이 모두 같은 비율이라 한 쌍이 여러 번 나올 수 있다. 가장 가까운 돌림 하나만 둔다.
            var best: [Photo.ID: Candidate] = [:]
            for turns in 0..<4 {
                let turned = signature.rotated(turns)
                let hash = turned.hash
                stamp += 1
                let nearby: [Int] = usesPieces
                    ? hash.pieces.enumerated().flatMap { buckets[$0.offset][$0.element] ?? [] }
                    : Array(entries.indices)
                for index in nearby where seen[index] != stamp {
                    seen[index] = stamp
                    let entry = entries[index]
                    guard entry.rank < rank, entry.id != id, abs(entry.aspect - turned.logAspect) <= rule.aspectTolerance,
                          hash.distance(entry.hash) <= rule.maxHash else { continue }
                    let correlation = turned.correlation(entry.signature)
                    guard correlation >= rule.minCorrelation else { continue }
                    if let previous = best[entry.id], previous.correlation >= correlation { continue }
                    best[entry.id] = Candidate(fresh: id, other: entry.id, turns: turns, correlation: correlation)
                }
            }
            found += best.values.sorted { $0.other < $1.other }
        }
        return found
    }

    /// 장부에 적힌 짝. 같은 쌍은 한 번만 적혀 있다.
    static func matches(in scanned: [Photo.ID: Data]) -> [Pair: Double] {
        var matches: [Pair: Double] = [:]
        for (id, data) in scanned {
            for (other, distance) in decode(data) { matches[Pair(id, other)] = distance }
        }
        return matches
    }

    /// 순서 없는 두 사진.
    struct Pair: Hashable, Sendable {
        let a: Photo.ID
        let b: Photo.ID

        init(_ first: Photo.ID, _ second: Photo.ID) {
            a = min(first, second)
            b = max(first, second)
        }
    }

    /// 찾은 짝에서 낼 짝을 고른다. 가까운 짝부터 보면서 모두가 서로 짝인 사진끼리만 묶고(한 사진은 한 묶음),
    /// 묶음을 처음 잇는 짝만 낸다. 그래서 묶음마다 장 수 - 1개다. 같은 입력이면 늘 같은 결과다.
    static func pairs(matches: [Pair: Double], library: SimilarLibrary, rule: CopyRule) -> [CopyPair] {
        let photos = Dictionary(
            uniqueKeysWithValues: library.photos.filter { $0.deletedAt == nil }.bundleGroups.map { $0[0] }
                .filter { [.photo, .live, .filmScan].contains($0.kind) }.map { ($0.id, $0) }
        )
        var groupsOf: [Photo.ID: Set<String>] = [:]
        for member in library.members { groupsOf[member.photoId, default: []].insert(member.groupId) }
        let allowed = matches.filter { pair, _ in
            guard let a = photos[pair.a], let b = photos[pair.b] else { return false }
            guard abs(a.takenAt.timeIntervalSince(b.takenAt)) > rule.window else { return false }
            return groupsOf[pair.a, default: []].isDisjoint(with: groupsOf[pair.b, default: []])
        }
        let edges = allowed.sorted { ($0.value, $0.key.a, $0.key.b) < ($1.value, $1.key.a, $1.key.b) }

        var groupOf: [Photo.ID: Int] = [:]
        var groups: [[Photo.ID]] = []
        var result: [CopyPair] = []
        let version = rule.version
        for (pair, distance) in edges {
            let left = groupOf[pair.a], right = groupOf[pair.b]
            if let left, left == right { continue }
            let first = left.map { groups[$0] } ?? [pair.a]
            let second = right.map { groups[$0] } ?? [pair.b]
            guard first.count + second.count <= rule.maxGroupSize,
                  first.allSatisfy({ x in second.allSatisfy { allowed[Pair(x, $0)] != nil } }) else { continue }
            let merged = first + second
            let index = left ?? right ?? groups.count
            if index == groups.count { groups.append([]) }
            if let left, let right, left != right { groups[right] = [] }
            groups[index] = merged
            for id in merged { groupOf[id] = index }
            result.append(CopyPair(pair.a, pair.b, distance: distance, version: version))
        }
        return result.sorted { ($0.photoA, $0.photoB) < ($1.photoA, $1.photoB) }
    }

    /// 짝마다 한 줄 `id\t거리`. 거리는 소수 여섯 자리까지.
    static func encode(_ matches: [(Photo.ID, Double)]) -> Data {
        Data(matches.map { "\($0.0)\t\(String(format: "%.6f", $0.1))" }.joined(separator: "\n").utf8)
    }

    static func decode(_ data: Data) -> [(Photo.ID, Double)] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 2, let distance = Double(parts[1]) else { return nil }
            return (String(parts[0]), distance)
        }
    }
}

extension CopyRule {
    /// 장부의 `scannedStep` 버전. 견주는 기준과 격자, 특징값 계산이 바뀌면 모든 사진을 다시 견준다.
    var scanKeyVersion: String { "copy-1|\(CopySignatureAnalyzer.version)|\(FeaturePrintAnalyzer.version)|\(scanKey)" }
}
