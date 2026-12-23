#if DEBUG
import Foundation

/// 기준값 실험실(#17 T1). 사진 앱의 사진으로 거리를 재고, 사람이 "같다 / 다르다"를 눌러 기준값을 정한다.
/// Debug와 Local 빌드에만 들어간다. Release에 들어가면 `scripts/check-local-only.sh`가 빌드를 멈춘다.
/// 사진과 답은 폰 밖으로 나가지 않는다. 답에는 사진 앱 id와 거리만 남고, 결과 표에는 id가 없다.

/// 무엇의 기준값을 재는지.
enum ThresholdLabKind: String, CaseIterable, Hashable, Sendable {
    /// 비슷한 사진. 특징값 거리(`FeaturePrintAnalyzer.distance`).
    case similar
    /// 얼굴. 벡터의 코사인 거리(`FaceClusterer`).
    case face

    var title: String {
        switch self {
        case .similar: "비슷한 사진"
        case .face: "얼굴"
        }
    }

    /// 거리를 나눌 칸. 지금 기준값이 가운데쯤 오고, 그 위로 "다르다"가 나올 만큼 넉넉하게 잡는다.
    var bins: ThresholdLab.Bins {
        switch self {
        // 지금 기준값 0.2 / 0.3 / 0.38. 실제 사진 30쌍에서 0.50 아래는 모두 같다였고 다르다 경계는 아직 모른다(`SimilarSettings.Level.threshold`).
        case .similar: ThresholdLab.Bins(width: 0.05, count: 10)
        // 지금 기준값 0.55. 코사인 거리는 0에서 2까지지만 1을 넘는 쌍은 볼 것도 없이 다르다.
        case .face: ThresholdLab.Bins(width: 0.1, count: 10)
        }
    }

    /// 앱에 지금 들어 있는 기준값. 결과와 나란히 본다.
    var currentThresholds: String {
        switch self {
        case .similar:
            SimilarSettings.Level.allCases.map { "\($0.title) \(ThresholdLab.decimal($0.threshold))" }.joined(separator: " / ")
        case .face:
            ThresholdLab.decimal(FaceClusterer.maxDistance)
        }
    }

    /// 답을 가르는 계산 버전. 계산이 바뀌면 거리의 크기가 달라져 전의 답과 섞지 않는다.
    var version: String {
        switch self {
        case .similar: FeaturePrintAnalyzer.version
        case .face: FaceEmbeddingAnalyzer.version(model: CoreMLFaceEmbeddingModel.modelName)
        }
    }
}

/// 거리를 잴 하나. 비슷한 사진은 사진 한 장, 얼굴은 사진 안의 얼굴 하나다.
struct ThresholdLabItem: Hashable, Comparable, Sendable {
    /// 사진 앱 id(`PHAsset.localIdentifier`).
    let assetId: String
    /// 얼굴의 순번(`FaceDetectAnalyzer.boxes`의 순서). 사진이면 nil이다.
    var face: Int?

    static func < (a: Self, b: Self) -> Bool {
        (a.assetId, a.face ?? -1) < (b.assetId, b.face ?? -1)
    }
}

/// 거리를 잰 두 개. `a`가 늘 `b`보다 앞이라 같은 쌍은 같은 값이다.
struct ThresholdLabPair: Hashable, Sendable {
    let a: ThresholdLabItem
    let b: ThresholdLabItem
    let distance: Double

    init(_ first: ThresholdLabItem, _ second: ThresholdLabItem, distance: Double) {
        (a, b) = first < second ? (first, second) : (second, first)
        self.distance = distance
    }

    var key: Key { Key(a: a, b: b) }

    struct Key: Hashable, Sendable {
        let a: ThresholdLabItem
        let b: ThresholdLabItem
    }
}

/// 사람이 고른 답 하나.
struct ThresholdLabAnswer: Hashable, Sendable {
    let pair: ThresholdLabPair
    /// 같은 사진(또는 같은 사람)이라고 답했다.
    let same: Bool
}

enum ThresholdLab {
    /// 거리 0부터 `width`씩 `count`칸.
    struct Bins: Hashable, Sendable {
        let width: Double
        let count: Int

        var upper: Double { width * Double(count) }

        /// 그 거리가 들어가는 칸. 칸의 아래 끝은 그 칸에, 위 끝은 다음 칸에 든다. 범위 밖이면 nil이다.
        func index(of distance: Double) -> Int? {
            guard distance.isFinite, distance >= 0 else { return nil }
            // 0.15 / 0.05가 2.9999…가 되어 아래 칸으로 가지 않게 아주 조금 더한다.
            let index = Int((distance / width + 1e-9).rounded(.down))
            return index < count ? index : nil
        }

