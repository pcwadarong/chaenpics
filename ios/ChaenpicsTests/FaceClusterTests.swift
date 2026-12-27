import Foundation
import Testing
@testable import Chaenpics

/// 인물 탭의 "이 얼굴 누구예요?" 묶음. 한 묶음에 이름을 붙이면 묶음의 사진 전부에 같은 태그가 붙어서,
/// 다른 사람이 한 묶음에 들어가면 여러 장에 틀린 이름이 붙는다.
struct UnknownFaceGroupTests {
    /// 목데이터 사진과 태그에 얼굴만 바꿔 넣는다.
    private func people(_ faces: [Face], dismissed: [DismissedSuggestion] = []) throws -> People {
        let library = try MockLibrary.load()
        return People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: faces, dismissed: dismissed
        )
    }

    @Test("벡터가 빈 얼굴이 여러 장에 있을 때, 한 묶음이 되지 않고 얼굴마다 따로 보여야 한다")
    func emptyVectorsStayApart() throws {
        // 모델이 없을 때 폰이 올린 얼굴은 모두 `[]`이다(PR 120). 같은 사람인지 모른다.
        let faces = ["photo-01", "photo-02", "photo-03"].enumerated().map { index, photoId in
            Face(id: "face-\(index)", photoId: photoId, tagId: nil, embedding: [])
        }
        let people = try people(faces)
        #expect(people.unknownFaces.map(\.faceIds).sorted { $0.first! < $1.first! } == [["face-0"], ["face-1"], ["face-2"]])
    }

    @Test("벡터가 없는 얼굴과 빈 얼굴이 섞여 있을 때, 서로도 묶이지 않아야 한다")
    func missingAndEmptyStayApart() throws {
        let people = try people([
            Face(id: "face-0", photoId: "photo-01", tagId: nil, embedding: nil),
            Face(id: "face-1", photoId: "photo-02", tagId: nil, embedding: nil),
            Face(id: "face-2", photoId: "photo-03", tagId: nil, embedding: []),
        ])
        #expect(people.unknownFaces.count == 3 && people.unknownFaces.allSatisfy { $0.faceIds.count == 1 })
    }

    @Test("숨긴 빈 얼굴이 여러 개일 때, 숨긴 목록에서도 얼굴마다 따로 보여야 한다")
    func hiddenEmptyVectorsStayApart() throws {
        let faces = ["photo-01", "photo-02"].enumerated().map { index, photoId in
            Face(id: "face-\(index)", photoId: photoId, tagId: nil, embedding: [])
        }
        let dismissed = faces.map { DismissedSuggestion(kind: .hiddenFace, targetId: $0.id, dismissedAt: .distantPast) }
        let people = try people(faces, dismissed: dismissed)
        #expect(people.unknownFaces.isEmpty && people.hiddenFaces.count == 2)
    }
}

extension UnknownFaceGroupTests {
    @Test("벡터가 조금 다른 같은 사람일 때, 한 묶음이 되고 이름 붙은 얼굴은 끼지 않아야 한다")
    func groupsNearVectorsWithoutNamed() throws {
        let people = try people([
            Face(id: "face-0", photoId: "photo-01", tagId: nil, embedding: [0.2, 0.1, 0.9]),
            Face(id: "face-1", photoId: "photo-02", tagId: nil, embedding: [0.21, 0.1, 0.88]),
            // 벡터가 똑같아도 이미 이름이 있으면 이름 없는 묶음에 들어가지 않는다.
            Face(id: "face-2", photoId: "photo-03", tagId: "tag-mom", embedding: [0.2, 0.1, 0.9]),
            Face(id: "face-3", photoId: "photo-04", tagId: nil, embedding: [0.9, 0.1, 0.0]),
        ])
        #expect(people.unknownFaces.map(\.faceIds) == [["face-0", "face-1"], ["face-3"]])
        #expect(people.unknownFaces[0].photoIds.count == 2)
    }

