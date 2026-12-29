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

extension CopyRule {
    /// 찾는 방법과 기준의 번호. 서버의 `method`(1~999,999,999)로 보낸다.
    /// 격자, 해시, 특징값 계산이나 아래 기준을 바꾸면 `methods`에 새 열쇠와 다음 번호를 더한다. 열쇠가 표에 없으면 시험이 실패한다.
    /// `judge`의 식이나 견주는 순서만 바꿔 기준값의 글자가 그대로일 때도 `scanKeyVersion`의 이름(`copy`)을 올려 새 열쇠와 번호를 더한다. 시험은 이것을 잡지 못한다.
    /// 앱이 새 번호로 모두 다시 올린 뒤(`CopyUploader.uploadedMethod`) 읽는 쪽의 `min_method`를 올린다. 그 전에는 옛 번호의 짝도 함께 보인다.
    static let methods: [String: Int] = [
        "copy|gray-grid16-1|grad8x8-112|vision-featureprint-r2-1|h6-c0.99-d1.5-f0.3-k8.0-a0.03|th2-tc0.998-s0.9-n32-p256|w1800-m10": 1,
    ]

    /// 이 기준의 열쇠. 방법 이름과 모든 기준값이 들어 있다.
    var methodKey: String { "\(scanKeyVersion)|w\(Int(window))-m\(maxGroupSize)" }

    /// 표에 있는 기준의 번호. 시험에서 바꿔 본 기준처럼 표에 없으면 nil이고, 그 짝은 서버에 보내지 않는다.
    var method: Int? { Self.methods[methodKey] }

    /// 장부의 `scannedStep` 버전. 견주는 기준과 격자, 해시, 특징값 계산이 바뀌면 모든 사진을 다시 견준다.
    var scanKeyVersion: String {
        "copy|\(CopySignatureAnalyzer.version)|\(CopyHash.method)|\(FeaturePrintAnalyzer.version)|\(scanKey)"
    }
}

/// 사본 한 짝. 서버(`POST /copy-pairs`, `photo_a < photo_b`)에 그대로 보낸다.
struct CopyPair: Hashable, Sendable {
    let photoA: Photo.ID
    let photoB: Photo.ID
    /// 1 - 격자 상관(0~0.01). 작을수록 같다. 돌린 쌍도 같은 잣대라 특징값 거리가 아니다.
    let distance: Double
    /// 찾은 방법과 기준의 번호(`CopyRule.method`).
    let method: Int