        func range(of index: Int) -> (lower: Double, upper: Double) {
            (width * Double(index), width * Double(index + 1))
        }
    }

    /// 한 칸에서 보여줄 쌍의 수.
    static let pairsPerBin = 5

    /// 칸마다 `perBin`쌍까지 고른다. 이미 답한 쌍은 건너뛴다.
    ///
    /// 칸 안에서는 가까운 순으로 늘어놓고 고르게 띄어 골라 칸의 아래 끝과 위 끝이 모두 나오게 한다.
    /// 보여주는 순서는 칸을 돌아가며 하나씩이다. 가까운 쌍부터 보여주면 "같다"를 이어 누르다 먼 쌍도 같다고 누르기 쉽다.
    /// 같은 입력이면 늘 같은 순서다.
    static func sample(
        _ pairs: [ThresholdLabPair], bins: Bins, perBin: Int = pairsPerBin, answered: Set<ThresholdLabPair.Key> = []
    ) -> [ThresholdLabPair] {
        var byBin = [[ThresholdLabPair]](repeating: [], count: bins.count)
        var seen = Set<ThresholdLabPair.Key>()
        for pair in pairs where !answered.contains(pair.key) && pair.a != pair.b {
            guard let index = bins.index(of: pair.distance), seen.insert(pair.key).inserted else { continue }
            byBin[index].append(pair)
        }
        let picked = byBin.map { bin -> [ThresholdLabPair] in
            let sorted = bin.sorted { ($0.distance, $0.a, $0.b) < ($1.distance, $1.a, $1.b) }
            guard sorted.count > perBin else { return sorted }
            guard perBin > 1 else { return Array(sorted.prefix(perBin)) }
            return (0..<perBin).map { sorted[$0 * (sorted.count - 1) / (perBin - 1)] }
        }
        return (0..<perBin).flatMap { round in picked.compactMap { round < $0.count ? $0[round] : nil } }
    }

    /// 비슷한 사진의 쌍. 앱이 묶을 때처럼(`SimilarPhotoFinder.groups`) 찍은 시각이 `window` 안인 두 장만 견준다.
    /// 앱이 견주지 않는 쌍으로 기준값을 정하면 실제로 만나는 쌍과 섞이는 정도가 달라진다. `upper` 이상은 버린다.
    static func similarPairs(
        _ photos: [(item: ThresholdLabItem, takenAt: Date, vector: [Float])], window: TimeInterval = SimilarRule(threshold: 0).window,
        upper: Double
    ) -> [ThresholdLabPair] {
        let sorted = photos.sorted { ($0.takenAt, $0.item) < ($1.takenAt, $1.item) }
        var pairs: [ThresholdLabPair] = []
        for a in sorted.indices {
            for b in sorted.indices.dropFirst(a + 1) {
                guard sorted[b].takenAt.timeIntervalSince(sorted[a].takenAt) <= window else { break }
                let distance = FeaturePrintAnalyzer.distance(sorted[a].vector, sorted[b].vector)
                if distance < upper { pairs.append(ThresholdLabPair(sorted[a].item, sorted[b].item, distance: distance)) }
            }
        }
        return pairs
    }

    /// 얼굴의 쌍. 코사인 거리(1 − 길이 1로 맞춘 두 벡터의 내적)다. `FaceClusterer`와 같다.
    /// 같은 사진 속 두 얼굴은 거의 늘 다른 사람이라 답할 거리가 못 되어 뺀다. 벡터가 비었거나 길이가 다르면 견주지 않는다.
    static func facePairs(_ faces: [(item: ThresholdLabItem, vector: [Double])], upper: Double) -> [ThresholdLabPair] {
        let units = faces.compactMap { face -> (item: ThresholdLabItem, unit: [Double])? in
            let norm = face.vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
            guard norm > 0, norm.isFinite else { return nil }
            return (face.item, face.vector.map { $0 / norm })
        }
        var pairs: [ThresholdLabPair] = []
        for a in units.indices {
            for b in units.indices.dropFirst(a + 1)
            where units[a].item.assetId != units[b].item.assetId && units[a].unit.count == units[b].unit.count {
                let distance = 1 - zip(units[a].unit, units[b].unit).reduce(0) { $0 + $1.0 * $1.1 }
                if distance < upper { pairs.append(ThresholdLabPair(units[a].item, units[b].item, distance: max(distance, 0))) }
            }
        }
        return pairs
    }

    /// 칸 하나의 집계.
    struct Row: Hashable, Sendable {
        let lower: Double
        let upper: Double
        let answered: Int
        let same: Int

