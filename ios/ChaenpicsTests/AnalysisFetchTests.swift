import CoreGraphics
import Foundation
import Testing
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

/// 폰에 받아 둔 썸네일. 받으면(`FakeFetcher`) 생기고, 캐시를 지운 것처럼 뺄 수 있다. `broken`은 받아도 그림이 아니다.
private final class SavedFiles: AnalysisImageSource, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: Set<Photo.ID>
    let broken: Set<Photo.ID>

    init(_ saved: Set<Photo.ID> = [], broken: Set<Photo.ID> = []) {
        self.saved = saved
        self.broken = broken
    }

    func save(_ id: Photo.ID) { lock.withLock { _ = saved.insert(id) } }
    func removeAll() { lock.withLock { saved.removeAll() } }

    func image(for photoId: Photo.ID) async throws -> CGImage? {
        lock.withLock { saved.contains(photoId) && !broken.contains(photoId) } ? solidImage() : nil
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

/// 비슷한 사진 계산 두 가지와 같은 이름의 가짜 계산. 시뮬레이터에는 특징값 계산이 없어 이름만 빌린다.
private struct NamedAnalyzer: PhotoAnalyzer {
    let step: String
    var version = "1"

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data { Data(photoId.utf8) }
}

private let similarAnalyzers: [any PhotoAnalyzer] = [
    NamedAnalyzer(step: FeaturePrintAnalyzer.step), NamedAnalyzer(step: SharpnessAnalyzer.step),
]

@Suite(.timeLimit(.minutes(1)))
struct FetchGateTests {
    private let wifi = DeviceFetchGate.Conditions(isOffCellular: true, isExpensive: false, isConstrained: false, isLowPower: false, thermal: .nominal)

    /// 끝난 기준: Wi-Fi(VPN을 켠 것 포함)일 때만 받는다. 셀룰러, 핫스팟(요금이 드는 Wi-Fi), 저데이터 모드, 저전력 모드, 폰이 뜨거울 때는 멈춘다.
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
        for blocked in [cellular, cellularVPN, hotspot, lowData, lowPower, hot, critical] {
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
        let candidates = Set(library.candidates.map(\.id))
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
        defaults: UserDefaults = emptyDefaults(), rest: Duration? = nil
    ) -> AnalysisRunner {
        let fetching = AnalysisRunner.Fetching(
            fetcher: fetcher, gate: gate, allowance: DailyAllowance(key: "fetch", limit: limit, defaults: defaults), interval: .zero
        )
        let plan = plan
        return AnalysisRunner(queue: queue, fetching: fetching, rest: rest) { plan }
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

    /// 끝난 기준: 앱이 앞에 있는 동안 그리드가 받은 썸네일도 쉬었다가 다시 보고 계산한다. 다 하면 멈춘다.
    @Test func picksUpThumbnailsTheGridSavedMeanwhile() async throws {
        let files = SavedFiles(["a1", "a2", "v1"])
        let fetcher = FakeFetcher(files: files)
        let gate = FakeGate(open: false)
        let queue = AnalysisQueue(ledger: emptyLedger(), images: files, analyzers: similarAnalyzers)
        let runner = runner(queue, fetcher: fetcher, gate: gate, rest: .milliseconds(20))
        runner.resume()
        while runner.progress.similarRemaining != 1 { try await Task.sleep(for: .milliseconds(5)) }

        files.save("b1")
        let report = try #require(await runner.finished())
        #expect(Set(report.analyzed) == ["a1", "a2", "b1", "v1"])
        #expect(fetcher.fetched.isEmpty)
        #expect(runner.progress.similarRemaining == 0)
    }
}
