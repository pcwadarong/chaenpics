import Foundation

/// 묶을 때 쓰는 값. 기준값은 설정에서 고르고(`SimilarSettings`), 나머지는 정해 둔다.
struct SimilarRule: Hashable, Sendable {
    /// 특징값 거리가 이 값 이하인 두 장은 비슷하다.
    var threshold: Double
    /// 찍은 시각이 이만큼(초) 안에 있는 두 장만 견준다. 2만 장이 전부 쌍이 되지 않게 먼저 거른다.
    var window: TimeInterval = 30 * 60
    /// 한 묶음의 최대 장 수. a~b, b~c로 이어 묶다가 이보다 커지면 더 잇지 않아 묶음이 나뉜다.
    var maxGroupSize = 30

    /// 장부에 남기는 이름. 바뀌면 전에 올린 묶음을 모두 다시 계산한다.
    var key: String { "t\(threshold)-w\(Int(window))-m\(maxGroupSize)" }
}

/// 비슷한 사진을 찾을 한 장. 특징값은 `FeaturePrintAnalyzer`가 계산한 것이다.
struct SimilarCandidate: Sendable {
    let id: Photo.ID
    let takenAt: Date
    let vector: [Float]
    /// 남길 한 장을 고를 때 쓴다(가로 × 세로 픽셀).
    let area: Int
    let hasExif: Bool
    /// 흔들림(`SharpnessAnalyzer`). 아직 재지 않았으면 nil이다.
    var sharpness: Double? = nil

    var rank: KeepRank { KeepRank(area: area, hasExif: hasExif, sharpness: sharpness) }
}

/// 특징값 거리로 비슷한 사진을 묶는 순수 함수. 서버와 저장소는 모른다.
enum SimilarPhotoFinder {
    /// 찍은 시각 순으로 이어 보다가 앞 사진과 `window`보다 멀어지면 나눈다. 같은 덩어리의 사진만 서로 견준다.
    /// 견주는 두 장은 늘 같은 덩어리에 있어서, 덩어리 하나를 통째로 다시 계산하면 그 안의 묶음이 모두 정해진다.
    /// 날짜가 아니라 흐른 시간으로 나눠 자정을 넘긴 연사도 한 덩어리고, 기기의 시간대와 상관없다.
    static func sessions(_ photos: [(id: Photo.ID, takenAt: Date)], window: TimeInterval) -> [[Photo.ID]] {
        var sessions: [[Photo.ID]] = []
        var last: Date?
        for photo in photos.sorted(by: { ($0.takenAt, $0.id) < ($1.takenAt, $1.id) }) {
            if let last, photo.takenAt.timeIntervalSince(last) <= window {
                sessions[sessions.count - 1].append(photo.id)
            } else {
                sessions.append([photo.id])
            }
            last = photo.takenAt
        }
        return sessions
    }

    /// 거리가 기준값 이하이고 찍은 시각이 `window` 안인 두 장을 잇는다. 가까운 쌍부터 이어서, 묶음이 `maxGroupSize`를 넘게 되는 쌍은 잇지 않는다.
    /// 두 장 이상인 묶음만 준다. 묶음마다 남길 한 장이 맨 앞이고 나머지는 남길 사진과 가까운 순이다. 같은 입력이면 늘 같은 결과다.
    static func groups(in candidates: [SimilarCandidate], rule: SimilarRule) -> [SimilarUpload.Group] {
        let photos = candidates.sorted { ($0.takenAt, $0.id) < ($1.takenAt, $1.id) }
        var edges: [(distance: Double, a: Int, b: Int)] = []
        for a in photos.indices {
            for b in photos.indices.dropFirst(a + 1) {
                guard photos[b].takenAt.timeIntervalSince(photos[a].takenAt) <= rule.window else { break }
                let distance = FeaturePrintAnalyzer.distance(photos[a].vector, photos[b].vector)
                if distance <= rule.threshold { edges.append((distance, a, b)) }
            }
        }
        edges.sort { ($0.distance, photos[$0.a].id, photos[$0.b].id) < ($1.distance, photos[$1.a].id, photos[$1.b].id) }

        var parent = Array(photos.indices)
        var size = Array(repeating: 1, count: photos.count)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index {
                parent[index] = parent[parent[index]]
                index = parent[index]
            }
            return index
        }
        for edge in edges {
            let a = root(edge.a), b = root(edge.b)
            guard a != b, size[a] + size[b] <= rule.maxGroupSize else { continue }
            parent[b] = a
            size[a] += size[b]
        }

        return Dictionary(grouping: photos.indices, by: root).values
            .filter { $0.count > 1 }
            .map { indices in group(indices.map { photos[$0] }) }
            .sorted { $0.members[0].photoId < $1.members[0].photoId }
    }

    /// 남길 한 장은 `KeepRank`(해상도, 촬영 정보, 흔들림) 순이고 모두 같으면 id 순이다. 정리 화면의 추천 순서와 같다.
    private static func group(_ photos: [SimilarCandidate]) -> SimilarUpload.Group {
        let keep = photos.min { ($0.rank, $0.id) < ($1.rank, $1.id) }!
        let others = photos.filter { $0.id != keep.id }
            .map { (photo: $0, distance: FeaturePrintAnalyzer.distance(keep.vector, $0.vector)) }
            .sorted { ($0.distance, $0.photo.id) < ($1.distance, $1.photo.id) }
        return SimilarUpload.Group(
            members: [SimilarUpload.Member(photoId: keep.id, distance: 0, keep: true)]
                + others.map { SimilarUpload.Member(photoId: $0.photo.id, distance: $0.distance, keep: false) }
        )
    }
}