    init(_ first: Photo.ID, _ second: Photo.ID, distance: Double, method: Int) {
        photoA = min(first, second)
        photoB = max(first, second)
        self.distance = distance
        self.method = method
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

/// 날짜가 달라진 같은 사진을 찾는다. 장부의 격자와 특징값만 읽고 사진은 읽지 않는다. 올리기는 `CopyUploader`가 한다.
///
/// 1. 짝이 될 수 있는 사진(휴지통 밖의 사진, 라이브 포토, 필름 스캔. RAW 짝은 표지만) 중 아직 견주지 않은 것만 견준다.
///    사진마다 찾은 짝을 장부에 `scannedStep`으로 적어서 사진이 조금 늘면 늘어난 것만 다른 모든 사진과 견준다.
///    견줄 상대에는 휴지통 사진처럼 지금 목록에 없는 사진도 넣는다. 되살리면 다시 견주지 않아도 짝이 있다.
/// 2. 해시 조각이 하나라도 같은 사진만 꺼내(`CopyHash.pieces`) 격자로 판정하고(`CopyRule.judge`),
///    돌리지 않은 쌍은 특징값 거리로 다시 본다. 특징값(장마다 3KB)은 남은 쌍의 사진만, 256장씩 나눠 읽는다.
///    한 사진의 짝은 특징값까지 본 뒤 `maxMatchesPerPhoto`개까지 남긴다. 넘쳐서 자른 사진은 남긴 짝이 짝이 될 수 없게 되면(휴지통)
///    짝이 될 수 있는 사진하고만 다시 견준다. 똑같은 사진이 33장을 넘어도 앞의 묶음을 정리하면 뒤의 사진이 묶음에 든다.
/// 3. 짝을 낼 때 날짜가 30분 안인 쌍, 같은 비슷한 사진 묶음에 든 쌍, 지금 짝이 될 수 없는 사진은 뺀다.
///    모두가 서로 짝인 사진끼리만 묶고(한 사진은 한 묶음, 10장까지) 묶음 안의 모든 쌍을 낸다.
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
    /// 표에 없는 기준(`CopyRule.method`가 nil)이면 짝을 찾기만 하고 빈 목록을 준다. 서버가 그 짝을 받지 않는다.
    func pairs() async -> [CopyPair]? {
        guard let library = try? await library(), !Task.isCancelled else { return nil }
        let photos = Self.pairable(library)
        guard await scan(photos.keys) else { return nil }
        let scanned = await ledger.results(step: Self.scannedStep, version: rule.scanKeyVersion)
        return Self.pairs(matches: Self.matches(in: scanned), photos: photos, members: library.members, rule: rule)
    }

    /// 짝이 될 수 있는 사진. 휴지통 밖의 사진, 라이브 포토, 필름 스캔이고 RAW 짝은 표지만이다. 동영상과 스크린샷은 뺀다.
    static func pairable(_ library: SimilarLibrary) -> [Photo.ID: Photo] {
        Dictionary(
            uniqueKeysWithValues: library.photos.filter { $0.deletedAt == nil }.bundleGroups.map { $0[0] }
                .filter { [.photo, .live, .filmScan].contains($0.kind) }.map { ($0.id, $0) }
        )
    }

    /// 짝이 될 수 있는 사진 중 아직 견주지 않은 것과, 자른 짝이 짝이 될 수 없게 된 것을 견주고 장부에 적는다. 취소되면 적지 않고 false다.
    func scan<Ids: Sequence>(_ pairable: Ids) async -> Bool where Ids.Element == Photo.ID {
        let pairable = Set(pairable)
        let printed = await ledger.done(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        let records = await ledger.results(step: Self.scannedStep, version: rule.scanKeyVersion)
        let scanned = Set(records.keys)
        // 견줄 상대는 견준 적이 있는 사진(휴지통에 간 것도)과 이번에 견줄 사진이다. 동영상과 스크린샷은 견준 적이 없어 들지 않는다.
        let fresh = pairable.filter { printed.contains($0) && !scanned.contains($0) }.sorted()
        // 짝을 잘라 적은 사진 중 남긴 짝이 휴지통에 갔거나 없어진 것. 그대로 두면 잘려 나간 사진과 다시 견주지 않는다.
        let stale = records.filter { id, data in
            pairable.contains(id) && Self.isTruncated(data) && Self.decode(data).contains { !pairable.contains($0.0) }
        }.keys.sorted()
        guard !fresh.isEmpty || !stale.isEmpty else { return true }
        let ids = scanned.union(fresh)
        let signatures = await ledger.results(step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version, of: Array(ids))
            .compactMapValues(CopySignature.init)
        // 격자가 없거나 망가진 사진은 견주지 않고 적지도 않는다. 다시 계산하면 그때 견준다.
        var rows: [(photoId: Photo.ID, result: Data)] = []
        let ready = fresh.filter { signatures[$0] != nil }
        guard let found = await compare(ready, signatures) else { return false }
        rows += found
        // 다시 견줄 때는 짝이 될 수 있는 사진하고만 견준다. 휴지통 사진을 넣으면 같은 사진을 다시 남긴다.
        let restaged = stale.filter { signatures[$0] != nil }
        guard let again = await compare(restaged, signatures.filter { pairable.contains($0.key) }) else { return false }
        rows += again
        do {
            try await ledger.record(rows, step: Self.scannedStep, version: rule.scanKeyVersion)
        } catch {
            // 다음에 다시 견준다. 사진은 그대로다.
        }
        return true
    }

    /// 특징값을 읽는 단위. 똑같은 사진이 아주 많을 때 한 번에 쥐는 후보가 `maxCandidatesPerPhoto` × 이만큼을 넘지 않는다.
    static let chunk = 256

    /// `fresh`의 사진마다 `signatures`의 다른 사진과 견줘 장부에 적을 값을 만든다. 취소되면 nil이다.
    private func compare(_ fresh: [Photo.ID], _ signatures: [Photo.ID: CopySignature]) async -> [(photoId: Photo.ID, result: Data)]? {
        guard !fresh.isEmpty else { return [] }
        var index = Index(signatures, fresh: fresh, rule: rule)
        var rows: [(photoId: Photo.ID, result: Data)] = []
        for start in stride(from: 0, to: fresh.count, by: Self.chunk) {
            let part = fresh[start..<min(start + Self.chunk, fresh.count)]
            var found: [Photo.ID: [Candidate]] = [:]
            var truncated: Set<Photo.ID> = []
            for id in part {
                let (kept, cut) = index.candidates(of: id)
                found[id] = kept
                if cut { truncated.insert(id) }
            }
            guard !Task.isCancelled else { return nil }
            // 돌리지 않은 쌍만 특징값을 본다. 남은 쌍의 사진만 읽어 메모리를 적게 쓴다.
            let upright = found.values.joined().filter(\.judgement.needsFeature)
            let vectors = await ledger.results(
                step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version,
                of: Array(Set(upright.flatMap { [$0.fresh, $0.other] }))
            ).compactMapValues(FeaturePrintAnalyzer.decode)
            for id in part {
                // 상관이 높은 것부터 특징값을 보고 짝이 다 차면 멈춘다. 똑같은 사진이 많아도 특징값 거리를 한 사진에 32번쯤만 잰다.
                // 보지 않고 남은 후보가 있으면 자른 것으로 적는다. 그 후보가 특징값에서 떨어졌을지 모르지만 다시 견줄 때 볼 뿐이다.
                var matches: [Candidate] = []
                let ordered = Self.strongestFirst(found[id] ?? [])
                for candidate in ordered {
                    guard matches.count < rule.maxMatchesPerPhoto else {
                        truncated.insert(id)
                        break
                    }
                    if candidate.judgement.needsFeature {
                        guard let a = vectors[candidate.fresh], let b = vectors[candidate.other],
                              FeaturePrintAnalyzer.distance(a, b) <= rule.maxFeatureDistance else { continue }
                    }
                    matches.append(candidate)
                }
                let sorted = matches.sorted { $0.other < $1.other }.map { ($0.other, 1 - $0.judgement.correlation) }
                rows.append((id, Self.encode(sorted, truncated: truncated.contains(id))))
            }
        }
        guard !Task.isCancelled else { return nil }
        return rows
    }

    /// 상관이 높은 것부터, 같으면 id가 작은 것부터.
    static func strongestFirst(_ candidates: [Candidate]) -> [Candidate] {
        candidates.sorted { ($0.judgement.correlation, $1.other) > ($1.judgement.correlation, $0.other) }
    }

    /// 격자로 통과한 쌍. 돌리지 않은 쌍의 특징값은 아직 보지 않았다.
    struct Candidate: Equatable, Sendable {
        /// 이번에 견준 사진.
        let fresh: Photo.ID
        let other: Photo.ID
        let judgement: CopyRule.Judgement
    }

    /// `fresh`의 사진마다 `signatures`의 다른 사진과 견준 격자 후보. 시험과 맥 도구가 본다.
    static func candidates(_ signatures: [Photo.ID: CopySignature], fresh: [Photo.ID], rule: CopyRule) -> [Candidate] {
        var index = Index(signatures, fresh: fresh, rule: rule)
        return fresh.flatMap { index.candidates(of: $0).kept }
    }

    /// 해시 조각 색인. `fresh`에 없는 사진(이미 견준 것)과 `fresh`에서 앞선 사진만 보니 한 쌍은 한 번만 본다.
    /// 해시를 7조각으로 나눠 조각마다 같은 값의 사진을 모아 두고, 네 방향으로 돌린 해시의 조각 하나라도 같은 사진만 꺼내 본다(`CopyHash.pieces`).
    /// 모든 쌍을 세면 1만 6천 장에 2억 번이 넘는다. 한 사진의 후보는 `maxCandidatesPerPhoto`개까지 상관이 높은 것만 남긴다.
    struct Index {
        private let rule: CopyRule
        private let signatures: [Photo.ID: CopySignature]
        private let rankOf: [Photo.ID: Int]
        private let entries: [(id: Photo.ID, signature: CopySignature, hash: CopyHash, aspect: Double, rank: Int)]
        private var buckets = Array(repeating: [UInt16: [Int]](), count: 7)
        private var seen: [Int]

        init(_ signatures: [Photo.ID: CopySignature], fresh: [Photo.ID], rule: CopyRule) {
            self.rule = rule
            self.signatures = signatures
            let rankOf = Dictionary(uniqueKeysWithValues: fresh.enumerated().map { ($0.element, $0.offset) })
            self.rankOf = rankOf
            entries = signatures.filter { $0.value.contrast >= rule.minContrast }.sorted { $0.key < $1.key }
                .map { (id: $0.key, signature: $0.value, hash: $0.value.hash, aspect: $0.value.logAspect, rank: rankOf[$0.key] ?? -1) }
            for (index, entry) in entries.enumerated() {
                for (piece, value) in entry.hash.pieces.enumerated() { buckets[piece][value, default: []].append(index) }
            }
            seen = Array(repeating: -1, count: entries.count)
        }

        /// `id`(`fresh`의 사진)의 후보와, `maxCandidatesPerPhoto`를 넘어 자른 것이 있는지.
        mutating func candidates(of id: Photo.ID) -> (kept: [Candidate], truncated: Bool) {
            guard let rank = rankOf[id], let signature = signatures[id], signature.contrast >= rule.minContrast else { return ([], false) }
            let query = CopyRule.Query(signature)
            var kept: [Candidate] = []
            for hash in query.hashes {
                for (piece, value) in hash.pieces.enumerated() {
                    for index in buckets[piece][value] ?? [] where seen[index] != rank {
                        seen[index] = rank
                        let entry = entries[index]
                        guard entry.rank < rank, entry.id != id, rule.mightMatch(query, hash: entry.hash, logAspect: entry.aspect),
                              let judgement = rule.judge(signature, entry.signature) else { continue }
                        kept.append(Candidate(fresh: id, other: entry.id, judgement: judgement))
                    }
                }
            }
            guard kept.count > rule.maxCandidatesPerPhoto else { return (kept, false) }
            return (Array(CopyFinder.strongestFirst(kept).prefix(rule.maxCandidatesPerPhoto)), true)
        }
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

    /// 찾은 짝에서 낼 짝을 고른다. 가까운 짝부터 보면서 모두가 서로 짝인 사진끼리만 묶고(한 사진은 한 묶음, 10장까지)
    /// 묶음 안의 모든 쌍을 낸다. 모두가 서로 짝이라 낸 짝은 모두 직접 견줘 통과한 것이다. 가운데 사진을 휴지통에 넣어도 나머지가 이어져 있다.
    /// a~b, b~c로 이어 붙이지 않는 까닭: 연사 두 장이 사본 하나를 거쳐 한 묶음이 된다. 같은 입력이면 늘 같은 결과다.
    static func pairs(matches: [Pair: Double], photos: [Photo.ID: Photo], members: [SimilarMember], rule: CopyRule) -> [CopyPair] {
        guard let method = rule.method else { return [] }
        var groupsOf: [Photo.ID: Set<String>] = [:]
        for member in members { groupsOf[member.photoId, default: []].insert(member.groupId) }
        let allowed = matches.filter { pair, _ in
            guard let a = photos[pair.a], let b = photos[pair.b] else { return false }
            guard abs(a.takenAt.timeIntervalSince(b.takenAt)) > rule.window else { return false }
            return groupsOf[pair.a, default: []].isDisjoint(with: groupsOf[pair.b, default: []])
        }
        let edges = allowed.sorted { ($0.value, $0.key.a, $0.key.b) < ($1.value, $1.key.a, $1.key.b) }

        var groupOf: [Photo.ID: Int] = [:]
        var groups: [[Photo.ID]] = []
        for (pair, _) in edges {
            let left = groupOf[pair.a], right = groupOf[pair.b]
            if let left, left == right { continue }
            let first = left.map { groups[$0] } ?? [pair.a]
            let second = right.map { groups[$0] } ?? [pair.b]
            guard first.count + second.count <= rule.maxGroupSize,
                  first.allSatisfy({ x in second.allSatisfy { allowed[Pair(x, $0)] != nil } }) else { continue }
            let index = left ?? right ?? groups.count
            if index == groups.count { groups.append([]) }
            if let left, let right, left != right { groups[right] = [] }
            groups[index] = first + second
            for id in groups[index] { groupOf[id] = index }
        }
        var result: [CopyPair] = []
        for group in groups where group.count > 1 {
            for (offset, a) in group.enumerated() {
                for b in group[(offset + 1)...] {
                    let pair = Pair(a, b)
                    result.append(CopyPair(pair.a, pair.b, distance: allowed[pair]!, method: method))
                }
            }
        }
        return result.sorted { ($0.photoA, $0.photoB) < ($1.photoA, $1.photoB) }
    }

    /// 짝마다 한 줄 `id\t거리`. 거리는 소수 여섯 자리까지. 짝을 잘라 적었으면 끝에 `+` 한 줄을 둔다.
    static func encode(_ matches: [(Photo.ID, Double)], truncated: Bool = false) -> Data {
        let lines = matches.map { "\($0.0)\t\(String(format: "%.6f", $0.1))" } + (truncated ? [truncatedMark] : [])
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static let truncatedMark = "+"

    /// 짝을 잘라 적은 기록인지.
    static func isTruncated(_ data: Data) -> Bool {
        String(decoding: data, as: UTF8.self).split(separator: "\n").last == Substring(truncatedMark)
    }

    static func decode(_ data: Data) -> [(Photo.ID, Double)] {
        String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 2, let distance = Double(parts[1]) else { return nil }
            return (String(parts[0]), distance)
        }
    }
}