    @Test("묶인 얼굴에 이름을 붙이거나 숨기거나 되돌릴 때, 다시 묶지 않고 처음 묶음을 나누기만 해야 한다")
    func editsSplitTheFirstClusters() throws {
        var people = try people([
            Face(id: "face-0", photoId: "photo-01", tagId: nil, embedding: [0.2, 0.1, 0.9]),
            Face(id: "face-1", photoId: "photo-02", tagId: nil, embedding: [0.21, 0.1, 0.88]),
            Face(id: "face-2", photoId: "photo-03", tagId: nil, embedding: [0.2, 0.11, 0.9]),
            Face(id: "face-3", photoId: "photo-04", tagId: "tag-mom", embedding: [0.2, 0.1, 0.9]),
        ])
        #expect(people.unknownFaces.map(\.faceIds) == [["face-0", "face-1", "face-2"]])

        people.apply(.faces(["face-0"], "tag-mom"))
        #expect(people.unknownFaces.map(\.faceIds) == [["face-1", "face-2"]])
        people.apply(.hidden(.hiddenFace, ["face-1"], true))
        #expect(people.unknownFaces.map(\.faceIds) == [["face-2"]] && people.hiddenFaces.map(\.faceIds) == [["face-1"]])
        people.apply(.hidden(.hiddenFace, ["face-1"], false))
        #expect(people.unknownFaces.map(\.faceIds) == [["face-1", "face-2"]])
        // 처음에 이름이 있던 얼굴은 묶음이 없어 이름을 떼면 혼자 보인다. 다시 읽으면 묶인다.
        people.apply(.faces(["face-3"], nil))
        #expect(Set(people.unknownFaces.map(\.faceIds)) == [["face-1", "face-2"], ["face-3"]])
    }

    @Test("숨긴 얼굴과 닮은 새 얼굴이 생겼을 때, 새 얼굴은 보이고 숨긴 묶음은 그대로여야 한다")
    func newFaceNearHiddenStaysVisible() throws {
        let faces = [
            Face(id: "face-0", photoId: "photo-01", tagId: nil, embedding: [0.2, 0.1, 0.9]),
            Face(id: "face-1", photoId: "photo-02", tagId: nil, embedding: [0.21, 0.1, 0.88]),
            Face(id: "face-2", photoId: "photo-03", tagId: nil, embedding: [0.2, 0.11, 0.9]),
        ]
        let dismissed = ["face-0", "face-1"].map { DismissedSuggestion(kind: .hiddenFace, targetId: $0, dismissedAt: .distantPast) }
        let people = try people(faces, dismissed: dismissed)
        #expect(people.hiddenFaces.map(\.faceIds) == [["face-0", "face-1"]])
        #expect(people.unknownFaces.map(\.faceIds) == [["face-2"]])
    }
}

extension UnknownFaceGroupTests {
    @Test("숨긴 묶음이 여럿일 때, 사진이 많은 묶음에서 시작해 가까운 묶음끼리 이어지고 나중에 숨긴 것은 뒤에 와야 한다")
    func hiddenClustersChainNearest() throws {
        func face(_ id: String, _ photoId: String, _ degrees: Double) -> Face {
            Face(id: id, photoId: photoId, tagId: nil, embedding: [cos(degrees * .pi / 180), sin(degrees * .pi / 180)])
        }
        // 사진이 많은 a에서 시작하면 b(180°)보다 c(70°)가 가깝고, c 다음은 d(250°)보다 b가 가깝다.
        let faces = [
            face("a1", "photo-01", 0), face("a2", "photo-02", 2), face("b", "photo-03", 180), face("c", "photo-04", 70),
            face("d", "photo-05", 250), face("e", "photo-06", 1),
        ]
        let dismissed = ["a1", "a2", "b", "c", "d"].map { DismissedSuggestion(kind: .hiddenFace, targetId: $0, dismissedAt: .distantPast) }
        var people = try people(faces, dismissed: dismissed)
        #expect(people.hiddenFaces.map(\.faceIds) == [["a1", "a2"], ["c"], ["b"], ["d"]])
        people.apply(.hidden(.hiddenFace, ["e"], true))
        #expect(people.hiddenFaces.map(\.faceIds) == [["a1", "a2"], ["c"], ["b"], ["d"], ["e"]])
    }
}

struct FaceClustererTests {
    private func face(_ id: String, _ embedding: [Double]?) -> Face {
        Face(id: id, photoId: "photo-\(id)", tagId: nil, embedding: embedding)
    }

