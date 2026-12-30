import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Chaenpics

private func emptyLedger() -> AnalysisLedger {
    AnalysisLedger(file: URL.temporaryDirectory.appending(path: "AnalysisFetchTests-\(UUID().uuidString)/ledger.sqlite"))
}

private func emptyDefaults() -> UserDefaults {
    let name = "AnalysisFetchTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

private func solidImage() -> CGImage {
    let context = CGContext(
        data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 0.5, green: 0.8, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    return context.makeImage()!
}

/// 폰에 받아 둔 썸네일. 받으면(`FakeFetcher`) 생기고, 캐시를 지운 것처럼 뺄 수 있다.
/// `broken`은 받아도 그림이 아니고, `unreadableNow`는 받았는데 그사이 지워졌고, `undecodable`은 형식은 그림인데 풀지 못한다.
private final class SavedFiles: AnalysisImageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: Set<Photo.ID>
    let broken: Set<Photo.ID>
    let unreadableNow: Set<Photo.ID>
    let undecodable: Set<Photo.ID>

    init(_ saved: Set<Photo.ID> = [], broken: Set<Photo.ID> = [], unreadableNow: Set<Photo.ID> = [], undecodable: Set<Photo.ID> = []) {
        self.saved = saved
        self.broken = broken
        self.unreadableNow = unreadableNow
        self.undecodable = undecodable
    }

    func save(_ id: Photo.ID) { lock.withLock { _ = saved.insert(id) } }
    func removeAll() { lock.withLock { saved.removeAll() } }

    func image(for photoId: Photo.ID) async throws -> CGImage? {
        guard lock.withLock({ saved.contains(photoId) }) else { return nil }
        if broken.contains(photoId) { throw AnalysisImageUnreadable() }
        if undecodable.contains(photoId) { throw AnalysisImageUndecoded() }
        return unreadableNow.contains(photoId) ? nil : solidImage()
    }

    func isSaved(_ photoId: Photo.ID) async -> Bool { lock.withLock { saved.contains(photoId) } }
}

/// 받은 사진을 차례로 적는다. `missing`은 서버에 파일이 없고, `stopAfter`장을 받은 뒤에는 서버에 닿지 못한다.
private final class FakeFetcher: AnalysisThumbnailFetcher, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Photo.ID] = []
    let files: SavedFiles
    let missing: Set<Photo.ID>
    let stopAfter: Int

    init(files: SavedFiles, missing: Set<Photo.ID> = [], stopAfter: Int = .max) {
        self.files = files
        self.missing = missing
        self.stopAfter = stopAfter
    }

    var fetched: [Photo.ID] { lock.withLock { calls } }

    func fetchForAnalysis(_ photoId: Photo.ID) async -> ThumbnailFetch {
        let count = lock.withLock { calls.count }
        guard count < stopAfter else { return .stopped }
        lock.withLock { calls.append(photoId) }
        if missing.contains(photoId) { return .missing }
        files.save(photoId)
        return .saved
    }
}

private final class FakeGate: AnalysisFetchGate, @unchecked Sendable {
    private let lock = NSLock()
    private var open: Bool

    init(open: Bool) { self.open = open }

    func set(_ open: Bool) { lock.withLock { self.open = open } }
    func allowsFetching() -> Bool { lock.withLock { open } }
}

/// 비슷한 사진 계산 두 가지와 같은 이름의 가짜 계산. 시뮬레이터에는 특징값 계산이 없어 이름만 빌린다. `failing`의 사진은 늘 실패한다.
private struct NamedAnalyzer: PhotoAnalyzer {
    let step: String
    var version = "1"
    var failing: Set<Photo.ID> = []

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        if failing.contains(photoId) { throw Failed() }
        return Data(photoId.utf8)
    }

    struct Failed: Error {}
}

/// 선명도 계산 자리에 올릴 수 있는 점수를 적는다.
private struct Sharp: PhotoAnalyzer {
    let step = SharpnessAnalyzer.step
    let version = SharpnessAnalyzer.version

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data { SharpnessAnalyzer.encode(100) }
}