        /// "같다"의 비율(0~1). 답이 없으면 nil이다.
        var sameRatio: Double? { answered > 0 ? Double(same) / Double(answered) : nil }
    }

    /// 칸마다 답한 쌍과 "같다"의 수. 범위 밖의 답은 세지 않는다.
    static func rows(_ answers: [ThresholdLabAnswer], bins: Bins) -> [Row] {
        var answered = [Int](repeating: 0, count: bins.count)
        var same = [Int](repeating: 0, count: bins.count)
        for answer in answers {
            guard let index = bins.index(of: answer.pair.distance) else { continue }
            answered[index] += 1
            if answer.same { same[index] += 1 }
        }
        return (0..<bins.count).map { index in
            let range = bins.range(of: index)
            return Row(lower: range.lower, upper: range.upper, answered: answered[index], same: same[index])
        }
    }

    /// 추천 기준값과 그 근거.
    struct Recommendation: Hashable, Sendable {
        /// 이 거리 이하는 답한 쌍이 모두 "같다"였다. 앱은 거리가 기준값 이하면 묶는다.
        let threshold: Double
        /// 기준값 이하인 답의 수. 모두 "같다"다.
        let sameBelow: Int
        /// "다르다"를 처음 만난 거리. 아직 없으면 nil이다.
        let firstDifferent: Double?
    }

    /// "다르다"를 처음 만난 거리 바로 아래, 그보다 가까운 "같다" 중 가장 먼 거리를 추천한다.
    ///
    /// 틀리게 묶으면 정리할 때 다른 사진이 휴지통으로 가거나 여러 장에 틀린 이름이 붙고, 놓치면 한 번 더 손으로 하면 된다.
    /// 그래서 "같다"가 많은 칸이 더 멀리 있어도 그 사이에 "다르다"가 하나라도 있으면 거기서 멈춘다.
    /// 그 아래에 "같다"가 없으면 추천하지 않는다(nil). 소수 셋째 자리에서 내려, 올림으로 "다르다" 쪽에 닿지 않게 한다.
    static func recommendation(_ answers: [ThresholdLabAnswer]) -> Recommendation? {
        let firstDifferent = answers.filter { !$0.same }.map(\.pair.distance).min()
        let sameBelow = answers.filter { $0.same && $0.pair.distance < (firstDifferent ?? .infinity) }
        guard let farthest = sameBelow.map(\.pair.distance).max() else { return nil }
        return Recommendation(
            threshold: (farthest * 1000).rounded(.down) / 1000, sameBelow: sameBelow.count, firstDifferent: firstDifferent
        )
    }

    /// 복사할 결과. 숫자만 있고 사진 id는 없다. 소유자가 PR 본문과 기준값 근거에 그대로 붙인다.
    static func report(kind: ThresholdLabKind, answers: [ThresholdLabAnswer]) -> String {
        var lines = ["기준값 실험실 · \(kind.title) (\(kind.version))", "거리 | 답한 쌍 | 같다 | 비율"]
        for row in rows(answers, bins: kind.bins) {
            lines.append("\(rangeText(row)) | \(row.answered) | \(row.same) | \(ratioText(row.sameRatio))")
        }
        lines.append(recommendationText(recommendation(answers), total: answers.count))
        lines.append("지금 기준값: \(kind.currentThresholds)")
        return lines.joined(separator: "\n")
    }

    static func recommendationText(_ recommendation: Recommendation?, total: Int) -> String {
        guard let recommendation else {
            return total == 0 ? "추천 기준값: 아직 답이 없어요" : "추천 기준값: 없음(가장 가까운 쌍부터 다르다고 답했어요)"
        }
        let threshold = decimal(recommendation.threshold, digits: 3)
        let difference = recommendation.firstDifferent.map { "처음 다르다 \(decimal($0, digits: 3))" } ?? "다르다는 아직 없음"
        return "추천 기준값: \(threshold) (쌍 \(total.countText)개 중 거리 \(threshold) 이하 \(recommendation.sameBelow.countText)쌍은 전부 같음, \(difference))"
    }

    static func rangeText(_ row: Row) -> String {
        "\(decimal(row.lower, digits: 2))~\(decimal(row.upper, digits: 2))"
    }

    static func ratioText(_ ratio: Double?) -> String {
        ratio.map { "\(Int(($0 * 100).rounded()))%" } ?? "-"
    }

    /// 기기의 지역 설정과 상관없이 점으로 쓴다(복사한 결과를 그대로 코드에 옮긴다).
    static func decimal(_ value: Double, digits: Int? = nil) -> String {
        if let digits { return String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value) }
        return "\(value)"
    }
}
#endif