    private func ids(_ clusters: [[Face]]) -> [[String]] { clusters.map { $0.map(\.id) } }

    /// 첫 축에서 `degrees`만큼 돌린 2차원 벡터.
    private func angle(_ degrees: Double) -> [Double] { [cos(degrees * .pi / 180), sin(degrees * .pi / 180)] }

    @Test("묶음을 이을 때, 마지막에 둔 묶음과 가장 가까운 것이 다음에 오고 벡터가 없는 묶음은 맨 뒤여야 한다")
    func nearestChain() {
        let clusters = [
            [face("a", angle(0)), face("a2", angle(4))], [face("b", angle(150))], [face("none", nil)], [face("c", angle(10))],
            [face("d", angle(160))], [face("other", [1, 0, 0])],
        ]
        // a → c(10°) → b(150°) → d(160°). 길이가 다른 벡터는 견줄 것이 없어 남은 것 중 처음 것으로 이어지고, 벡터가 없는 것은 맨 뒤다.
        #expect(FaceClusterer.nearestChain(clusters) == [0, 3, 1, 4, 5, 2])
        #expect(FaceClusterer.nearestChain([]).isEmpty)
    }

    @Test("거리가 기준값과 같을 때 묶고, 조금이라도 넘으면 묶지 않아야 한다")
    func boundary() {
        // [3, 4]를 길이 1로 줄이면 [0.6, 0.8]이라 [1, 0]과의 거리는 1 - 0.6이다.
        let faces = [face("a", [1, 0]), face("b", [3, 4])]
        let distance = 1 - 3.0 / 5.0
        #expect(ids(FaceClusterer.clusters(faces, maxDistance: distance)) == [["a", "b"]])
        #expect(ids(FaceClusterer.clusters(faces, maxDistance: distance.nextDown)) == [["a"], ["b"]])
        // 지금 기준값(0.55)으로는 유사도 0.46(거리 0.54)은 묶고 0.44(거리 0.56)는 묶지 않는다.
        #expect(ids(FaceClusterer.clusters([face("a", [1, 0]), face("b", [0.46, (1 - 0.46 * 0.46).squareRoot()])])) == [["a", "b"]])
        #expect(ids(FaceClusterer.clusters([face("a", [1, 0]), face("b", [0.44, (1 - 0.44 * 0.44).squareRoot()])])) == [["a"], ["b"]])
    }

    @Test("크기만 다른 벡터일 때, 같은 얼굴로 봐야 한다")
    func ignoresLength() {
        #expect(ids(FaceClusterer.clusters([face("a", [0.2, 0.1, 0.9]), face("b", [2, 1, 9])])) == [["a", "b"]])
    }

    @Test("a와 b, b와 c는 가깝지만 a와 c는 멀 때, 셋이 한 묶음이 되지 않아야 한다")
    func doesNotChain() {
        // 20도씩 떨어져 이웃끼리는 거리 0.06, 양 끝은 0.23이다. 기준값 0.1로 본다.
        let clusters = FaceClusterer.clusters([face("a", angle(0)), face("b", angle(20)), face("c", angle(40))], maxDistance: 0.1)
        #expect(clusters.count == 2)
        #expect(!clusters.contains { Set($0.map(\.id)).isSuperset(of: ["a", "c"]) })
    }

    @Test("누구인지 모르는 벡터일 때, 다른 얼굴과 묶지 않아야 한다")
    func leavesUnknownVectorsAlone() {
        let faces = [
            face("a", nil), face("b", nil), face("c", []), face("d", []),
            face("e", [0, 0, 0]), face("f", [0, 0, 0]), face("g", [.nan, 1, 0]), face("h", [.nan, 1, 0]),
            face("i", [1, .infinity, 0]),
            // 길이가 다르면(다른 모델) 앞자리가 같아도 묶지 않는다.
            face("j", [1, 0, 0]), face("k", [1, 0]),
        ]
        #expect(ids(FaceClusterer.clusters(faces)) == faces.map { [$0.id] })
    }