private final class SentScores: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }
    func add(_ count: Int) { lock.withLock { total += count } }
}

/// 테스트가 옮기는 시계. 계산 실패는 하루에 한 번만 센다.
private final class FailureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_798_502_340)  // 2026-12-29 23:59 UTC

    var now: Date { lock.withLock { date } }
    func nextDay() { lock.withLock { date = date.addingTimeInterval(24 * 60 * 60) } }
    func later(minutes: Double) { lock.withLock { date = date.addingTimeInterval(minutes * 60) } }
}

/// 목록을 몇 번 읽었는지 센다. 차례마다 한 번 읽는다.
private final class PlanReads: @unchecked Sendable {
    private let lock = NSLock()
    private var reads = 0
    var count: Int { lock.withLock { reads } }
    func read() { lock.withLock { reads += 1 } }
}

private let similarAnalyzers: [any PhotoAnalyzer] = [
    NamedAnalyzer(step: FeaturePrintAnalyzer.step), NamedAnalyzer(step: SharpnessAnalyzer.step),
]

@Suite(.timeLimit(.minutes(1)))
struct FetchGateTests {
    private let wifi = DeviceFetchGate.Conditions(
        isOffCellular: true, isExpensive: false, isConstrained: false, isLowPower: false, thermal: .nominal, freeBytes: 5_000_000_000
    )

    /// 끝난 기준: Wi-Fi(VPN을 켠 것 포함)일 때만 받는다. 셀룰러, 핫스팟(요금이 드는 Wi-Fi), 저데이터 모드, 저전력 모드, 폰이 뜨거울 때,
    /// 남은 공간이 5GB보다 적거나 잴 수 없을 때는 멈춘다.
    @Test func fetchesOnlyOnFreeWiFiWhenThePhoneIsCalm() {
        #expect(DeviceFetchGate.allows(wifi))
        var fair = wifi
        fair.thermal = .fair
        #expect(DeviceFetchGate.allows(fair))

        var cellular = wifi
        cellular.isOffCellular = false
        // VPN을 켠 셀룰러는 터널로 보여도 요금이 드는 길이다.
        var cellularVPN = wifi
        cellularVPN.isExpensive = true
        var hotspot = wifi
        hotspot.isExpensive = true
        var lowData = wifi
        lowData.isConstrained = true
        var lowPower = wifi
        lowPower.isLowPower = true
        var hot = wifi
        hot.thermal = .serious
        var critical = wifi
        critical.thermal = .critical
        var lowDisk = wifi
        lowDisk.freeBytes = 4_999_999_999
        var unknownDisk = wifi
        unknownDisk.freeBytes = nil
        for blocked in [cellular, cellularVPN, hotspot, lowData, lowPower, hot, critical, lowDisk, unknownDisk] {
            #expect(!DeviceFetchGate.allows(blocked))
        }
    }

    /// 하루 한도는 UTC 0시에 다시 찬다(Cloudflare 한도와 같다). 서울 시각으로는 오전 9시다.
    @Test func allowanceRefillsAtUTCMidnight() {
        let defaults = emptyDefaults()
        let clock = Clock(Date(timeIntervalSince1970: 1_798_502_340))  // 2026-12-29 23:59 UTC
        let allowance = DailyAllowance(key: "test", limit: 10, defaults: defaults) { clock.now }
        allowance.use(7)
        #expect(allowance.remaining == 3)
        allowance.use(5)
        #expect(allowance.remaining == 0)

        clock.now = clock.now.addingTimeInterval(59)
        #expect(allowance.remaining == 0)
        clock.now = clock.now.addingTimeInterval(1)  // 2026-12-30 00:00 UTC
        #expect(allowance.remaining == 10)
        // 앱을 다시 켜도 같은 날 쓴 양을 기억한다.
        allowance.use(4)
        #expect(DailyAllowance(key: "test", limit: 10, defaults: defaults) { clock.now }.remaining == 6)
    }

