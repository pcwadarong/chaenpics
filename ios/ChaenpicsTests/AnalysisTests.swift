import CoreGraphics
import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 테스트마다 비어 있는 장부. 앱을 다시 켠 것처럼 같은 파일로 장부를 다시 만든다.
private func emptyLedger() -> AnalysisLedger {
    AnalysisLedger(file: URL.temporaryDirectory.appending(path: "AnalysisTests-\(UUID().uuidString)/ledger.sqlite"))
}

private func solidImage(width: Int = 4, height: Int = 4) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: 0.5, green: 0.8, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// 그린 단색 그림을 준다. `missing`의 사진은 썸네일이 없는 것처럼 nil이다.
private struct DrawnImages: AnalysisImageSource {
    var missing: Set<Photo.ID> = []

    func image(for photoId: Photo.ID) async throws -> CGImage? {
        missing.contains(photoId) ? nil : solidImage()
    }
}

/// 부른 사진을 차례로 적고 사진 id를 값으로 돌려준다.
/// `gate`를 주면 부를 때마다 열릴 때까지 기다린다. `spin`을 주면 그동안 스레드를 놓지 않고 계산하는 척한다.
/// `ignoresCancel`이면 취소돼도 문이 열릴 때까지 나오지 않는다. 중간에 멈추지 못하는 Vision 호출처럼.
private final class FakeAnalyzer: PhotoAnalyzer, @unchecked Sendable {
    let step: String
    let version: String
    let gate: Gate?
    let spin: Duration
    let ignoresCancel: Bool
    private let lock = NSLock()
    private var calls: [Photo.ID] = []
    private var ranOnMain = false
    private var running = 0
    private var mostRunning = 0

    init(step: String = "fake", version: String = "1", gate: Gate? = nil, spin: Duration = .zero, ignoresCancel: Bool = false) {
        self.step = step
        self.version = version
        self.gate = gate
        self.spin = spin
        self.ignoresCancel = ignoresCancel
    }

    var called: [Photo.ID] { lock.withLock { calls } }
    var didRunOnMain: Bool { lock.withLock { ranOnMain } }
    /// 한꺼번에 계산하던 가장 많은 수.
    var mostAtOnce: Int { lock.withLock { mostRunning } }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        let onMain = Self.isMainThread()
        lock.withLock {
            calls.append(photoId)
            ranOnMain = ranOnMain || onMain
            running += 1
            mostRunning = max(mostRunning, running)
        }
        defer { lock.withLock { running -= 1 } }
        if let gate {
            // 새 Task는 부른 쪽의 취소를 물려받지 않는다.
            if ignoresCancel { _ = await Task { await gate.enter() }.value } else { _ = await gate.enter() }
        }
        if spin > .zero {
            let clock = ContinuousClock()
            let end = clock.now + spin
            while clock.now < end {}
        }
        try Task.checkCancellation()
        return Data(photoId.utf8)
    }

    private static func isMainThread() -> Bool { Thread.isMainThread }
}

@Suite(.timeLimit(.minutes(1)))
struct AnalysisQueueTests {
    let ids = ["p1", "p2", "p3", "p4", "p5"]

    /// 끝난 기준: 앱을 다시 열면 이어서 한다. 세 번째 사진을 계산하다 끊기면 앞의 둘만 남고, 새 큐는 셋째부터 한다.
    @Test func newQueueContinuesFromWhereItWasCut() async throws {
        let ledger = emptyLedger()
        let gate = Gate()
        let first = FakeAnalyzer(gate: gate)
        let queue = AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [first])
        let ids = ids
        let run = Task { await queue.run(ids) }
        await gate.open(1)
        await gate.open(2)
        await gate.waitForCalls(3)
        run.cancel()
        let cut = await run.value

        #expect(cut.analyzed == ["p1", "p2"])
        #expect(cut.isCancelled)

        // 앱을 다시 켠 것처럼 장부와 큐를 새로 만든다.
        let second = FakeAnalyzer()
        let reopened = AnalysisLedger(file: ledger.file)
        let resumed = await AnalysisQueue(ledger: reopened, images: DrawnImages(), analyzers: [second]).run(ids)

