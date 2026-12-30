import CoreGraphics
import Foundation
import Testing
import Vision
@testable import Chaenpics

private let start = Date(timeIntervalSince1970: 1_790_000_000)

private func candidate(
    _ id: Photo.ID, minutes: Double = 0, x: Float = 0, area: Int = 100, exif: Bool = false
) -> SimilarCandidate {
    SimilarCandidate(id: id, takenAt: start.addingTimeInterval(minutes * 60), vector: [x, 0], area: area, hasExif: exif)
}

private func ids(_ groups: [SimilarUpload.Group]) -> [[Photo.ID]] {
    groups.map { $0.members.map(\.photoId) }
}

@Suite(.timeLimit(.minutes(1)))
struct SimilarPhotoFinderTests {
    private let rule = SimilarRule(threshold: 0.5)

    /// 끝난 기준: 기준값과 같은 거리는 묶고, 조금이라도 넘으면 묶지 않는다.
    @Test func thresholdIsInclusive() {
        #expect(ids(SimilarPhotoFinder.groups(in: [candidate("a"), candidate("b", x: 0.5)], rule: rule)) == [["a", "b"]])
        #expect(SimilarPhotoFinder.groups(in: [candidate("a"), candidate("b", x: 0.5001)], rule: rule).isEmpty)
    }

    /// 끝난 기준: 찍은 시각이 창(30분) 안인 두 장만 견준다. 같은 사진이어도 창 밖이면 묶지 않는다.
    @Test func comparesOnlyWithinTheTimeWindow() {
        #expect(ids(SimilarPhotoFinder.groups(in: [candidate("a"), candidate("b", minutes: 30)], rule: rule)) == [["a", "b"]])
        #expect(SimilarPhotoFinder.groups(in: [candidate("a"), candidate("b", minutes: 30.01)], rule: rule).isEmpty)
    }

    /// 덩어리는 흐른 시간으로 나눠, 자정을 넘긴 연사도 한 덩어리다. 앞 사진과 30분 넘게 떨어지면 새 덩어리다.
    @Test func sessionsSplitOnGapsNotDates() {
        let photos: [(id: Photo.ID, takenAt: Date)] = [
            ("c", start.addingTimeInterval(50 * 60)), ("a", start), ("b", start.addingTimeInterval(29 * 60)),
            ("d", start.addingTimeInterval(81 * 60)),
        ]
        #expect(SimilarPhotoFinder.sessions(photos, window: 30 * 60) == [["a", "b", "c"], ["d"]])
    }

    /// 끝난 기준: a~b, b~c이면 a와 c가 멀어도 한 묶음이다.
    @Test func chainsIntoOneGroup() {
        let photos = [candidate("a"), candidate("b", x: 0.4), candidate("c", x: 0.8)]
        #expect(ids(SimilarPhotoFinder.groups(in: photos, rule: rule)).map(Set.init) == [["a", "b", "c"]])
    }

    /// 끝난 기준: 이어 묶다가 상한을 넘으면 가까운 쌍부터 이은 묶음에서 끊는다.
    /// 쌍: 0-1(0.1), 1-2(0.15), 2-3(0.2), 0-2와 3-4(0.25). 상한 3이면 2-3을 잇지 못해 {0,1,2}와 {3,4}가 된다.
    @Test func splitsChainsAboveTheCap() {
        let photos = [candidate("p0"), candidate("p1", x: 0.1), candidate("p2", x: 0.25), candidate("p3", x: 0.45), candidate("p4", x: 0.7)]
        let capped = SimilarRule(threshold: 0.3, maxGroupSize: 3)
        #expect(ids(SimilarPhotoFinder.groups(in: photos, rule: capped)).map(Set.init) == [["p0", "p1", "p2"], ["p3", "p4"]])
        #expect(SimilarPhotoFinder.groups(in: photos, rule: SimilarRule(threshold: 0.3)).count == 1)
    }

    /// 남길 한 장은 해상도, 촬영 정보, id 순이다. 나머지는 남길 사진과 가까운 순이고 거리는 남길 사진에서 잰다.
    @Test func keepsTheLargestAndMeasuresFromIt() throws {
        let photos = [
            candidate("a", x: 0, area: 100, exif: true), candidate("b", x: 0.3, area: 200), candidate("c", x: 0.1, area: 200, exif: true),
        ]
        let group = try #require(SimilarPhotoFinder.groups(in: photos, rule: rule).first)
        #expect(group.members.map(\.photoId) == ["c", "a", "b"])
        #expect(group.members.map(\.keep) == [true, false, false])
        #expect(group.members.map(\.distance).enumerated().allSatisfy { abs($0.element - [0, 0.1, 0.2][$0.offset]) < 1e-6 })
    }

