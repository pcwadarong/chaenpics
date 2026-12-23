import Accelerate
import Foundation

/// 이름 없는 얼굴을 벡터의 코사인 거리로 묶는다.
///
/// 같은 묶음의 어느 두 얼굴도 `maxDistance`보다 멀지 않다(complete linkage). a~b, b~c가 가까워도 a와 c가 멀면 한 묶음이 아니다.
/// 이어서 묶으면(single linkage) 닮은 사람을 거쳐 다른 사람까지 한 묶음이 되고, 그 묶음에 이름을 붙이면 여러 장에 틀린 이름이 붙는다.
enum FaceClusterer {
    /// 임시 값(코사인 유사도 0.5 이상). InsightFace w600k_mbf(`FaceEmbeddingAnalyzer`)에 맞춘 어림이고, 소유자의 사진으로 재지 않았다.
    /// 이 모델은 다른 사람끼리 유사도가 대개 0.3 아래이고(InsightFace가 1:1 확인에 쓰는 기준이 0.3 안팎), 같은 사람은 잘 찍힌 얼굴이면 0.5를 넘는다.
    /// 틀리게 묶으면 여러 장에 틀린 이름이 붙고 놓치면 이름을 한 번 더 붙이면 돼서, 확인용 기준보다 한참 보수적으로 둔다.
    /// 512px 썸네일의 작은 얼굴은 유사도가 낮아 놓치는 쪽으로 기운다. 17-T1에서 실제 사진 쌍으로 정한다.
    static let maxDistance = 0.5

    /// 묶음마다 얼굴은 id 순, 묶음은 첫 얼굴의 id 순이다. 입력 순서와 상관없이 같은 답이 나온다.
    /// 벡터가 없거나 비었거나 길이가 0이거나 NaN이 있는 얼굴은 누구와 같은지 모르니 혼자 한 묶음이다. 길이가 다른 벡터(다른 모델)끼리는 묶지 않는다.
    static func clusters(_ faces: [Face], maxDistance: Double = maxDistance) -> [[Face]] {
        let sorted = faces.sorted { $0.id < $1.id }
        var clusters: [[Face]] = []
        var comparable: [Int: [(face: Face, unit: [Double])]] = [:]
        for face in sorted {
            if let unit = face.embedding.flatMap(unitVector) {
                comparable[unit.count, default: []].append((face, unit))
            } else {
                clusters.append([face])
            }
        }
        for group in comparable.values {
            // 기준값 안으로 이어지지 않는 얼굴끼리는 어느 방법으로도 한 묶음이 되지 않는다. 이어진 덩어리마다 따로 묶어
            // 거리표를 얼굴 전체의 제곱이 아니라 덩어리의 제곱만큼만 쓴다. 덩어리 안의 묶음은 전체를 한 번에 묶은 것과 같다.
            for part in connectedParts(group.map(\.unit), maxDistance: maxDistance) {
                let labels = completeLinkage(part.map { group[$0].unit }, maxDistance: maxDistance)
                clusters += Dictionary(grouping: part.indices, by: { labels[$0] }).values.map { $0.sorted().map { group[part[$0]].face } }
            }
        }
        return clusters.sorted { $0[0].id < $1[0].id }
    }

    /// 길이 1로 줄인 벡터. 코사인 거리가 `1 - 내적`이 된다.
    private static func unitVector(_ vector: [Double]) -> [Double]? {
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        return vector.map { $0 / norm }
    }