        #expect(second.called == ["p3", "p4", "p5"])
        #expect(resumed.analyzed == ["p3", "p4", "p5"])
        #expect(await reopened.done(step: "fake", version: "1") == Set(ids))
        #expect(await reopened.result(for: "p4", step: "fake", version: "1") == Data("p4".utf8))
    }

    /// 계산 방법(버전)이 바뀌면 끝낸 사진도 다시 한다. 다른 계산의 장부는 그대로다.
    @Test func changedVersionAnalyzesAgain() async throws {
        let ledger = emptyLedger()
        let other = FakeAnalyzer(step: "other")
        _ = await AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [FakeAnalyzer(version: "1"), other]).run(ids)

        let same = FakeAnalyzer(version: "1")
        _ = await AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [same]).run(ids)
        #expect(same.called.isEmpty)

        let changed = FakeAnalyzer(version: "2")
        let otherAgain = FakeAnalyzer(step: "other")
        let report = await AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [changed, otherAgain]).run(ids)
        #expect(changed.called == ids)
        #expect(otherAgain.called.isEmpty)
        #expect(report.analyzed == ids)
        #expect(await ledger.done(step: "fake", version: "1").isEmpty)
        #expect(await ledger.done(step: "fake", version: "2") == Set(ids))
    }

    /// 취소하면 계산하던 사진에서 바로 멈추고, 그 사진도 끝났다고 적지 않는다.
    @Test func cancelStopsAtOnceWithoutRecording() async throws {
        let ledger = emptyLedger()
        let gate = Gate()
        let analyzer = FakeAnalyzer(gate: gate)
        let queue = AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [analyzer])
        let ids = ids
        let run = Task { await queue.run(ids) }
        await gate.waitForCalls(1)
        // 문을 열지 않은 채 취소한다. 기다리던 계산이 취소를 보고 나와야 돌아온다.
        run.cancel()
        let report = await run.value

        #expect(report.isCancelled)
        #expect(report.analyzed.isEmpty)
        #expect(analyzer.called == ["p1"])
        #expect(await ledger.done(step: "fake", version: "1").isEmpty)
    }

    /// 썸네일이 없는 사진은 적지 않고 넘어가서 다음에 다시 해 본다. 계산이 실패한 사진도 같다.
    @Test func missingThumbnailWaitsForNextRun() async throws {
        let ledger = emptyLedger()
        let report = await AnalysisQueue(ledger: ledger, images: DrawnImages(missing: ["p2"]), analyzers: [FakeAnalyzer()]).run(ids)
        #expect(report.waiting == ["p2"])
        #expect(report.analyzed == ["p1", "p3", "p4", "p5"])

        let later = FakeAnalyzer()
        _ = await AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [later]).run(ids)
        #expect(later.called == ["p2"])
    }

    /// 장부 파일이 망가졌으면 지우고 새로 만든다. 끝낸 게 없다고 보고 처음부터 다시 한다.
    @Test func brokenLedgerStartsOver() async throws {
        let ledger = emptyLedger()
        try FileManager.default.createDirectory(at: ledger.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: ledger.file)

        let analyzer = FakeAnalyzer()
        let report = await AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [analyzer]).run(ids)
        #expect(report.analyzed == ids)
        #expect(await AnalysisLedger(file: ledger.file).done(step: "fake", version: "1") == Set(ids))
    }

    /// 계산은 같은 조건(긴 변 512px)에서 한다. 큰 그림은 줄이고 작은 그림은 그대로 둔다.
    @Test func imagesFitTheSmallThumbnail() async throws {
        let wide = try #require(RepositoryThumbnailSource.fitting(solidImage(width: 1024, height: 256), maxEdge: 512))
        #expect((wide.width, wide.height) == (512, 128))
        let small = solidImage(width: 300, height: 200)
        #expect(RepositoryThumbnailSource.fitting(small, maxEdge: 512) === small)

        let mock = MockPhotoRepository(library: try .load())
        let photo = try await mock.allPhotos()[0]
        let image = try #require(try await RepositoryThumbnailSource(repository: mock).image(for: photo.id))
        #expect(max(image.width, image.height) == 512)
    }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct AnalysisRunnerTests {
    /// 끝난 기준: 계산 중에도 화면이 멈추지 않는다. 계산이 스레드를 놓지 않고 도는 동안에도 메인 액터가 바로 답한다.
    @Test func longAnalysisLeavesMainActorFree() async throws {
        let analyzer = FakeAnalyzer(spin: .milliseconds(800))
        let queue = AnalysisQueue(ledger: emptyLedger(), images: DrawnImages(), analyzers: [analyzer])
        let runner = AnalysisRunner(queue: queue) { ["p1", "p2"] }
        runner.resume()
        while analyzer.called.isEmpty { try await Task.sleep(for: .milliseconds(1)) }

        let clock = ContinuousClock()
        let asked = clock.now
        let answered = await Task { @MainActor in clock.now }.value
        #expect(answered - asked < .milliseconds(200))
        // 첫 장을 계산하는 중에 답했다.
        #expect(analyzer.called == ["p1"])

        let report = try #require(await runner.finished())
        #expect(report.analyzed == ["p1", "p2"])
        #expect(!analyzer.didRunOnMain)
    }

    /// 앱이 뒤로 가면 멈추고, 다시 열면 남은 것부터 끝까지 한다.
    @Test func pauseThenResumeFinishesTheRest() async throws {
        let ledger = emptyLedger()
        let gate = Gate()
        // 멈춰도 하던 계산은 끝까지 간다. 이때 다시 열어도 새 작업이 그 계산과 겹치면 안 된다.
        let analyzer = FakeAnalyzer(gate: gate, ignoresCancel: true)
        let queue = AnalysisQueue(ledger: ledger, images: DrawnImages(), analyzers: [analyzer])
        let runner = AnalysisRunner(queue: queue) { ["p1", "p2", "p3"] }
        runner.resume()
        await gate.open(1)
        await gate.waitForCalls(2)
        runner.pause()
        runner.resume()
        // 앞의 작업이 p2에 묶여 있는 동안 새 작업은 시작하지 않고 기다린다.
        try await Task.sleep(for: .milliseconds(100))
        #expect(analyzer.called == ["p1", "p2"])
        await gate.open(2)
        await gate.open(3)
        await gate.open(4)
        let report = try #require(await runner.finished())

        // 멈춘 뒤 끝난 p2는 적지 않았으니 새 작업이 다시 한다.
        #expect(report.analyzed == ["p2", "p3"])
        #expect(analyzer.called == ["p1", "p2", "p2", "p3"])
        #expect(analyzer.mostAtOnce == 1)
        #expect(await ledger.done(step: "fake", version: "1") == ["p1", "p2", "p3"])
    }

    /// 계산할 것이 없으면 사진 목록도 읽지 않는다.
    @Test func noAnalyzersDoesNothing() async throws {
        let reads = Counter()
        let runner = AnalysisRunner(queue: AnalysisQueue(ledger: emptyLedger(), images: DrawnImages(), analyzers: [])) {
            _ = await reads.next()
            return ["p1"]
        }
        runner.resume()
        #expect(await runner.finished() == nil)
        #expect(await reads.count == 0)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct AnalysisOfflineTests {
    /// 끝난 기준: 네트워크를 꺼도 계산된다. 서버가 꺼진 채 앱을 다시 켜도 받아 둔 썸네일 파일만으로 끝까지 하고,
    /// 받아 두지 않은 사진만 남긴다. 계산하려고 서버에 썸네일을 묻지 않는다(PLAN "오프라인").
    @Test func finishesFromSavedThumbnailsWhileServerIsDown() async throws {
        let seed = try SeedServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap { seed.reply($0, revision: "r1") })
        let base = URL.temporaryDirectory.appending(path: "AnalysisOffline-\(host)", directoryHint: .isDirectory)
        let cache = LibraryCache(directory: base.appending(path: "library"))
        let files = PhotoFileCache(directory: base.appending(path: "files"))
        let photos = try await makeRepository(host: host, files: files, cache: cache).allPhotos()
        #expect(photos.count > 2)

        // 마지막 사진만 빼고 작은 썸네일을 받아 둔 것처럼 파일을 둔다.
        try files.prepare(.thumbSm)
        let jpeg = try #require(UIImage(cgImage: solidImage(width: 512, height: 384)).jpegData(compressionQuality: 0.8))
        for photo in photos.dropLast() {
            try jpeg.write(to: files.url(of: photo.id, sha256: photo.sha256, .thumbSm))
        }
        let hashes = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.sha256) })

        power.isDown = true
        let restarted = makeRepository(host: host, files: files, cache: LibraryCache(directory: cache.directory))
        let ids = try await restarted.allPhotos().map(\.id)
        let analyzer = FakeAnalyzer()
        let queue = AnalysisQueue(ledger: emptyLedger(), images: SavedThumbnailSource(files: files) { hashes[$0] }, analyzers: [analyzer])
        let report = await queue.run(ids)

        #expect(ids == photos.map(\.id))
        #expect(report.analyzed == Array(ids.dropLast()))
        #expect(report.waiting == [ids.last!])
        #expect(report.failed.isEmpty)
        #expect(!FakeServer.requests(host).contains { $0.path.contains("thumb_") })
    }

    /// 썸네일 파일이 512px보다 크면 줄여서 넘긴다. 그림이 아닌 파일은 다시 읽어도 같아서 계산할 수 없다고 알린다.
    /// 받지 않았거나 해시를 모르는 사진은 지금 읽지 못한 것일 뿐이라 nil이다(다음에 다시 해 본다).
    @Test func savedThumbnailFitsAndSkipsBrokenFile() async throws {
        let files = PhotoFileCache(directory: URL.temporaryDirectory.appending(path: "AnalysisFiles-\(UUID().uuidString)"))
        try files.prepare(.thumbSm)
        let png = try #require(UIImage(cgImage: solidImage(width: 1024, height: 768)).pngData())
        try png.write(to: files.url(of: "big", sha256: testContentHash("big"), .thumbSm))
        try Data("not an image".utf8).write(to: files.url(of: "broken", sha256: testContentHash("broken"), .thumbSm))
        let source = SavedThumbnailSource(files: files) { testContentHash($0) }

        let image = try #require(try await source.image(for: "big"))
        #expect((image.width, image.height) == (512, 384))
        await #expect(throws: AnalysisImageUnreadable()) { try await source.image(for: "broken") }
        #expect(try await source.image(for: "never-saved") == nil)
        let unknown = SavedThumbnailSource(files: files) { _ in nil }
        #expect(try await unknown.image(for: "big") == nil)
    }
}
