import Foundation
import Testing
@testable import Chaenpics

/// 기준값 실험실(#17 T1). 실제 사진 없이 손으로 만든 거리와 벡터로만 본다(AGENTS 0-8).
/// 여기서 고른 쌍과 추천값으로 소유자가 기준값 상수를 바꾸므로, 쌍이 한쪽 거리에 몰리거나 추천이 "다르다" 쪽으로 넘어가면 틀린 묶음이 생긴다.
struct ThresholdLabTests {
    private func item(_ id: String, face: Int? = nil) -> ThresholdLabItem { ThresholdLabItem(assetId: id, face: face) }

    private func pair(_ a: String, _ b: String, _ distance: Double) -> ThresholdLabPair {
        ThresholdLabPair(item(a), item(b), distance: distance)
    }

    private func answer(_ distance: Double, same: Bool, id: String = UUID().uuidString) -> ThresholdLabAnswer {
        ThresholdLabAnswer(pair: pair("\(id)-a", "\(id)-b", distance), same: same)
    }

    // MARK: 고르게 뽑기

    @Test("가까운 쌍이 아주 많고 먼 쌍이 적을 때, 칸마다 정한 수까지만 골라 거리가 한쪽에 몰리지 않아야 한다")
    func sampleIsEvenAcrossBins() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 3)
        // 0.0~0.1 칸에 100쌍, 0.1~0.2 칸에 2쌍, 0.2~0.3 칸에 7쌍.
        let pairs = (0..<100).map { pair("n\($0)", "m\($0)", Double($0) / 1000) }
            + [pair("x1", "y1", 0.12), pair("x2", "y2", 0.15)]
            + (0..<7).map { pair("f\($0)", "g\($0)", 0.2 + Double($0) / 100) }
        let picked = ThresholdLab.sample(pairs, bins: bins, perBin: 3)
        let counts = picked.reduce(into: [Int: Int]()) { $0[bins.index(of: $1.distance)!, default: 0] += 1 }
        #expect(counts == [0: 3, 1: 2, 2: 3])
    }

    @Test("한 칸에 쌍이 많을 때, 칸의 가장 가까운 쌍과 가장 먼 쌍이 모두 골라져야 한다")
    func sampleSpansTheBin() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 1)
        let pairs = (0..<10).map { pair("a\($0)", "b\($0)", Double($0) / 100) }
        let picked = ThresholdLab.sample(pairs, bins: bins, perBin: 3).map(\.distance).sorted()
        #expect(picked == [0.0, 0.04, 0.09])
    }

    @Test("보여주는 순서가 가까운 순이 아니라 칸을 돌아가며 하나씩이어야 한다")
    func sampleInterleavesBins() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 2)
        let pairs = [pair("a", "b", 0.01), pair("c", "d", 0.02), pair("e", "f", 0.11), pair("g", "h", 0.12)]
        #expect(ThresholdLab.sample(pairs, bins: bins, perBin: 2).map(\.distance) == [0.01, 0.11, 0.02, 0.12])
    }

    @Test("이미 답한 쌍과 범위 밖의 쌍이 있을 때, 다시 보여주지 않아야 한다")
    func sampleSkipsAnsweredAndOutOfRange() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 2)
        let answered = pair("b", "a", 0.05)
        let pairs = [pair("a", "b", 0.05), pair("c", "d", 0.06), pair("e", "f", 0.2), pair("g", "h", -0.1)]
        let picked = ThresholdLab.sample(pairs, bins: bins, answered: [answered.key])
        #expect(picked == [pair("c", "d", 0.06)])
    }

    @Test("같은 쌍이 순서를 바꿔 두 번 들어올 때, 한 번만 골라야 한다")
    func sampleDeduplicatesPairs() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 1)
        #expect(ThresholdLab.sample([pair("a", "b", 0.05), pair("b", "a", 0.05)], bins: bins).count == 1)
    }

    @Test("칸 경계의 거리는 위 칸에 들어가야 한다")
    func binBoundaryGoesUp() {
        let bins = ThresholdLabKind.similar.bins
        #expect(bins.index(of: 0.15) == 3)
        #expect(bins.index(of: 0.0) == 0)
        #expect(bins.index(of: 0.5) == nil)
    }

    @Test("지금 기준값이 칸 범위 안에 있어서, 그 위의 다르다도 잴 수 있어야 한다")
    func binsCoverCurrentThresholds() {
        let similar = SimilarSettings.Level.allCases.map(\.threshold).max()!
        #expect(ThresholdLabKind.similar.bins.upper > similar)
        #expect(ThresholdLabKind.face.bins.upper > FaceClusterer.maxDistance)
    }

    // MARK: 쌍 만들기

    @Test("비슷한 사진은 30분 안에 찍은 두 장만 쌍이 되고, 범위 밖의 거리는 빠져야 한다")
    func similarPairsUseTimeWindow() {
        let start = Date(timeIntervalSince1970: 0)
        let photos: [(item: ThresholdLabItem, takenAt: Date, vector: [Float])] = [
            (item("a"), start, [1, 0]),
            (item("b"), start.addingTimeInterval(60), [0.9, 0.1]),
            // a와 2시간 떨어짐.
            (item("c"), start.addingTimeInterval(7200), [1, 0]),
            // b와 가깝지만 거리가 범위 밖.
            (item("d"), start.addingTimeInterval(120), [0, 1]),
        ]
        let pairs = ThresholdLab.similarPairs(photos, upper: 0.5)
        #expect(pairs.map(\.key) == [pair("a", "b", 0).key])
        #expect(abs(pairs[0].distance - FeaturePrintAnalyzer.distance([1, 0], [0.9, 0.1])) < 1e-9)
    }

    @Test("얼굴은 코사인 거리로 재고, 같은 사진의 두 얼굴과 벡터가 빈 얼굴은 쌍이 되지 않아야 한다")
    func facePairsUseCosineDistance() {
        let faces: [(item: ThresholdLabItem, vector: [Double])] = [
            (item("p1", face: 0), [2, 0]),
            (item("p1", face: 1), [2, 0]),
            (item("p2", face: 0), [1, 1]),
            (item("p3", face: 0), []),
        ]
        let pairs = ThresholdLab.facePairs(faces, upper: 1)
        #expect(pairs.count == 2)
        #expect(pairs.allSatisfy { $0.a.assetId != $0.b.assetId })
        // 45도 차이: 1 - cos 45° ≈ 0.293.
        #expect(pairs.allSatisfy { abs($0.distance - (1 - 0.5.squareRoot())) < 1e-9 })
    }

    // MARK: 추천 기준값

    @Test("다르다가 섞여 있을 때, 처음 다르다를 만난 거리 바로 아래의 같다가 추천되어야 한다")
    func recommendationStopsBeforeFirstDifferent() {
        let answers = [
            answer(0.05, same: true), answer(0.12, same: true), answer(0.2345, same: true),
            answer(0.25, same: false), answer(0.3, same: true), answer(0.45, same: false),
        ]
        let recommendation = ThresholdLab.recommendation(answers)
        #expect(recommendation == ThresholdLab.Recommendation(threshold: 0.234, sameBelow: 3, firstDifferent: 0.25))
    }

    @Test("다르다가 아직 없을 때, 가장 먼 같다가 추천되어야 한다")
    func recommendationWithoutDifferent() {
        let recommendation = ThresholdLab.recommendation([answer(0.1, same: true), answer(0.3, same: true)])
        #expect(recommendation == ThresholdLab.Recommendation(threshold: 0.3, sameBelow: 2, firstDifferent: nil))
    }

    @Test("가장 가까운 쌍부터 다르다일 때와 답이 없을 때, 추천하지 않아야 한다")
    func noRecommendation() {
        #expect(ThresholdLab.recommendation([answer(0.02, same: false), answer(0.3, same: true)]) == nil)
        #expect(ThresholdLab.recommendation([]) == nil)
        #expect(ThresholdLab.recommendationText(nil, total: 0) == "추천 기준값: 아직 답이 없어요")
    }

    @Test("추천값은 소수 셋째 자리에서 내려, 다르다 쪽으로 올라가지 않아야 한다")
    func recommendationRoundsDown() {
        let recommendation = ThresholdLab.recommendation([answer(0.29999, same: true), answer(0.3, same: false)])
        #expect(recommendation?.threshold == 0.299)
    }

    @Test("칸마다 답한 쌍과 같다의 비율을 세야 한다")
    func rowsCountRatios() {
        let bins = ThresholdLab.Bins(width: 0.1, count: 2)
        let rows = ThresholdLab.rows([answer(0.01, same: true), answer(0.05, same: false), answer(0.15, same: true)], bins: bins)
        #expect(rows.map(\.answered) == [2, 1])
        #expect(rows.map(\.sameRatio) == [0.5, 1])
        #expect(ThresholdLab.ratioText(rows[0].sameRatio) == "50%")
        #expect(ThresholdLab.ratioText(nil) == "-")
    }

    @Test("복사할 결과에 사진 id가 없고 표와 추천값이 있어야 한다")
    func reportHasNoIds() {
        let answers = [
            ThresholdLabAnswer(pair: pair("SECRET-ASSET-1/L0/001", "SECRET-ASSET-2/L0/001", 0.12), same: true),
            ThresholdLabAnswer(pair: pair("SECRET-ASSET-3/L0/001", "SECRET-ASSET-4/L0/001", 0.31), same: false),
        ]
        let report = ThresholdLab.report(kind: .similar, answers: answers)
        #expect(!report.contains("SECRET"))
        #expect(report.contains("0.10~0.15 | 1 | 1 | 100%"))
        #expect(report.contains("추천 기준값: 0.120 (쌍 2개 중 거리 0.120 이하 1쌍은 전부 같음, 처음 다르다 0.310)"))
        #expect(report.contains("지금 기준값: 엄격하게 0.2 / 보통 0.3 / 느슨하게 0.38"))
    }

    // MARK: 답 저장과 다시 열기

    private func temporaryStore() -> (ThresholdLabStore, URL) {
        let file = URL.temporaryDirectory.appending(path: "ThresholdLabTests-\(UUID().uuidString)/answers.sqlite")
        return (ThresholdLabStore(file: file), file)
    }

    @Test("답을 저장하고 파일을 다시 열었을 때, 같은 답과 거리가 그대로 읽혀야 한다")
    func answersSurviveReopen() async throws {
        let (store, file) = temporaryStore()
        let photo = ThresholdLabAnswer(pair: pair("asset-b", "asset-a", 0.123456789012345), same: true)
        let face = ThresholdLabAnswer(pair: ThresholdLabPair(item("asset-a", face: 0), item("asset-c", face: 2), distance: 0.61), same: false)
        try await store.save(photo, kind: .similar)
        try await store.save(face, kind: .face)

        let reopened = ThresholdLabStore(file: file)
        #expect(try await reopened.answers(.similar) == [photo])
        #expect(try await reopened.answers(.face) == [face])
    }

    @Test("같은 쌍에 다시 답했을 때, 새 답 하나로 바뀌어야 한다")
    func answeringAgainReplaces() async throws {
        let (store, _) = temporaryStore()
        try await store.save(ThresholdLabAnswer(pair: pair("a", "b", 0.2), same: true), kind: .similar)
        try await store.save(ThresholdLabAnswer(pair: pair("b", "a", 0.2), same: false), kind: .similar)
        #expect(try await store.answers(.similar).map(\.same) == [false])
    }

    @Test("답이 거리 순으로 읽혀야 한다")
    func answersAreSortedByDistance() async throws {
        let (store, _) = temporaryStore()
        for distance in [0.3, 0.05, 0.12] {
            try await store.save(ThresholdLabAnswer(pair: pair("a\(distance)", "b", distance), same: true), kind: .similar)
        }
        #expect(try await store.answers(.similar).map(\.pair.distance) == [0.05, 0.12, 0.3])
    }

    @Test("저장 파일이 서버 캐시 폴더 밖에 있어서, 서버를 바꿔 캐시를 지워도 답이 남아야 한다")
    func storeLivesOutsideServerCache() {
        let path = ThresholdLabStore.standard.file.path(percentEncoded: false)
        #expect(!path.hasPrefix(LibraryCache.standardDirectory.path(percentEncoded: false)))
    }

    @Test("답 파일의 폴더가 iCloud와 컴퓨터 백업에서 빠져야 한다(사진 앱 id가 백업을 타고 폰 밖으로 나가지 않게)")
    func answersAreExcludedFromBackup() async throws {
        let (store, file) = temporaryStore()
        try await store.save(ThresholdLabAnswer(pair: pair("a", "b", 0.1), same: true), kind: .similar)
        let values = try file.deletingLastPathComponent().resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }

    // MARK: 화면 상태

    @MainActor
    @Test("저장하는 동안 얼굴로 바꿨을 때, 답이 누른 종류(비슷한 사진)에 들어가고 앱이 죽지 않아야 한다")
    func switchingKindWhileSavingKeepsAnswerInPlace() async throws {
        let gate = Gate()
        let file = URL.temporaryDirectory.appending(path: "ThresholdLabTests-\(UUID().uuidString)/answers.sqlite")
        let store = ThresholdLabStore(file: file) { _ = await gate.enter() }
        let model = ThresholdLabModel(store: store, faceModel: nil)
        let similar = pair("a", "b", 0.1)
        // 얼굴 큐는 비어 있다. 전에는 저장 뒤 바뀐 종류의 빈 큐에서 removeFirst를 불러 앱이 죽었다.
        model.prepare([.similar: [similar], .face: []])

        let saving = Task { await model.answer(same: true) }
        await gate.waitForCalls(1)
        model.kind = .face
        await gate.open(1)
        await saving.value

        #expect(model.answers[.similar] == [ThresholdLabAnswer(pair: similar, same: true)])
        #expect(model.answers[.face] == nil)
        #expect(model.queues[.similar] == [])
        #expect(try await store.answers(.similar).count == 1)
    }

    @MainActor
    @Test("방금 고른 답을 취소했을 때, 저장한 답이 지워지고 그 쌍이 다시 맨 앞에 와야 한다")
    func undoLastAnswerRestoresPair() async throws {
        let (store, _) = temporaryStore()
        let model = ThresholdLabModel(store: store, faceModel: nil)
        let first = pair("a", "b", 0.45), second = pair("c", "d", 0.1)
        model.prepare([.similar: [first, second]])

        await model.answer(same: true)
        #expect(model.lastAnswers[.similar] == ThresholdLabAnswer(pair: first, same: true))
        await model.undoLastAnswer()

        #expect(model.current == first)
        #expect(model.queues[.similar] == [first, second])
        #expect(model.currentAnswers.isEmpty)
        #expect(model.lastAnswers[.similar] == nil)
        #expect(try await store.answers(.similar).isEmpty)
        // 하나만 되돌린다. 두 번 눌러도 다른 답을 지우지 않는다.
        await model.undoLastAnswer()
        #expect(model.queues[.similar] == [first, second])
    }
}