    /// 쓰기 예산은 요청 하나를 통째로 떼어 둔다. 모자라면 아무것도 떼지 않는다. 남길 몫이 있으면 그만큼 덜 쓴다.
    /// 그날 처음이면 예산보다 큰 요청도 들어간다. 돌려받아도 0 밑으로 내려가지 않는다.
    @Test func writeBudgetTakesWholeRequests() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_502_340))
        let budget = DailyAllowance(key: "rows", limit: 100, defaults: emptyDefaults()) { clock.now }
        #expect(budget.take(150) != nil)
        #expect(budget.take(1) == nil)
        clock.now = clock.now.addingTimeInterval(60)
        let first = try #require(budget.take(60))
        #expect(budget.take(30, keeping: 20) == nil)
        #expect(budget.remaining == 40)
        #expect(budget.take(20, keeping: 20) != nil)
        #expect(budget.take(1, keeping: 20) == nil)
        #expect(budget.take(20) != nil)
        budget.giveBack(first)
        #expect(budget.remaining == 60)
        budget.use(-500)
        #expect(budget.remaining == 100)
    }

    /// 자정 전에 떼어 두고 자정 뒤에 돌려받으면 새 날의 예산은 그대로다. 새 날에는 그 요청이 쓰지 않았다.
    @Test func refundAfterMidnightLeavesTheNewDayAlone() throws {
        let clock = Clock(Date(timeIntervalSince1970: 1_798_502_340))  // 2026-12-29 23:59 UTC
        let budget = DailyAllowance(key: "rows", limit: 100, defaults: emptyDefaults()) { clock.now }
        let before = try #require(budget.take(30))
        clock.now = clock.now.addingTimeInterval(60)
        #expect(budget.take(10) != nil)

        budget.giveBack(before)

        #expect(budget.remaining == 90)
    }

    /// 서버가 4xx로 답하면 아무것도 쓰지 않았다. 답을 못 받았거나 5xx면 썼을 수 있다.
    @Test func onlyARefusalWroteNothing() {
        #expect(WriteBudget.wroteNothing(PhotoRepositoryError.invalidRequest))
        #expect(WriteBudget.wroteNothing(PhotoRepositoryError.photoNotFound("p")))
        #expect(WriteBudget.wroteNothing(APIError.server(status: 404, code: "route_not_found")))
        #expect(!WriteBudget.wroteNothing(APIError.unreachable(.timedOut)))
        #expect(!WriteBudget.wroteNothing(APIError.unreachable(.networkConnectionLost)))
        // 본문을 읽지 못한 답은 상태로 가른다. 4xx는 거절, 2xx(쓴 뒤 해석 실패)와 5xx는 썼을 수 있다.
        #expect(WriteBudget.wroteNothing(APIError.invalidResponse(status: 400)))
        #expect(WriteBudget.wroteNothing(APIError.invalidResponse(status: 413)))
        #expect(!WriteBudget.wroteNothing(APIError.invalidResponse(status: 503)))
        #expect(!WriteBudget.wroteNothing(URLError(.timedOut)))
        // 서버에 닿기 전에 실패했거나 보내기 전에 멈췄다.
        for code in [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed] {
            #expect(WriteBudget.wroteNothing(APIError.unreachable(code)))
            #expect(WriteBudget.wroteNothing(URLError(code)))
        }
        #expect(WriteBudget.wroteNothing(LibraryOutdated()))
        #expect(WriteBudget.wroteNothing(ListChanged()))
        #expect(!WriteBudget.wroteNothing(APIError.server(status: 500, code: "internal")))
        #expect(!WriteBudget.wroteNothing(APIError.invalidResponse(status: 200)))
        #expect(!WriteBudget.wroteNothing(CancellationError()))
    }

    private final class Clock: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AnalysisPlanTests {
    /// 덩어리의 사진을 다 계산해야 묶어 올리니, 남은 사진이 적은 덩어리부터 같은 덩어리의 사진을 이어서 받는다. 덩어리 밖의 사진은 뒤에 받는다.
    @Test func fetchesSessionsThatAreNearlyDoneFirst() {
        let plan = AnalysisPlan(photoIds: ["a1", "a2", "a3", "b1", "b2", "c1", "v1"], sessions: [["a1", "a2", "a3"], ["b1", "b2"], ["c1"]])
        #expect(plan.fetchOrder(["v1", "a1", "a2", "a3", "b2", "c1"]) == ["b2", "c1", "a1", "a2", "a3", "v1"])
        #expect(plan.similarPhotoIds == ["a1", "a2", "a3", "b1", "b2", "c1"])
    }

    /// 묶는 사진만 덩어리에 넣고, 동영상처럼 묶지 않는 사진은 뒤에 둔다. 얼굴과 흐림은 그 사진들도 계산한다.
    @Test func plansSimilarCandidatesBeforeOtherPhotos() async throws {
        let library = try await SimilarLibrary.load(from: MockPhotoRepository(library: try .load()))
        let plan = AnalysisPlan.make(library, window: 30 * 60)
        let candidates = Set(library.candidates(window: 30 * 60).map(\.id))
        #expect(Set(plan.similarPhotoIds) == candidates)
        #expect(Array(plan.photoIds.prefix(candidates.count)) == plan.similarPhotoIds)
        #expect(Set(plan.photoIds) == Set(library.photos.map(\.id)))
        #expect(library.photos.contains { !candidates.contains($0.id) })
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AnalysisFetchTests {
    private let plan = AnalysisPlan(photoIds: ["a1", "a2", "b1", "v1"], sessions: [["a1", "a2"], ["b1"]])

    private func runner(
        _ queue: AnalysisQueue, fetcher: FakeFetcher, gate: FakeGate = FakeGate(open: true), limit: Int = 100,
        defaults: UserDefaults = emptyDefaults(), rest: Duration? = nil, reads: PlanReads = PlanReads()
    ) -> AnalysisRunner {
        let fetching = AnalysisRunner.Fetching(
            fetcher: fetcher, gate: gate, allowance: DailyAllowance(key: "fetch", limit: limit, defaults: defaults), interval: .zero
        )
        let plan = plan
        return AnalysisRunner(queue: queue, fetching: fetching, rest: rest) {
            reads.read()
            return plan
        }
    }

    /// 끝난 기준: 그리드에서 보지 않은 사진도 계산한다. 폰에 있는 썸네일을 먼저 쓰고, 없는 것만 받는다.
    /// 서버에 파일이 없는 사진은 계산할 수 없다고 적어 남은 수에서 빼고, 다시 받지 않는다.
    @Test func fetchesWhatTheGridNeverShowed() async throws {
        let ledger = emptyLedger()
        let files = SavedFiles(["a2"])
        let fetcher = FakeFetcher(files: files, missing: ["b1"])
        let queue = AnalysisQueue(ledger: ledger, images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: fetcher)
        runner.resume()
        let report = try #require(await runner.finished())

        #expect(fetcher.fetched == ["a1", "b1", "v1"])
        #expect(Set(report.analyzed) == ["a1", "a2", "v1"])
        #expect(runner.progress.similarRemaining == 0)
        #expect(await ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion) == ["b1"])

        // 다시 열어도 받을 것이 없다.
        let again = FakeFetcher(files: files)
        let next = self.runner(queue, fetcher: again)
        next.resume()
        _ = await next.finished()
        #expect(again.fetched.isEmpty)
        #expect(next.progress.similarRemaining == 0)
    }

    /// 끝난 기준: 계산을 마친 사진은 캐시에서 썸네일이 지워져도 다시 받지 않는다. 장부에 끝났다고 적혀 있다.
    @Test func doesNotFetchAgainAfterTheCacheDropsFiles() async throws {
        let files = SavedFiles()
        let queue = AnalysisQueue(ledger: emptyLedger(), images: files, analyzers: similarAnalyzers)
        let first = runner(queue, fetcher: FakeFetcher(files: files))
        first.resume()
        _ = await first.finished()

        files.removeAll()
        let fetcher = FakeFetcher(files: files)
        let second = runner(queue, fetcher: fetcher)
        second.resume()
        _ = await second.finished()
        #expect(fetcher.fetched.isEmpty)
    }

    /// 받으면 안 될 때(셀룰러 같은)는 받지 않고, 남은 수는 그대로 보인다.
    @Test func closedGateLeavesTheRestCounted() async throws {
        let files = SavedFiles(["a1"])
        let fetcher = FakeFetcher(files: files)
        let queue = AnalysisQueue(ledger: emptyLedger(), images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: fetcher, gate: FakeGate(open: false))
        runner.resume()
        let report = try #require(await runner.finished())

        #expect(fetcher.fetched.isEmpty)
        #expect(report.analyzed.count == 2)
        // a2, b1. 덩어리 밖의 v1은 세지 않는다.
        #expect(runner.progress.similarRemaining == 2)
    }

    /// 하루에 받는 양을 넘지 않는다. 앱을 다시 열어도 같은 날이면 더 받지 않는다. 서버에 닿지 못하면 그 차례의 받기를 멈춘다.
    @Test func stopsAtTheDailyLimitAndWhenUnreachable() async throws {
        let defaults = emptyDefaults()
        let files = SavedFiles()
        let queue = AnalysisQueue(ledger: emptyLedger(), images: files, analyzers: similarAnalyzers)
        let fetcher = FakeFetcher(files: files)
        let first = runner(queue, fetcher: fetcher, limit: 2, defaults: defaults)
        first.resume()
        _ = await first.finished()
        #expect(fetcher.fetched == ["b1", "a1"])

        let reopened = FakeFetcher(files: files)
        let second = runner(queue, fetcher: reopened, limit: 2, defaults: defaults)
        second.resume()
        _ = await second.finished()
        #expect(reopened.fetched.isEmpty)

        let unreachable = FakeFetcher(files: files, stopAfter: 0)
        let third = runner(queue, fetcher: unreachable, limit: 10, defaults: emptyDefaults())
        third.resume()
        _ = await third.finished()
        #expect(third.progress.similarRemaining == 1)
    }

    /// 끝난 기준: 쓰기 예산이 다 찬 날에도 썸네일 받기와 계산은 이어지고 올리기만 쉰다. 썸네일 받기는 D1에 쓰지 않는다.
    @Test func fullWriteBudgetStillFetchesAndAnalyzes() async throws {
        let files = SavedFiles()
        let fetcher = FakeFetcher(files: files)
        let ledger = emptyLedger()
        let queue = AnalysisQueue(ledger: ledger, images: files, analyzers: [NamedAnalyzer(step: FeaturePrintAnalyzer.step), Sharp()])
        let budget = DailyAllowance(key: "rows", limit: 100, defaults: emptyDefaults())
        budget.use(100)
        let sent = SentScores()
        let blur = BlurScoreUploader(ledger: ledger, budget: budget) { scores in
            sent.add(scores.count)
            return scores
        }
        let fetching = AnalysisRunner.Fetching(
            fetcher: fetcher, gate: FakeGate(open: true), allowance: DailyAllowance(key: "fetch", limit: 100, defaults: emptyDefaults()),
            interval: .zero
        )
        let plan = plan
        let runner = AnalysisRunner(queue: queue, blur: blur, fetching: fetching) { plan }
        runner.resume()
        let report = try #require(await runner.finished())

        #expect(Set(fetcher.fetched) == ["a1", "a2", "b1", "v1"])
        #expect(Set(report.analyzed) == ["a1", "a2", "b1", "v1"])
        #expect(sent.count == 0)
        #expect(await blur.upload() == BlurUploadReport(isDeferred: true))
    }

    /// 받았는데 그림이 아닌 파일은 계산할 수 없다고 적어 영원히 남지 않게 한다.
    @Test func brokenDownloadIsNotCountedForever() async throws {
        let ledger = emptyLedger()
        let files = SavedFiles(broken: ["b1"])
        let queue = AnalysisQueue(ledger: ledger, images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: FakeFetcher(files: files))
        runner.resume()
        _ = await runner.finished()
        #expect(runner.progress.similarRemaining == 0)
        #expect(await ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion) == ["b1"])
    }

    /// 끝난 기준: 받을 수 없는 동안(셀룰러 같은)은 목록과 장부를 다시 훑지 않고 받을 수 있는지만 본다.
    /// 받을 수 있게 되면 그사이 그리드가 받은 썸네일까지 계산하고, 다 하면 멈춘다.
    @Test func waitsWithoutRescanningUntilItCanFetch() async throws {
        let files = SavedFiles(["a1", "a2", "v1"])
        let fetcher = FakeFetcher(files: files)
        let gate = FakeGate(open: false)
        let reads = PlanReads()
        let queue = AnalysisQueue(ledger: emptyLedger(), images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: fetcher, gate: gate, rest: .milliseconds(10), reads: reads)
        runner.resume()
        while runner.progress.similarRemaining != 1 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(reads.count == 1)

        files.save("b1")
        gate.set(true)
        let report = try #require(await runner.finished())
        #expect(Set(report.analyzed) == ["a1", "a2", "b1", "v1"])
        #expect(fetcher.fetched.isEmpty)
        #expect(runner.progress.similarRemaining == 0)
    }

    /// 끝난 기준: 받았는데 지금 읽지 못한 사진(그사이 캐시가 지움, 메모리가 모자람)은 계산할 수 없다고 적지 않는다.
    /// 이번에는 다시 받지 않고, 다음에 앱을 열 때 다시 해 본다. 남은 수에는 남는다.
    @Test func unreadableForNowIsRetriedNextTime() async throws {
        let ledger = emptyLedger()
        let files = SavedFiles(unreadableNow: ["b1"])
        let fetcher = FakeFetcher(files: files)
        let queue = AnalysisQueue(ledger: ledger, images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: fetcher, rest: .milliseconds(10))
        runner.resume()
        _ = await runner.finished()

        #expect(fetcher.fetched.filter { $0 == "b1" }.count == 1)
        #expect(await ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion).isEmpty)
        #expect(runner.progress.similarRemaining == 1)
    }

    /// 끝난 기준: 폰에서 계산이 늘 실패하는 사진은 사흘 이어서 실패하면 그 계산을 끝난 것으로 본다.
    /// 그 전까지는 남은 수에 남고, 그 뒤에는 빠진다. 한 번 열 때는 한 번만 해 본다.
    @Test func analysisThatAlwaysFailsEndsAfterThreeDays() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        let files = SavedFiles(["a1", "a2", "b1", "v1"])
        let analyzers: [any PhotoAnalyzer] = [
            NamedAnalyzer(step: FeaturePrintAnalyzer.step, failing: ["b1"]), NamedAnalyzer(step: SharpnessAnalyzer.step),
        ]
        let queue = AnalysisQueue(ledger: ledger, images: files, analyzers: analyzers) { clock.now }
        for day in 1...AnalysisQueue.failureLimit {
            let runner = runner(queue, fetcher: FakeFetcher(files: files), rest: .milliseconds(10))
            runner.resume()
            let report = try #require(await runner.finished())
            #expect(report.failed == ["b1"])
            #expect(runner.progress.similarRemaining == (day < AnalysisQueue.failureLimit ? 1 : 0))
            clock.nextDay()
        }
        #expect(await ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AnalysisFailureTests {
    private let failStep = AnalysisQueue.failureStep(FeaturePrintAnalyzer.step)

    private func queue(
        _ ledger: AnalysisLedger, _ clock: FailureClock, failing: Bool, version: String = "1", files: SavedFiles = SavedFiles(["p1"]),
        face: Bool = false
    ) -> AnalysisQueue {
        var analyzers: [any PhotoAnalyzer] = [
            NamedAnalyzer(step: FeaturePrintAnalyzer.step, version: version, failing: failing ? ["p1"] : []),
            NamedAnalyzer(step: SharpnessAnalyzer.step),
        ]
        if face { analyzers.append(NamedAnalyzer(step: FaceDetectAnalyzer.step, failing: ["p1"])) }
        return AnalysisQueue(ledger: ledger, images: files, analyzers: analyzers) { clock.now }
    }

    private func failures(_ ledger: AnalysisLedger, step: String = AnalysisQueue.failureStep(FeaturePrintAnalyzer.step)) async -> Int? {
        await ledger.results(step: step, version: "1")["p1"].flatMap(AnalysisQueue.Failure.init)?.count
    }

    /// 끝난 기준: 실패, 실패, 성공이면 센 것을 지운다. 그 뒤 실패, 실패가 와도 이어서 세 번이 아니라 빠지지 않는다.
    @Test func successInBetweenKeepsThePhoto() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        for _ in 0..<2 {
            _ = await queue(ledger, clock, failing: true).run(["p1"])
            clock.nextDay()
        }
        #expect(await failures(ledger) == 2)
        _ = await queue(ledger, clock, failing: false).run(["p1"])
        #expect(await failures(ledger) == nil)

        // 다시 계산할 일(버전 변경)이 생겨 두 번 더 실패해도 아직 남는다.
        for _ in 0..<2 {
            clock.nextDay()
            _ = await queue(ledger, clock, failing: true, version: "2").run(["p1"])
        }
        #expect(await queue(ledger, clock, failing: true, version: "2").pending(["p1"]) == ["p1"])
    }

    /// 끝난 기준: 같은 날 여러 번 실패해도 한 번만 센다. 뜨겁거나 메모리가 빠듯한 몇 분에 다 차지 않는다.
    @Test func sameDayCountsOnce() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        for _ in 0..<5 {
            _ = await queue(ledger, clock, failing: true).run(["p1"])
            clock.later(minutes: 0.1)
        }
        #expect(await failures(ledger) == 1)
        #expect(await queue(ledger, clock, failing: true).pending(["p1"]) == ["p1"])

        for _ in 0..<2 {
            clock.nextDay()
            _ = await queue(ledger, clock, failing: true).run(["p1"])
        }
        #expect(await failures(ledger) == 3)
        #expect(await queue(ledger, clock, failing: true).pending(["p1"]).isEmpty)
    }

    /// 끝난 기준: 끝난 것으로 본 계산도 버전을 올리면 다시 한다.
    @Test func newVersionTriesAgain() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        for _ in 0..<AnalysisQueue.failureLimit {
            _ = await queue(ledger, clock, failing: true).run(["p1"])
            clock.nextDay()
        }
        #expect(await queue(ledger, clock, failing: true).pending(["p1"]).isEmpty)

        let next = queue(ledger, clock, failing: false, version: "2")
        #expect(await next.pending(["p1"]) == ["p1"])
        _ = await next.run(["p1"])
        #expect(await ledger.done(step: FeaturePrintAnalyzer.step, version: "2") == ["p1"])
    }

    /// 끝난 기준: 얼굴 계산만 실패해도 특징값과 선명도는 계산해 적는다. 실패는 얼굴 계산의 이름으로 센다.
    @Test func faceFailureStillRunsTheOthers() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        let queue = queue(ledger, clock, failing: false, face: true)
        _ = await queue.run(["p1"])

        #expect(await ledger.done(step: FeaturePrintAnalyzer.step, version: "1") == ["p1"])
        #expect(await ledger.done(step: SharpnessAnalyzer.step, version: "1") == ["p1"])
        #expect(await failures(ledger, step: AnalysisQueue.failureStep(FaceDetectAnalyzer.step)) == 1)
        #expect(await failures(ledger) == nil)
        #expect(await queue.pending(["p1"], steps: [FeaturePrintAnalyzer.step, SharpnessAnalyzer.step]).isEmpty)
        #expect(await queue.pending(["p1"]) == ["p1"])
    }

    /// 끝난 기준: 형식은 그림인데 풀지 못한 썸네일도 같은 날 한 번만 세고, 사흘이면 끝난 것으로 본다. 1분마다 다시 돌지 않는다.
    @Test func undecodableThumbnailCountsLikeAFailure() async throws {
        let ledger = emptyLedger()
        let clock = FailureClock()
        let files = SavedFiles(["p1"], undecodable: ["p1"])
        for _ in 0..<2 {
            let report = await queue(ledger, clock, failing: false, files: files).run(["p1"])
            #expect(report.failed == ["p1"])
            #expect(report.waiting.isEmpty)
        }
        #expect(await failures(ledger) == 1)
        #expect(await failures(ledger, step: AnalysisQueue.failureStep(SharpnessAnalyzer.step)) == 1)
        for _ in 0..<2 {
            clock.nextDay()
            _ = await queue(ledger, clock, failing: false, files: files).run(["p1"])
        }
        #expect(await queue(ledger, clock, failing: false, files: files).pending(["p1"]).isEmpty)
        #expect(await ledger.done(step: AnalysisQueue.unreadableStep, version: AnalysisQueue.unreadableVersion).isEmpty)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AnalysisThumbnailFetchTests {
    /// 서버의 답마다 어떻게 되는지. 정말 없는 것(404)만 `missing`이라 계산할 수 없다고 적고,
    /// 다시 하면 될 수 있는 것(로그인 풀림, 서버 오류, 끊김, 취소, 디스크에 쓰지 못함)은 `stopped`로 이번 받기만 멈춘다.
    @Test(arguments: [
        ("받음", ThumbnailFetch.saved),
        ("R2에 파일 없음 404", .missing),
        ("서버에 사진 없음 404", .missing),
        ("로그인 풀림 401", .stopped),
        ("서버 오류 503", .stopped),
        ("서버 오류 500", .stopped),
        ("연결 끊김", .stopped),
        ("인터넷 없음", .stopped),
        ("취소", .stopped),
        ("디스크에 쓰지 못함", .stopped),
    ])
    func sortsServerAnswers(_ answer: String, _ expected: ThumbnailFetch) async throws {
        let jpeg = try #require(UIImage(cgImage: solidImage()).jpegData(compressionQuality: 0.8))
        let host = FakeServer.start { request in
            let toR2 = FakeServer.Reply.redirect(to: URL(string: "http://r2.\(request.url!.host()!.replacing("r2.", with: ""))/bucket/thumb.jpg")!)
            let onR2 = request.url!.host()!.hasPrefix("r2.")
            switch answer {
            case "받음", "디스크에 쓰지 못함": return onR2 ? .file(200, contentType: "image/jpeg", jpeg) : toR2
            case "R2에 파일 없음 404":
                return onR2 ? .file(404, contentType: "application/xml", Data("<Error><Code>NoSuchKey</Code></Error>".utf8)) : toR2
            case "서버에 사진 없음 404": return .json(404, #"{"error":"photo_not_found","photo_ids":["p1"]}"#)
            case "로그인 풀림 401": return .json(401, #"{"error":"unauthorized"}"#)
            case "서버 오류 503": return .json(503, #"{"error":"unavailable"}"#)
            case "서버 오류 500": return .file(500, contentType: "text/plain", Data("oops".utf8))
            case "연결 끊김": return .drop(.networkConnectionLost)
            case "인터넷 없음": return .drop(.notConnectedToInternet)
            default: return .drop(.cancelled)
            }
        }
        let directory = URL.temporaryDirectory.appending(path: "AnalysisThumbnailFetch-\(host)", directoryHint: .isDirectory)
        let files = PhotoFileCache(directory: directory)
        if answer == "디스크에 쓰지 못함" {
            // 썸네일 폴더 자리에 파일이 있어 폴더를 만들지 못한다. 디스크가 가득 찼을 때와 같은 갈래(쓰기 오류)다.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data().write(to: directory.appending(path: PhotoFileCache.File.thumbSm.rawValue))
        }
        let repository = makeRepository(host: host, files: files)

        #expect(await repository.fetchForAnalysis("p1") == expected)
        if expected == .saved {
            #expect(files.existing("p1", sha256: testContentHash("p1"), .thumbSm) != nil)
        }
    }

    /// 받아 둔 목록에 없는 사진은 어느 파일인지 몰라 묻지 않는다.
    @Test func unknownPhotoIsNotAsked() async throws {
        let host = FakeServer.start { _ in .json(500, "{}") }
        let repository = makeRepository(host: host, contentHash: { _ in nil })
        #expect(await repository.fetchForAnalysis("p1") == .unknown)
        #expect(FakeServer.requests(host).isEmpty)
    }
}