    /// 같은 사진이면 들어온 순서와 상관없이 같은 묶음이다. 다시 계산해도 서버의 묶음이 흔들리지 않는다.
    @Test func sameInputSameGroups() {
        let photos = (0..<12).map { candidate("p\($0)", minutes: Double($0 % 4), x: Float($0 % 3) * 0.2) }
        let expected = SimilarPhotoFinder.groups(in: photos, rule: rule)
        for _ in 0..<5 {
            #expect(SimilarPhotoFinder.groups(in: photos.shuffled(), rule: rule) == expected)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FeaturePrintAnalyzerTests {
    /// 실제 Vision을 합성 그림 두 장에 돌린다. 길이 1인 768개 숫자이고, 장부에 남긴 값을 되돌려도 같으며, 우리가 잰 거리가 Vision의 거리와 같다.
    /// 시뮬레이터의 Vision은 어느 그림에나 같은 값을 줘서 거리의 크기는 여기서 보지 않는다(`PhotoAnalyzers.all`).
    @Test func storesVisionVectorAndMatchesItsDistance() async throws {
        let first = SyntheticScene.image(seed: 1), second = SyntheticScene.image(seed: 2)
        let data = try await FeaturePrintAnalyzer().analyze(first, photoId: "photo-01")
        let vector = try #require(FeaturePrintAnalyzer.decode(data))
        #expect(vector.count == 768)
        #expect(abs(vector.reduce(0) { $0 + $1 * $1 }.squareRoot() - 1) < 1e-3)
        #expect(FeaturePrintAnalyzer.encode(vector) == data)

        let a = try FeaturePrintAnalyzer.featurePrint(of: first), b = try FeaturePrintAnalyzer.featurePrint(of: second)
        var vision: Float = 0
        try a.computeDistance(&vision, to: b)
        let ours = FeaturePrintAnalyzer.distance(try #require(FeaturePrintAnalyzer.vector(of: a)), try #require(FeaturePrintAnalyzer.vector(of: b)))
        #expect(abs(ours - Double(vision)) < 1e-5)
    }

    /// 끝난 기준: 버전에 Vision 개정이 들어 있어, 개정이 바뀌면 특징값을 다시 계산하고 묶음도 다시 올린다.
    @Test func versionNamesTheVisionRevision() {
        #expect(FeaturePrintAnalyzer.version.contains("r\(FeaturePrintAnalyzer.revision)"))
        #expect(SimilarUploader.version(SimilarRule(threshold: 0.3)).hasPrefix(FeaturePrintAnalyzer.version))
    }

    @Test func brokenLedgerValueIsNotAVector() {
        #expect(FeaturePrintAnalyzer.decode(Data()) == nil)
        #expect(FeaturePrintAnalyzer.decode(Data([1, 2, 3])) == nil)
        #expect(FeaturePrintAnalyzer.distance([0, 1], [0, 1, 0]) == .infinity)
    }
}

/// 목데이터 저장소에 보내고, 보낸 요청을 남긴다. `failures`가 남아 있으면 서버에 닿지 못한 것처럼 던진다.
private actor Sending {
    let repository: MockPhotoRepository
    var requests: [SimilarUpload] = []
    var failures = 0
    var failure: any Error = URLError(.notConnectedToInternet)

    init(repository: MockPhotoRepository) { self.repository = repository }

    func setFailures(_ count: Int, with error: any Error = URLError(.notConnectedToInternet)) {
        failures = count
        failure = error
    }

    func send(_ upload: SimilarUpload, _ changeId: PhotoChange.ID) async throws -> SavedSimilarGroups {
        requests.append(upload)
        if failures > 0 {
            failures -= 1
            throw failure
        }
        return try await repository.saveSimilarGroups(upload, changeId: changeId)
    }
}

/// 묶을 사진과 특징값. 시험이 사진을 더하거나 기준값을 바꾼다.
private final class Scene: @unchecked Sendable {
    private let lock = NSLock()
    private var photos: [Photo] = []
    private var threshold = 0.3
    private var libraryFails = false
    let ledger = AnalysisLedger(file: URL.temporaryDirectory.appending(path: "SimilarTests-\(UUID().uuidString)/ledger.sqlite"))
    let repository: MockPhotoRepository
    let sending: Sending
    private let base: [Photo]

    /// `edit`으로 목데이터에 묶음을 더해 둔다.
    init(_ edit: (inout MockLibrary) -> Void = { _ in }) throws {
        var library = try MockLibrary.load()
        edit(&library)
        repository = MockPhotoRepository(library: library)
        sending = Sending(repository: repository)
        base = library.photos
    }

    /// 목데이터의 사진 `id`를 `minutes`에 찍은 사진으로 두고, 특징값 [x, 0]과 선명도를 계산한 것으로 적는다. nil이면 아직 계산하지 않았다.
    func add(_ id: Photo.ID, minutes: Double, x: Float?, sharpness: Double? = 100, version: String = FeaturePrintAnalyzer.version) async throws {
        var photo = try #require(base.first { $0.id == id })
        photo.takenAtOverride = start.addingTimeInterval(minutes * 60)
        lock.withLock { photos.append(photo) }
        if let sharpness {
            try await ledger.record(id, step: SharpnessAnalyzer.step, version: SharpnessAnalyzer.version, result: SharpnessAnalyzer.encode(sharpness))
        }
        guard let x else { return }
        try await ledger.record(id, step: FeaturePrintAnalyzer.step, version: version, result: FeaturePrintAnalyzer.encode([x, 0]))
    }

    /// 특징값 계산이 사흘 이어서 실패해 폰이 끝난 것으로 본 사진으로 적는다.
    func giveUp(_ id: Photo.ID) async throws {
        try await ledger.record(
            id, step: AnalysisQueue.failureStep(FeaturePrintAnalyzer.step), version: FeaturePrintAnalyzer.version,
            result: AnalysisQueue.Failure(day: "2026-12-29", count: AnalysisQueue.failureLimit).data
        )
    }

    func setThreshold(_ value: Double) { lock.withLock { threshold = value } }

    /// 목록을 읽지 못하는 것처럼 한다.
    func failLibrary() { lock.withLock { libraryFails = true } }

    var rule: SimilarRule { lock.withLock { SimilarRule(threshold: threshold) } }

    /// 휴지통으로 보낸 것처럼 목록에서 뺀다.
    func remove(_ id: Photo.ID) { lock.withLock { photos.removeAll { $0.id == id } } }

    func uploader(maxPhotos: Int = SimilarUploader.maxPhotos, budget: DailyAllowance? = nil) -> SimilarUploader {
        SimilarUploader(
            ledger: ledger, rule: { [self] in lock.withLock { SimilarRule(threshold: threshold) } }, maxPhotos: maxPhotos, budget: budget
        ) { [self] in
            if lock.withLock({ libraryFails }) { throw URLError(.notConnectedToInternet) }
            let photos = lock.withLock { self.photos }
            let current = try await SimilarLibrary.load(from: repository)
            return SimilarLibrary(
                photos: photos, groups: current.groups, members: current.members, dismissedGroups: current.dismissedGroups
            )
        } send: { [sending] upload, changeId in
            try await sending.send(upload, changeId)
        }
    }

    /// 사진이 든 묶음의 구성원. 없으면 빈 배열이다.
    func group(of photoId: Photo.ID) async throws -> Set<Photo.ID> {
        let members = try await repository.similarMembers()
        guard let groupId = members.first(where: { $0.photoId == photoId })?.groupId else { return [] }
        return Set(members.filter { $0.groupId == groupId }.map(\.photoId))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct SimilarUploaderTests {
    /// 같은 덩어리의 비슷한 사진을 묶어 올리고, 올린 덩어리는 다시 보내지 않는다.
    @Test func uploadsOnceAndRemembers() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-06", minutes: 2, x: 0.9)
        try await scene.add("photo-07", minutes: 120, x: 0)

        let report = await scene.uploader().upload()

        #expect(report == SimilarUploadReport(sentPhotos: 4, groups: 1))
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
        #expect(try await scene.group(of: "photo-07").isEmpty)
        #expect(await scene.uploader().upload() == SimilarUploadReport())
        #expect(await scene.sending.requests.count == 1)
    }

    /// 끝난 기준: 요청을 나눠도 묶음 하나는 한 요청에 담는다. 시각 순으로 자르면 [01, 02, 06]과 [07]이 되어,
    /// 뒤 요청이 07이 든 앞 요청의 묶음을 통째로 지운다(서버 규칙).
    @Test func neverSplitsAGroupAcrossRequests() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0.9)
        try await scene.add("photo-02", minutes: 1, x: 1.8)
        try await scene.add("photo-06", minutes: 2, x: 0)
        try await scene.add("photo-07", minutes: 3, x: 0.1)

        let report = await scene.uploader(maxPhotos: 3).upload()

        #expect(report.groups == 1)
        let requests = await scene.sending.requests
        #expect(requests.count == 2)
        for request in requests {
            #expect(Set(request.groups.flatMap { $0.members.map(\.photoId) }).isSubset(of: request.photoIds))
        }
        #expect(try await scene.group(of: "photo-06") == ["photo-06", "photo-07"])
    }

    /// 끝난 기준: 직접 묶거나 손댄 묶음, 푼 묶음, 다시 추천 안 함으로 한 묶음의 사진은 보내지 않고, 그 묶음은 그대로다.
    @Test func leavesUserGroupsAlone() async throws {
        let scene = try Scene { library in
            library.similarGroups += [
                SimilarGroup(id: "manual", stacked: true, coverPhotoId: "photo-08", origin: .manual),
                SimilarGroup(id: "unstacked", stacked: false, coverPhotoId: "photo-10"),
            ]
            library.similarMembers += [("manual", "photo-08"), ("manual", "photo-09"), ("unstacked", "photo-10"), ("unstacked", "photo-18")]
                .map { SimilarMember(groupId: $0.0, photoId: $0.1, distance: 0, keep: $0.1 == "photo-08" || $0.1 == "photo-10") }
        }
        try await scene.repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))
        for (index, id) in ["photo-01", "photo-08", "photo-09", "photo-10", "photo-18", "photo-45", "photo-46"].enumerated() {
            try await scene.add(id, minutes: Double(index), x: 0)
        }

        _ = await scene.uploader().upload()

        let sent = await scene.sending.requests.flatMap(\.photoIds)
        #expect(sent == ["photo-01"])
        #expect(try await scene.group(of: "photo-08") == ["photo-08", "photo-09"])
        #expect(try await scene.group(of: "photo-10") == ["photo-10", "photo-18"])
        #expect(try await scene.group(of: "photo-46") == ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"])
    }