    @Test("얼굴의 순서가 바뀌어도, 같은 묶음이 같은 순서로 나와야 한다")
    func isDeterministic() {
        var generator = SeededGenerator(seed: 7)
        let faces = (0..<40).map { face(String(format: "f%02d", $0), angle(Double($0 % 8) * 3 + Double($0 / 8) * 30)) }
            + [face("x", nil), face("y", [])]
        let expected = ids(FaceClusterer.clusters(faces))
        for _ in 0..<5 {
            #expect(ids(FaceClusterer.clusters(faces.shuffled(using: &generator))) == expected)
        }
        #expect(expected.allSatisfy { $0 == $0.sorted() } && expected.map(\.[0]) == expected.map(\.[0]).sorted())
    }

    @Test("무작위 벡터일 때, 가장 가까운 묶음부터 하나씩 합치는 느린 방법과 같은 묶음이어야 한다")
    func matchesBruteForce() {
        var generator = SeededGenerator(seed: 17)
        // 다 따로이거나 사람마다 하나로 묶이면 비교가 쉬워져서, 둘 다 아닌 경우가 있었는지도 본다.
        var sawMerged = false, sawSplit = false
        for round in 0..<20 {
            // 사슬 덩어리로 나눈 뒤 묶어도 같은지, 작은 기준값과 지금 기준값 둘 다 본다.
            let maxDistance = round.isMultiple(of: 2) ? 0.1 : FaceClusterer.maxDistance
            let spread = round.isMultiple(of: 2) ? 0.35 : 0.8
            // 사람 몇 명의 중심 근처에 흩어진 얼굴. 기준값 근처에서 갈리게 흩는다.
            let centers = (0..<4).map { _ in (0..<8).map { _ in Double.random(in: -1...1, using: &generator) } }
            let faces = (0..<30).map { index in
                let center = centers[index % centers.count]
                return face("r\(round)-\(index)", center.map { $0 + Double.random(in: -spread...spread, using: &generator) })
            }
            let fast = Set(FaceClusterer.clusters(faces, maxDistance: maxDistance).map { Set($0.map(\.id)) })
            #expect(fast == bruteForce(faces, maxDistance: maxDistance), "round \(round)")
            sawMerged = sawMerged || fast.contains { $0.count > 1 }
            sawSplit = sawSplit || fast.count > centers.count
        }
        #expect(sawMerged && sawSplit)
    }

    @Test("얼굴이 수백 개라 거리를 몇 번에 나눠 잴 때, 나눈 경계와 상관없이 사람마다 한 묶음이어야 한다")
    func manyFacesAcrossBlocks() {
        var generator = SeededGenerator(seed: 3)
        // 서로 수직인 세 사람의 중심 근처에 얼굴 200개씩. 한 번에 256줄씩 재니 경계를 두 번 넘는다.
        let faces = (0..<600).map { index in
            var vector = (0..<16).map { _ in Double.random(in: -0.05...0.05, using: &generator) }
            vector[index % 3] += 1
            return face(String(format: "m%03d", index), vector)
        }
        let clusters = FaceClusterer.clusters(faces)
        #expect(clusters.count == 3)
        #expect(clusters.allSatisfy { $0.count == 200 && Set($0.map { Int($0.id.dropFirst())! % 3 }).count == 1 })
    }

    /// 매번 모든 두 묶음의 최대 거리를 다시 재서, 가장 가까운 두 묶음을 기준값 이하일 때만 합친다.
    private func bruteForce(_ faces: [Face], maxDistance: Double) -> Set<Set<String>> {
        func cosineDistance(_ a: [Double], _ b: [Double]) -> Double {
            let dot = zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
            let norms = a.reduce(0) { $0 + $1 * $1 }.squareRoot() * b.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return 1 - dot / norms
        }
        var clusters = faces.map { [$0] }
        while clusters.count > 1 {
            var best: (i: Int, j: Int, distance: Double)?
            for i in clusters.indices {
                for j in clusters.indices where j > i {
                    let distance = clusters[i].flatMap { a in clusters[j].map { b in cosineDistance(a.embedding!, b.embedding!) } }.max()!
                    if distance < (best?.distance ?? .infinity) { best = (i, j, distance) }
                }
            }
            guard let best, best.distance <= maxDistance else { break }
            clusters[best.i] += clusters.remove(at: best.j)
        }
        return Set(clusters.map { Set($0.map(\.id)) })
    }
}

/// 시험마다 같은 무작위 값을 내는 생성기(SplitMix64).
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