    /// 거리가 기준값 이하인 쌍으로 이어지는 점들의 덩어리. 덩어리마다 점 번호는 오름차순이다.
    ///
    /// 쌍의 거리는 행렬 곱(vDSP)으로 몇백 줄씩 구하고 저장하지 않는다. 얼굴 2만 개여도 한 번에 쓰는 메모리는 수십 MB다.
    /// 32비트로 계산해 끝자리가 조금 달라서 기준값에 여유를 둔다. 덩어리가 조금 커질 뿐 묶음은 64비트로 다시 재서 정한다.
    private static func connectedParts(_ points: [[Double]], maxDistance: Double) -> [[Int]] {
        let count = points.count
        guard count > 1, let dimension = points.first?.count, dimension > 0 else { return (0..<count).map { [$0] } }
        var parent = Array(0..<count)
        func root(_ point: Int) -> Int {
            var point = point
            while parent[point] != point {
                parent[point] = parent[parent[point]]
                point = parent[point]
            }
            return point
        }
        let rows = points.flatMap { $0.map(Float.init) }
        var columns = [Float](repeating: 0, count: rows.count)
        vDSP_mtrans(rows, 1, &columns, 1, vDSP_Length(dimension), vDSP_Length(count))
        let minDot = Float(1 - maxDistance) - 1e-4
        let block = 256
        var products = [Float](repeating: 0, count: block * count)
        for start in stride(from: 0, to: count, by: block) {
            let height = min(block, count - start)
            rows.withUnsafeBufferPointer { rows in
                vDSP_mmul(
                    rows.baseAddress! + start * dimension, 1, columns, 1, &products, 1,
                    vDSP_Length(height), vDSP_Length(count), vDSP_Length(dimension)
                )
            }
            for row in 0..<height {
                let i = start + row
                for j in (i + 1)..<count where products[row * count + j] >= minDot {
                    let (a, b) = (root(i), root(j))
                    if a != b { parent[max(a, b)] = min(a, b) }
                }
            }
        }
        return Dictionary(grouping: 0..<count, by: root).values.map { $0.sorted() }
    }

    /// 점마다 묶음 번호(그 묶음에서 가장 앞선 점의 번호)를 준다.
    ///
    /// nearest-neighbor chain으로 묶는 순서 전체를 구한 뒤 `maxDistance` 이하로 합친 것만 남긴다.
    /// complete linkage는 두 묶음을 합친 거리가 그 두 묶음을 각각 만들 때 합친 거리보다 작지 않다(트리가 단조). 그래서 기준값 이하로 합친 것의 자식도 모두 기준값 이하라,
    /// 이렇게 잘라도 가장 가까운 묶음부터 합치다 기준값에서 멈춘 것과 같다. 사슬이 합치는 순서는 거리 순이 아니어도 된다.
    /// 시간은 점 수의 제곱이고 거리표도 제곱만큼 메모리를 쓴다. 덩어리(`connectedParts`) 하나에만 쓰니 한 사람의 얼굴 수만큼이다.
    private static func completeLinkage(_ points: [[Double]], maxDistance: Double) -> [Int] {
        let count = points.count
        var distance = [Double](repeating: 0, count: count * count)
        for i in 0..<count {
            for j in (i + 1)..<count {
                let dot = zip(points[i], points[j]).reduce(0) { $0 + $1.0 * $1.1 }
                distance[i * count + j] = 1 - dot
                distance[j * count + i] = 1 - dot
            }
        }

        // 합친 묶음은 앞선 번호의 칸이 이어받는다.
        var isActive = [Bool](repeating: true, count: count)
        var merges: [(kept: Int, removed: Int, distance: Double)] = []
        var chain: [Int] = []
        for _ in 0..<max(count - 1, 0) {
            if chain.isEmpty, let first = isActive.firstIndex(of: true) { chain.append(first) }
            while true {
                let last = chain[chain.count - 1]
                let previous = chain.count > 1 ? chain[chain.count - 2] : nil
                // 거리가 같으면 사슬의 바로 앞 점, 그다음 번호가 앞선 점을 고른다. 같은 입력이면 늘 같은 순서로 합친다.
                var nearest = previous ?? -1
                var nearestDistance = previous.map { distance[last * count + $0] } ?? .infinity
                for other in 0..<count where isActive[other] && other != last {
                    let value = distance[last * count + other]
                    if value < nearestDistance { (nearest, nearestDistance) = (other, value) }
                }
                if nearest == previous {
                    chain.removeLast(2)
                    let (kept, removed) = (min(last, nearest), max(last, nearest))
                    merges.append((kept, removed, nearestDistance))
                    isActive[removed] = false
                    for other in 0..<count where isActive[other] && other != kept {
                        let merged = max(distance[kept * count + other], distance[removed * count + other])
                        distance[kept * count + other] = merged
                        distance[other * count + kept] = merged
                    }
                    break
                }
                chain.append(nearest)
            }
        }

        var label = Array(0..<count)
        func root(_ point: Int) -> Int {
            var point = point
            while label[point] != point { point = label[point] }
            return point
        }
        for merge in merges where merge.distance <= maxDistance {
            let (a, b) = (root(merge.kept), root(merge.removed))
            label[max(a, b)] = min(a, b)
        }
        return (0..<count).map(root)
    }
}