    /// 다시 추천 안 함 뒤에 가져온 사진이 그 묶음과 30분 안에 찍혔고 닮았으면, 묶음 전체를 새 사진과 함께 다시 올린다.
    /// 서버가 새 id의 묶음으로 바꿔 정리 탭에 다시 보인다. 다시 올린 뒤에는 그 덩어리를 또 보내지 않는다.
    @Test func resurfacesDismissedGroupWithLaterPhoto() async throws {
        let scene = try Scene { library in
            library.photos = library.photos.map { $0.id == "photo-02" ? ((try? reimported($0, at: .distantFuture)) ?? $0) : $0 }
        }
        try await scene.repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))
        for (index, id) in ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"].enumerated() {
            try await scene.add(id, minutes: Double(index), x: 0)
        }
        try await scene.add("photo-01", minutes: 300, x: 0)
        _ = await scene.uploader().upload()
        #expect(await scene.sending.requests.flatMap(\.photoIds) == ["photo-01"])

        try await scene.add("photo-02", minutes: 6, x: 0.05)
        _ = await scene.uploader().upload()

        let last = try #require(await scene.sending.requests.last)
        #expect(last.photoIds.sorted() == ["photo-02", "photo-45", "photo-46", "photo-47", "photo-48", "photo-49"])
        #expect(try await scene.group(of: "photo-02") == ["photo-02", "photo-45", "photo-46", "photo-47", "photo-48", "photo-49"])
        #expect(try await scene.repository.similarMembers().first { $0.photoId == "photo-02" }?.groupId != "group-1")

        let count = await scene.sending.requests.count
        _ = await scene.uploader().upload()
        #expect(await scene.sending.requests.count == count)
    }

    /// 끝난 기준: 기준값을 바꾸면 올린 덩어리도 다시 묶어 올린다.
    @Test func changedThresholdRegroups() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.25)
        scene.setThreshold(0.2)
        _ = await scene.uploader().upload()
        #expect(try await scene.group(of: "photo-01").isEmpty)

        scene.setThreshold(0.3)
        let report = await scene.uploader().upload()

        #expect(report.groups == 1)
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
    }

    /// 덩어리에 새 특징값이 생기면 덩어리 전체를 다시 올린다. 새 사진만 보내면 서버가 그 사진이 든 묶음을 지울 뿐 다시 묶지 못한다.
    @Test func newPhotoResendsItsWholeSession() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-07", minutes: 300, x: 0)
        _ = await scene.uploader().upload()

        try await scene.add("photo-06", minutes: 2, x: 0.05)
        _ = await scene.uploader().upload()

        let last = try #require(await scene.sending.requests.last)
        #expect(last.photoIds.sorted() == ["photo-01", "photo-02", "photo-06"])
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02", "photo-06"])
    }

    /// 덩어리의 사진을 다 계산하기 전에는 올리지 않는다. 다시 설치하거나 분석 버전이 바뀌어 장부가 비었을 때,
    /// 계산을 마친 일부만 보내면 서버가 온전한 묶음을 통째로 지우고 일부로 바꾼다.
    @Test func waitsUntilTheWholeSessionIsComputed() async throws {
        let scene = try Scene { library in
            library.similarGroups.append(SimilarGroup(id: "server", stacked: true, coverPhotoId: "photo-01"))
            library.similarMembers += ["photo-01", "photo-02", "photo-06"]
                .map { SimilarMember(groupId: "server", photoId: $0, distance: 0, keep: $0 == "photo-01") }
        }
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0)
        try await scene.add("photo-06", minutes: 2, x: nil)
        try await scene.add("photo-07", minutes: 300, x: 0)

        _ = await scene.uploader().upload()

        #expect(await scene.sending.requests.flatMap(\.photoIds) == ["photo-07"])
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02", "photo-06"])

        try await scene.ledger.record("photo-06", step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, result: FeaturePrintAnalyzer.encode([0, 0]))
        _ = await scene.uploader().upload()

        #expect(try #require(await scene.sending.requests.last).photoIds.sorted() == ["photo-01", "photo-02", "photo-06"])
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02", "photo-06"])
    }

    /// 끝난 기준: 덩어리 [01, 02, 06]에서 02만 계산할 수 없을 때(서버에 없음, 그림이 아님) 02를 기다리지 않고 01과 06을 묶는다.
    /// 기다리면 그 덩어리는 영영 묶이지 않는데 정리 탭의 "더 살펴보고 있어요"는 사라진다.
    @Test func groupsAroundAnUnreadablePhoto() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: nil, sharpness: nil)
        try await scene.add("photo-06", minutes: 2, x: 0.05)
        #expect(await scene.uploader().upload() == SimilarUploadReport(waiting: 1))

        try await scene.ledger.record("photo-02", step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion, result: Data())
        let report = await scene.uploader().upload()

        #expect(report == SimilarUploadReport(sentPhotos: 3, groups: 1))
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-06"])
        #expect(try await scene.group(of: "photo-02").isEmpty)
    }

    /// 끝난 기준: 폰에서 특징값 계산이 이어서 실패해 끝난 것으로 본 사진은 묶음에서 빼고 나머지를 묶는다. 다시 보내지 않는다.
    @Test func leavesOutAPhotoWhoseAnalysisGaveUp() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: nil)
        try await scene.add("photo-06", minutes: 2, x: 0.05)
        try await scene.giveUp("photo-02")

        #expect(await scene.uploader().upload() == SimilarUploadReport(sentPhotos: 2, groups: 1))
        #expect(await scene.sending.requests.flatMap(\.photoIds).sorted() == ["photo-01", "photo-06"])
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-06"])
        #expect(await scene.uploader().upload() == SimilarUploadReport())
    }

    /// 끝난 기준: 끝난 것으로 본 사진이 서버의 묶음(다른 기기가 계산한 것)에 들어 있으면 덩어리를 보내지 않는다.
    /// 보내면 서버가 그 묶음을 지우는데 이 폰은 그 사진을 계산하지 못해 다시 묶지 못한다.
    @Test func keepsAnotherDevicesGroupAroundAGivenUpPhoto() async throws {
        let scene = try Scene { library in
            library.similarGroups.append(SimilarGroup(id: "server", stacked: true, coverPhotoId: "photo-01"))
            library.similarMembers += ["photo-01", "photo-02", "photo-06"]
                .map { SimilarMember(groupId: "server", photoId: $0, distance: 0, keep: $0 == "photo-01") }
        }
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: nil)
        try await scene.add("photo-06", minutes: 2, x: 0.9)
        try await scene.giveUp("photo-02")

        _ = await scene.uploader().upload()

        #expect(await scene.sending.requests.isEmpty)
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02", "photo-06"])
    }

    /// 남길 한 장은 장부의 선명도로도 고른다. photo-01과 02는 해상도와 촬영 정보가 같아 더 선명한 02를 남긴다.
    /// 선명도를 아직 재지 않은 사진이 있는 덩어리는 기다린다. 먼저 보내면 흔들림을 보지 않은 추천이 서버에 남는다.
    @Test func keepsTheSharperAndWaitsForSharpness() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0, sharpness: 40)
        try await scene.add("photo-02", minutes: 1, x: 0, sharpness: nil)

        #expect(await scene.uploader().upload() == SimilarUploadReport(waiting: 1))
        #expect(await scene.sending.requests.isEmpty)

        try await scene.ledger.record("photo-02", step: SharpnessAnalyzer.step, version: SharpnessAnalyzer.version, result: SharpnessAnalyzer.encode(400))
        _ = await scene.uploader().upload()

        let members = try await scene.repository.similarMembers().filter { $0.photoId == "photo-01" || $0.photoId == "photo-02" }
        #expect(members.first(where: \.keep)?.photoId == "photo-02")
    }

    /// 끝난 기준: 다른 개정의 특징값은 거리의 크기가 달라 섞지 않는다. 지금 개정으로 다시 계산할 때까지 묶지 않는다.
    @Test func ignoresVectorsOfAnotherRevision() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0, version: "vision-featureprint-r1-1")
        try await scene.add("photo-02", minutes: 1, x: 0, version: "vision-featureprint-r1-1")

        #expect(await scene.uploader().upload() == SimilarUploadReport(waiting: 2))
        #expect(await scene.sending.requests.isEmpty)
    }

    /// 서버에 닿지 못하면 적지 않고 멈춘다. 다음에 같은 덩어리를 올린다.
    @Test func offlineKeepsTheSessionForLater() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0)
        await scene.sending.setFailures(1)

        #expect(await scene.uploader().upload().isStopped)
        #expect(try await scene.group(of: "photo-01").isEmpty)

        #expect(await scene.uploader().upload() == SimilarUploadReport(sentPhotos: 2, groups: 1))
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
    }

    /// 끝난 기준: 쓰기 예산이 모자라면 요청 단위로 멈추고 올리지 않은 덩어리는 적지 않는다. 다음 날 이어서 올린다.
    /// 요청 하나가 하루 예산보다 커도 그날 처음 쓰는 것이면 보낸다. 영영 못 보내는 요청이 없다.
    @Test func waitsForTomorrowWhenTheBudgetIsShort() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-07", minutes: 300, x: 0)
        try await scene.add("photo-08", minutes: 301, x: 0.1)
        let day = BudgetDay()
        let budget = DailyAllowance(key: "rows", limit: 5, defaults: day.defaults) { day.now }

        let first = await scene.uploader(maxPhotos: 2, budget: budget).upload()

        #expect(first == SimilarUploadReport(sentPhotos: 2, groups: 1, isDeferred: true, unsent: 2))
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
        #expect(try await scene.group(of: "photo-07").isEmpty)
        // 같은 날 다시 해도 보내지 않는다.
        #expect(await scene.uploader(maxPhotos: 2, budget: budget).upload().isDeferred)
        #expect(await scene.sending.requests.count == 1)

        day.nextDay()
        #expect(await scene.uploader(maxPhotos: 2, budget: budget).upload() == SimilarUploadReport(sentPhotos: 2, groups: 1))
        #expect(try await scene.group(of: "photo-07") == ["photo-07", "photo-08"])
    }

    /// 목록을 읽지 못하면 올리지 못한 사진 수를 모른다. 0장과 구분해 nil로 알려, 분석 차례가 앞의 값을 두게 한다.
    @Test func unknownUnsentWhenTheLibraryFails() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        scene.failLibrary()

        let report = await scene.uploader().upload()

        #expect(report.isStopped && report.unsent == nil)
    }

    /// 다시 묶기와 처음 올리기는 한 요청에 섞지 않는다. 다시 묶기를 먼저 내보낸다.
    @Test func regroupsGoInTheirOwnRequest() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-06", minutes: 2, x: 0.12)
        _ = await scene.uploader().upload()
        scene.remove("photo-06")
        try await scene.add("photo-07", minutes: 300, x: 0)
        try await scene.add("photo-08", minutes: 301, x: 0.1)
        let before = await scene.sending.requests.count

        let report = await scene.uploader().upload()

        #expect(report == SimilarUploadReport(sentPhotos: 4, groups: 2))
        let requests = await scene.sending.requests[before...].map { $0.photoIds.sorted() }
        #expect(Array(requests) == [["photo-01", "photo-02"], ["photo-07", "photo-08"]])
    }

    /// 조각을 모두 같은 해시로 올렸고 끝난 것으로 본 사진만 남은 덩어리는 보내지 않고 장부에만 적는다. 다음에는 다시 보지 않는다.
    @Test func recordsADroppedPhotoWithoutSending() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-06", minutes: 2, x: nil)
        try await scene.giveUp("photo-06")
        let version = SimilarUploader.version(scene.rule)
        let hash = SimilarUploader.hash(["photo-01", "photo-02", "photo-06"])
        try await scene.ledger.record(["photo-01", "photo-02"], step: SimilarUploader.sentStep, version: version, result: hash)

        #expect(await scene.uploader().upload() == SimilarUploadReport())
        #expect(await scene.sending.requests.isEmpty)
        #expect(await scene.ledger.results(step: SimilarUploader.sentStep, version: version)["photo-06"] == hash)
    }

    /// 끝난 기준: 요청 셋으로 나뉜 덩어리가 첫날 둘만 가면, 다음 날에는 앞의 둘을 다시 보내지 않고 셋째만 보낸다.
    /// 앞 요청부터 다시 보내면 날마다 같은 앞 요청에 예산을 다 써서 셋째가 영영 못 간다.
    @Test func bigSessionSendsOnlyWhatIsLeftTheNextDay() async throws {
        let scene = try Scene()
        for (index, (id, x)) in zip(["photo-01", "photo-02", "photo-06", "photo-07", "photo-08", "photo-09"], [0, 0.1, 1, 1.1, 2, 2.1]).enumerated() {
            try await scene.add(id, minutes: Double(index), x: Float(x))
        }
        let day = BudgetDay()
        let request = WriteBudget.similar(members: 2, replacing: 0, groups: 1)
        let budget = DailyAllowance(key: "rows", limit: 2 * request, defaults: day.defaults) { day.now }

        let first = await scene.uploader(maxPhotos: 2, budget: budget).upload()
        #expect(first.isDeferred && first.groups == 2 && first.unsent == 2)

        day.nextDay()
        let second = await scene.uploader(maxPhotos: 2, budget: budget).upload()

        #expect(second == SimilarUploadReport(sentPhotos: 2, groups: 1))
        #expect(budget.remaining == 2 * request - request)
        let requests = await scene.sending.requests
        #expect(requests.count == 3)
        #expect(Set(requests.flatMap(\.photoIds)) == ["photo-01", "photo-02", "photo-06", "photo-07", "photo-08", "photo-09"])
        #expect(try await scene.group(of: "photo-08") == ["photo-08", "photo-09"])
        #expect(await scene.uploader(maxPhotos: 2, budget: budget).upload() == SimilarUploadReport())
    }

    /// 끝난 기준: 사진 한 장이 들어 해시가 바뀐 큰 덩어리도 날마다 앞으로 나아가 며칠 안에 끝난다.
    @Test func changedBigSessionFinishesOverDays() async throws {
        let scene = try Scene()
        for (index, (id, x)) in zip(["photo-01", "photo-02", "photo-06", "photo-07", "photo-08", "photo-09"], [0, 0.1, 1, 1.1, 2, 2.1]).enumerated() {
            try await scene.add(id, minutes: Double(index), x: Float(x))
        }
        _ = await scene.uploader(maxPhotos: 2).upload()
        let before = await scene.sending.requests.count
        // 같은 덩어리에 새 사진이 든다. 해시가 바뀌어 덩어리 전체를 다시 보내야 한다.
        try await scene.add("photo-10", minutes: 7, x: 5)
        let day = BudgetDay()
        let regroup = WriteBudget.similar(members: 2, replacing: 2, groups: 2)
        let budget = DailyAllowance(key: "rows", limit: 2 * regroup, defaults: day.defaults) { day.now }

        var days = 0
        var report = SimilarUploadReport(isDeferred: true)
        while report.isDeferred, days < 5 {
            report = await scene.uploader(maxPhotos: 2, budget: budget).upload()
            days += 1
            day.nextDay()
        }

        #expect(!report.isDeferred && !report.isStopped)
        #expect(days == 2)
        // 묶음 셋과 새 사진 하나가 요청 넷이다. 다시 보낸 요청이 없다.
        #expect(await scene.sending.requests.count - before == 4)
        #expect(await scene.uploader(maxPhotos: 2, budget: budget).upload() == SimilarUploadReport())
    }

    /// 끝난 기준: 사진을 지워 다시 묶을 덩어리를 처음 올리는 덩어리보다 먼저 보낸다. 처음 분석이 밀려 있어도 지운 사진이 묶음에 남지 않는다.
    @Test func regroupsBeforeFirstUploads() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        try await scene.add("photo-06", minutes: 2, x: 0.12)
        _ = await scene.uploader().upload()
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02", "photo-06"])

        scene.remove("photo-06")
        // 시각으로는 이 덩어리가 앞이다.
        try await scene.add("photo-07", minutes: -300, x: 0)
        try await scene.add("photo-08", minutes: -299, x: 0.1)
        let day = BudgetDay()
        // 다시 묶을 덩어리 한 요청만 들어간다. 새 묶음 둘(01, 02)을 쓰고 서버의 묶음 셋을 지운다.
        let regroup = WriteBudget.similar(members: 2, replacing: 3, groups: 2)
        let budget = DailyAllowance(key: "rows", limit: 1 + regroup, defaults: day.defaults) { day.now }
        budget.use(1)

        let report = await scene.uploader(maxPhotos: 2, budget: budget).upload()

        #expect(report.isDeferred && report.unsent == 2)
        #expect(await scene.sending.requests.last?.photoIds == ["photo-01", "photo-02"])
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
        #expect(try await scene.group(of: "photo-07").isEmpty)
    }

    /// 답을 못 받은 요청(시간 초과)은 서버가 썼을 수 있어 쓴 것으로 센다. 서버에 닿지 못한 요청은 돌려받는다.
    @Test func countsAnUnansweredRequest() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: 0)
        try await scene.add("photo-02", minutes: 1, x: 0.1)
        let day = BudgetDay()
        let budget = DailyAllowance(key: "rows", limit: 1_000, defaults: day.defaults) { day.now }

        await scene.sending.setFailures(1, with: URLError(.notConnectedToInternet))
        #expect(await scene.uploader(budget: budget).upload().isStopped)
        #expect(budget.remaining == 1_000)

        await scene.sending.setFailures(1, with: URLError(.timedOut))
        let report = await scene.uploader(budget: budget).upload()

        #expect(report.isStopped && !report.isDeferred && report.unsent == 2)
        #expect(budget.remaining == 1_000 - WriteBudget.similar(members: 2, replacing: 0, groups: 1))
    }

    /// 끝난 기준: 계산을 마쳤어도 예산이 모자라 묶음을 올리지 못한 사진은 정리 탭의 남은 수에 남는다. 다음 날 올리면 빠진다.
    @MainActor
    @Test func unsentPhotosStayInTheRemainingCount() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: nil)
        try await scene.add("photo-02", minutes: 1, x: nil)
        let queue = AnalysisQueue(ledger: scene.ledger, images: SceneImages(), analyzers: [SamePrint(), SharpnessAnalyzer()])
        let day = BudgetDay()
        let budget = DailyAllowance(key: "rows", limit: 100, defaults: day.defaults) { day.now }
        budget.use(100)
        let plan: AnalysisPlan = AnalysisPlan(photoIds: ["photo-01", "photo-02"], sessions: [["photo-01", "photo-02"]])

        let runner = AnalysisRunner(queue: queue, similar: scene.uploader(budget: budget)) { plan }
        runner.resume()
        let report = try #require(await runner.finished())

        #expect(Set(report.analyzed) == ["photo-01", "photo-02"])
        #expect(runner.progress.similarRemaining == 2)
        #expect(try await scene.group(of: "photo-01").isEmpty)

        day.nextDay()
        let next = AnalysisRunner(queue: queue, similar: scene.uploader(budget: budget)) { plan }
        next.resume()
        _ = await next.finished()
        #expect(next.progress.similarRemaining == 0)
        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
    }

    /// 앱이 앞으로 와 분석을 돌리면, 계산을 마친 뒤 묶음까지 올린다.
    @MainActor
    @Test func runnerUploadsAfterAnalyzing() async throws {
        let scene = try Scene()
        try await scene.add("photo-01", minutes: 0, x: nil)
        try await scene.add("photo-02", minutes: 1, x: nil)
        let queue = AnalysisQueue(ledger: scene.ledger, images: SceneImages(), analyzers: [SamePrint(), SharpnessAnalyzer()])
        let runner = AnalysisRunner(queue: queue, similar: scene.uploader()) { ["photo-01", "photo-02"] }

        runner.resume()
        _ = await runner.finished()

        #expect(try await scene.group(of: "photo-01") == ["photo-01", "photo-02"])
    }

    /// 다시 추천 안 함 묶음의 사진은 그 뒤에 가져온 휴지통 밖의 사진이 30분 안에 찍혔을 때만 다시 묶을 사진에 든다.
    @Test func reopensDismissedGroupOnlyForLaterPhotoNearby() throws {
        let photos = try MockLibrary.load().photos
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let dismissedAt = start.addingTimeInterval(86_400)
        func photo(_ id: Photo.ID, minutes: Double, importedAt: Date, deleted: Bool = false) throws -> Photo {
            var photo = try reimported(try #require(photos.first { $0.id == id }), at: importedAt)
            photo.takenAtOverride = start.addingTimeInterval(minutes * 60)
            photo.deletedAt = deleted ? dismissedAt : nil
            return photo
        }
        let group = [try photo("photo-45", minutes: 0, importedAt: start), try photo("photo-46", minutes: 1, importedAt: start)]
        let members = group.map { SimilarMember(groupId: "group-1", photoId: $0.id, distance: 0, keep: $0.id == "photo-46") }
        let later = dismissedAt.addingTimeInterval(3_600)
        func candidates(_ extra: [Photo], dismissed: Date = dismissedAt) -> Set<Photo.ID> {
            let library = SimilarLibrary(
                photos: group + extra, groups: [SimilarGroup(id: "group-1", stacked: true, coverPhotoId: "photo-46")], members: members,
                dismissedGroups: ["group-1": dismissed]
            )
            return Set(library.candidates(window: 30 * 60).map(\.id))
        }

        #expect(candidates([]).isEmpty)
        #expect(candidates([try photo("photo-02", minutes: 20, importedAt: later)]) == ["photo-02", "photo-45", "photo-46"])
        #expect(candidates([try photo("photo-02", minutes: 120, importedAt: later)]) == ["photo-02"], "30분 밖")
        #expect(candidates([try photo("photo-02", minutes: 20, importedAt: start)]) == ["photo-02"], "복구한 옛 사진")
        #expect(candidates([try photo("photo-02", minutes: 20, importedAt: later, deleted: true)]) == ["photo-02"], "휴지통의 새 사진")
        #expect(
            candidates([try photo("photo-02", minutes: 20, importedAt: later)], dismissed: later.addingTimeInterval(60)) == ["photo-02"],
            "새 사진과 함께 다시 보인 묶음을 또 다시 추천 안 함으로 함"
        )

        // 늦게 가져온 사진이 다른 다시 추천 안 함 묶음에 있으면 새 묶음에 들어가지 못하니 세지 않는다.
        let other = try photo("photo-02", minutes: 20, importedAt: later)
        let hiddenOther = SimilarLibrary(
            photos: group + [other, try photo("photo-03", minutes: 21, importedAt: later)],
            groups: [SimilarGroup(id: "group-1", stacked: true, coverPhotoId: "photo-46"), SimilarGroup(id: "g2", stacked: true, coverPhotoId: "photo-02")],
            members: members + ["photo-02", "photo-03"].map { SimilarMember(groupId: "g2", photoId: $0, distance: 0, keep: $0 == "photo-02") },
            dismissedGroups: ["group-1": dismissedAt, "g2": later.addingTimeInterval(60)]
        )
        #expect(hiddenOther.candidates(window: 30 * 60).isEmpty)
    }

    /// 다시 열지는 묶음 전체의 시간 범위가 아니라 구성원마다 앞뒤 30분으로 본다. 두 구성원 사이가 멀면 그 가운데 사진으로는 열지 않는다.
    @Test func reopensByEachMemberWindow() throws {
        let photos = try MockLibrary.load().photos
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let dismissedAt = start.addingTimeInterval(86_400)
        func photo(_ id: Photo.ID, minutes: Double, importedAt: Date) throws -> Photo {
            var photo = try reimported(try #require(photos.first { $0.id == id }), at: importedAt)
            photo.takenAtOverride = start.addingTimeInterval(minutes * 60)
            return photo
        }
        // 가운데 사진을 빼서 두 구성원이 90분 떨어진 묶음.
        let group = [try photo("photo-45", minutes: 0, importedAt: start), try photo("photo-46", minutes: 90, importedAt: start)]
        let members = group.map { SimilarMember(groupId: "group-1", photoId: $0.id, distance: 0, keep: $0.id == "photo-46") }
        func candidates(newAt minutes: Double) throws -> Set<Photo.ID> {
            let library = SimilarLibrary(
                photos: group + [try photo("photo-02", minutes: minutes, importedAt: dismissedAt.addingTimeInterval(60))],
                groups: [SimilarGroup(id: "group-1", stacked: true, coverPhotoId: "photo-46")], members: members,
                dismissedGroups: ["group-1": dismissedAt]
            )
            return Set(library.candidates(window: 30 * 60).map(\.id))
        }

        #expect(try candidates(newAt: 45) == ["photo-02"])
        #expect(try candidates(newAt: 110) == ["photo-02", "photo-45", "photo-46"])
    }

    /// 동영상, 스크린샷과 RAW+JPEG의 RAW는 묶지 않는다.
    @Test func picksOnlyStillPhotosAndBundleCovers() throws {
        let photos = try MockLibrary.load().photos
        func changed(_ id: Photo.ID, _ changes: [String: Any]) throws -> Photo {
            var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(photos.first { $0.id == id })) as? [String: Any])
            json.merge(changes) { $1 }
            return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let raw = try changed("photo-02", ["id": "photo-02-raw", "fileName": "IMG_0002.DNG", "mime": "image/x-adobe-dng", "bundleId": "bundle-1"])
        let jpeg = try changed("photo-01", ["bundleId": "bundle-1"])
        let screenshot = try #require(photos.first { $0.kind == .screenshot })
        let video = try #require(photos.first { $0.kind == .video })
        let library = SimilarLibrary(photos: [raw, jpeg, screenshot, video], groups: [], members: [], dismissedGroups: [:])
        #expect(library.candidates(window: 30 * 60).map(\.id) == ["photo-01"])
    }
}

/// 어느 사진에나 같은 특징값을 준다. 시뮬레이터의 Vision 대신 쓴다.
private struct SamePrint: PhotoAnalyzer {
    var step: String { FeaturePrintAnalyzer.step }
    var version: String { FeaturePrintAnalyzer.version }
    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data { FeaturePrintAnalyzer.encode([0, 0]) }
}

private struct SceneImages: AnalysisImageSource {
    func image(for photoId: Photo.ID) async throws -> CGImage? { SyntheticScene.image(seed: 1, width: 64, height: 48) }
}

private func group(_ keep: Photo.ID, _ others: Photo.ID...) -> SimilarUpload.Group {
    SimilarUpload.Group(
        members: [SimilarUpload.Member(photoId: keep, distance: 0, keep: true)]
            + others.map { SimilarUpload.Member(photoId: $0, distance: 0.1, keep: false) }
    )
}

@Suite(.timeLimit(.minutes(1)))
struct MockSimilarGroupsTests {
    /// 끝난 기준: 목데이터 저장소도 서버와 같은 규칙이다. 보낸 사진이 한 장이라도 든 자동 묶음은 보내지 않은 구성원까지 통째로 바꾼다.
    @Test func replacesWholeAutoGroups() async throws {
        let repository = MockPhotoRepository(library: try .load())

        let saved = try await repository.saveSimilarGroups(
            SimilarUpload(photoIds: ["photo-45", "photo-01"], groups: [group("photo-01", "photo-45")]), changeId: PhotoChange.newId()
        )

        #expect(saved.removedGroupIds == ["group-1"])
        #expect(saved.skippedPhotoIds.isEmpty)
        #expect(saved.similarGroups.map(\.coverPhotoId) == ["photo-01"])
        #expect(saved.similarGroups.map(\.origin) == [.auto])
        let members = try await repository.similarMembers()
        #expect(Set(members.map(\.photoId)) == ["photo-01", "photo-45"])
        #expect(try await repository.similarGroups().map(\.id) == saved.similarGroups.map(\.id))
    }

    /// 직접 묶은 묶음, 다시 추천 안 함으로 한 묶음, 휴지통 사진은 넣지 않고 알린다. 넣지 못해 한 장만 남은 묶음은 만들지 않는다.
    @Test func skipsUserGroupsAndTrash() async throws {
        let repository = MockPhotoRepository(library: try .load())
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))
        _ = try await repository.trashPhotos(["photo-02"], confirmedCount: nil, changeId: PhotoChange.newId())

        let saved = try await repository.saveSimilarGroups(
            SimilarUpload(
                photoIds: ["photo-46", "photo-01", "photo-02", "photo-06", "photo-07"],
                groups: [group("photo-46", "photo-01"), group("photo-02", "photo-06", "photo-07")]
            ),
            changeId: PhotoChange.newId()
        )

        #expect(saved.removedGroupIds.isEmpty)
        #expect(Set(saved.skippedPhotoIds) == ["photo-46", "photo-01", "photo-02"])
        // 남길 사진(휴지통)을 넣지 못했으면 남은 것 중 가장 비슷한 것을 남긴다.
        #expect(saved.similarGroups.map(\.coverPhotoId) == ["photo-06"])
        #expect(try await repository.similarGroups().contains { $0.id == "group-1" })
    }

    /// 다시 추천 안 함 뒤에 가져온 사진으로 숨긴 묶음을 바꾸는 규칙. 서버의 `RESURFACED`와 같은 순서를 본다.
    /// `late`의 사진은 첫 다시 추천 안 함보다 한 시간 늦게 가져왔다. 시계는 시험이 옮긴다.
    private func hiding(late: [Photo.ID]) throws -> (MockPhotoRepository, TestClock) {
        let start = Date(timeIntervalSince1970: 1_830_000_000)
        var library = try MockLibrary.load()
        library.photos = try library.photos.map { late.contains($0.id) ? try reimported($0, at: start.addingTimeInterval(3_600)) : $0 }
        let clock = TestClock(start)
        return (MockPhotoRepository(library: library, now: { clock.now }), clock)
    }
    private let seed = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]
    private func save(_ repository: MockPhotoRepository, _ photoIds: [Photo.ID], _ groups: [SimilarUpload.Group]) async throws -> SavedSimilarGroups {
        try await repository.saveSimilarGroups(SimilarUpload(photoIds: photoIds, groups: groups), changeId: PhotoChange.newId())
    }
    private func groupOf(_ repository: MockPhotoRepository, _ photoId: Photo.ID) async throws -> String? {
        try await repository.similarMembers().first { $0.photoId == photoId }?.groupId
    }

    /// 늦게 가져온 사진이 그대로 남는 다른 숨긴 묶음에만 있으면 새 묶음에 들어가지 못하니, 두 묶음 모두 숨긴 채 둔다.
    @Test func laterPhotoInAnotherHiddenGroupDoesNotCount() async throws {
        let (repository, clock) = try hiding(late: ["photo-20", "photo-21", "photo-30"])
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))
        _ = try await save(repository, ["photo-20", "photo-21"], [group("photo-20", "photo-21")])
        let other = try #require(try await groupOf(repository, "photo-20"))
        clock.advance(7_200)
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: other))

        let saved = try await save(repository, seed + ["photo-20", "photo-21", "photo-30"], [group("photo-45", "photo-46", "photo-47", "photo-48", "photo-49", "photo-20", "photo-21")])

        #expect(saved.removedGroupIds.isEmpty)
        #expect(try await groupOf(repository, "photo-45") == "group-1")
        #expect(try await groupOf(repository, "photo-20") == other)
    }

    /// 숨긴 묶음이 둘로 갈려 요청 둘에 걸치면 앞 요청만 와도, 뒤 요청까지 와도 숨긴 채 그대로 둔다. 어느 사진도 묶음을 잃지 않는다.
    @Test func splitHiddenGroupStaysWhole() async throws {
        let (repository, _) = try hiding(late: ["photo-01"])
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))

        let first = try await save(repository, ["photo-45", "photo-46"], [group("photo-46", "photo-45")])
        let second = try await save(repository, ["photo-47", "photo-48", "photo-49", "photo-01"], [group("photo-47", "photo-48", "photo-49", "photo-01")])

        #expect(first.removedGroupIds.isEmpty && second.removedGroupIds.isEmpty)
        for id in seed { #expect(try await groupOf(repository, id) == "group-1") }
        #expect(try await groupOf(repository, "photo-01") == nil)
    }

    /// 숨긴 묶음 둘이 새 사진과 한 새 묶음에 모두 들면 둘 다 함께 바뀐다.
    @Test func linkedHiddenGroupsResurfaceTogether() async throws {
        let (repository, _) = try hiding(late: ["photo-01"])
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-1"))
        _ = try await save(repository, ["photo-20", "photo-21"], [group("photo-20", "photo-21")])
        let other = try #require(try await groupOf(repository, "photo-20"))
        try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: other))

        let saved = try await save(
            repository, seed + ["photo-20", "photo-21", "photo-01"],
            [group("photo-45", "photo-46", "photo-47", "photo-48", "photo-49", "photo-20", "photo-21", "photo-01")]
        )

        #expect(Set(saved.removedGroupIds) == ["group-1", other])
        #expect(saved.similarGroups.count == 1 && saved.similarMembers.count == 8)
    }

    /// 서버가 거절하는 모양(한 사진이 두 묶음, 보내지 않은 사진, 남길 사진이 둘)은 아무것도 바꾸지 않는다.
    @Test func rejectsMalformedUploads() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let malformed = [
            SimilarUpload(photoIds: ["photo-01", "photo-02"], groups: [group("photo-01", "photo-02"), group("photo-02", "photo-01")]),
            SimilarUpload(photoIds: ["photo-01"], groups: [group("photo-01", "photo-02")]),
            SimilarUpload(photoIds: ["photo-01", "photo-02"], groups: [SimilarUpload.Group(members: [
                .init(photoId: "photo-01", distance: 0, keep: true), .init(photoId: "photo-02", distance: 0, keep: true),
            ])]),
        ]
        for upload in malformed {
            await #expect(throws: PhotoRepositoryError.invalidRequest) {
                try await repository.saveSimilarGroups(upload, changeId: PhotoChange.newId())
            }
        }
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-x")) {
            try await repository.saveSimilarGroups(SimilarUpload(photoIds: ["photo-x"], groups: []), changeId: PhotoChange.newId())
        }
        #expect(try await repository.similarGroups().map(\.id) == ["group-1"])
    }
}

@Suite(.timeLimit(.minutes(1)))
struct SimilarSettingsTests {
    /// 고르지 않았거나 모르는 값이면 보통이다. 엄격할수록 기준값이 작다.
    @Test func readsTheChosenLevel() throws {
        let defaults = try #require(UserDefaults(suiteName: "SimilarSettingsTests-\(UUID().uuidString)"))
        #expect(SimilarSettings.level(in: defaults) == .normal)
        defaults.set("loose", forKey: SimilarSettings.levelKey)
        #expect(SimilarSettings.rule(in: defaults).threshold == SimilarSettings.Level.loose.threshold)
        defaults.set("unknown", forKey: SimilarSettings.levelKey)
        #expect(SimilarSettings.level(in: defaults) == .normal)
        let thresholds = SimilarSettings.Level.allCases.map(\.threshold)
        #expect(thresholds == thresholds.sorted())
    }

    /// `origin`이 없는 목데이터와 예전 캐시는 자동 묶음으로 읽는다.
    @Test func groupWithoutOriginIsAuto() throws {
        let old = try APIClient.decoder.decode(SimilarGroup.self, from: Data(#"{"id":"g","stacked":true,"cover_photo_id":"p"}"#.utf8))
        #expect(old.origin == .auto)
        let manual = try APIClient.decoder.decode(
            SimilarGroup.self, from: Data(#"{"id":"g","stacked":true,"cover_photo_id":"p","origin":"manual"}"#.utf8)
        )
        #expect(manual.origin == .manual)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPSaveSimilarGroupsTests {
    /// `POST /similar-groups`가 서버의 모양으로 나가고 답을 읽는다. 답을 못 받은 변경으로 남기지 않는다.
    @Test func sendsWhatTheServerExpects() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        server.on(
            "POST", "/similar-groups",
            .json(200, #"""
            {"change_id":"c","similar_groups":[{"id":"g1","stacked":true,"cover_photo_id":"photo-01","origin":"auto"}],
             "similar_members":[{"group_id":"g1","photo_id":"photo-01","distance":0,"keep":true},{"group_id":"g1","photo_id":"photo-02","distance":0.1,"keep":false}],
             "removed_group_ids":["group-1"],"skipped_photo_ids":["photo-46"]}
            """#),
            .json(409, #"{"error":"photo_purging","photo_ids":["photo-01"]}"#)
        )
        let upload = SimilarUpload(photoIds: ["photo-01", "photo-02", "photo-46"], groups: [group("photo-01", "photo-02")])
        let changeId = PhotoChange.newId()

        let saved = try await repository.saveSimilarGroups(upload, changeId: changeId)

        #expect(saved.similarGroups == [SimilarGroup(id: "g1", stacked: true, coverPhotoId: "photo-01", origin: .auto)])
        #expect(saved.similarMembers.count == 2)
        #expect(saved.removedGroupIds == ["group-1"])
        #expect(saved.skippedPhotoIds == ["photo-46"])
        let sent = try #require(server.writeLog.last)
        #expect(sent.json as NSDictionary == [
            "change_id": changeId,
            "photo_ids": ["photo-01", "photo-02", "photo-46"],
            "groups": [["members": [
                ["photo_id": "photo-01", "distance": 0, "keep": true], ["photo_id": "photo-02", "distance": 0.1, "keep": false],
            ]]],
        ])
        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-01"])) {
            try await repository.saveSimilarGroups(upload, changeId: PhotoChange.newId())
        }
        #expect(try await repository.sender.unsent().isEmpty)
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct SimilarSettingsScreenTests {
    /// 설정 탭에서 고른 기준은 다음 묶기가 읽는 값으로 저장된다.
    @Test func choosingALevelSavesIt() async throws {
        let saved = UserDefaults.standard.string(forKey: SimilarSettings.levelKey)
        defer { UserDefaults.standard.set(saved, forKey: SimilarSettings.levelKey) }
        UserDefaults.standard.removeObject(forKey: SimilarSettings.levelKey)
        let screen = try HostedScreen(SettingsScreen(notifier: .live, homes: HomeLocationStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)))

        #expect(try await screen.find("보통").isSelected)
        try await screen.tap("느슨하게")

        #expect(SimilarSettings.level() == .loose)
        #expect(try await screen.find("느슨하게").isSelected)
    }
}

/// 시험이 옮기는 날과 따로 쓰는 저장소. 쓰기 예산은 UTC 날짜로 센다.
private final class BudgetDay: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_798_502_340)  // 2026-12-29 23:59 UTC
    let defaults: UserDefaults

    init() {
        let name = "SimilarBudget-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
    }

    var now: Date { lock.withLock { date } }
    /// 다음 UTC 날로 넘어간다.
    func nextDay() { lock.withLock { date = date.addingTimeInterval(24 * 60 * 60) } }
}

/// `importedAt`만 바꾼 사진. 값이 `let`이라 JSON으로 다시 만든다.
private func reimported(_ photo: Photo, at importedAt: Date) throws -> Photo {
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(photo)) as? [String: Any])
    json["importedAt"] = importedAt.timeIntervalSinceReferenceDate
    return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
}
