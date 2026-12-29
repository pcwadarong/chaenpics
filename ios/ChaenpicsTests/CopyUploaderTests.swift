import Foundation
import Testing
@testable import Chaenpics

/// 시험이 정한 짝을 주고, 보낸 요청을 남기고, 정한 대로 실패한다.
private final class CopySending: @unchecked Sendable {
    private let lock = NSLock()
    private var found: [CopyPair]? = []
    private var failures: [any Error] = []
    private var sent: [[CopyPair]] = []

    var requests: [[CopyPair]] { lock.withLock { sent } }

    func find(_ pairs: [CopyPair]?) { lock.withLock { found = pairs } }
    func fail(with errors: any Error...) { lock.withLock { failures += errors } }
    func clear() { lock.withLock { sent = [] } }

    func pairs() -> [CopyPair]? { lock.withLock { found } }

    func send(_ pairs: [CopyPair]) throws -> SavedCopyPairs {
        try lock.withLock {
            sent.append(pairs)
            if !failures.isEmpty { throw failures.removeFirst() }
            return SavedCopyPairs(written: pairs.count, skippedPhotoIds: [])
        }
    }
}

private struct CopyScene {
    let ledger = AnalysisLedger(file: URL.temporaryDirectory.appending(path: "CopyUploaderTests-\(UUID().uuidString)/ledger.sqlite"))
    let sending = CopySending()

    func uploader(method: Int = 1, maxPairs: Int = CopyUploader.maxPairs, budget: DailyAllowance? = nil) -> CopyUploader {
        CopyUploader(ledger: ledger, method: method, maxPairs: maxPairs, budget: budget) { [sending] in sending.pairs() } send: { [sending] in
            try sending.send($0)
        }
    }

    var uploaded: Int { get async { await CopyUploader.uploadedMethod(in: ledger) } }
}

/// `ids`의 사진이 모두 서로 짝인 묶음의 짝.
private func group(_ ids: [Photo.ID], method: Int = 1) -> [CopyPair] {
    ids.enumerated().flatMap { offset, a in ids[(offset + 1)...].map { CopyPair(a, $0, distance: 0.001, method: method) } }
}

private func photos(_ request: [CopyPair]) -> Set<Photo.ID> { Set(request.flatMap { [$0.photoA, $0.photoB] }) }

@Suite(.timeLimit(.minutes(1)))
struct CopyUploaderTests {
    /// 묶음을 가르지 않고 요청에 담는다. 다 올리면 다음에는 보내지 않고, 다 올린 방법 번호를 적는다.
    @Test func sendsWholeGroupsOnce() async throws {
        let scene = CopyScene()
        let a = group(["a-1", "a-2", "a-3"], method: 3), b = group(["b-1", "b-2"], method: 3), c = group(["c-1", "c-2", "c-3", "c-4"], method: 3)
        scene.sending.find(c + a + b)
        #expect(await scene.uploaded == 1)

        let report = await scene.uploader(method: 3, maxPairs: 6).upload()

        #expect(report == CopyUploadReport(sentPairs: 10))
        #expect(scene.sending.requests.map(photos) == [["a-1", "a-2", "a-3", "b-1", "b-2"], ["c-1", "c-2", "c-3", "c-4"]])
        #expect(scene.sending.requests.allSatisfy { $0.allSatisfy { $0.method == 3 } })
        #expect(await scene.uploaded == 3)
        scene.sending.clear()
        #expect(await scene.uploader(method: 3, maxPairs: 6).upload() == CopyUploadReport())
        #expect(scene.sending.requests.isEmpty)
    }

    /// 끝난 기준: 쓰기 예산이 모자라면 요청을 보내지 않고 멈춘다. 다 올리지 않았으니 방법 번호도 적지 않는다.
    /// 답을 못 받은 요청은 쓴 것으로 세고, 거절된 요청은 돌려받는다.
    @Test func stopsWhenTheWriteBudgetRunsOut() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]) + group(["c-1", "c-2"]))
        let defaults = UserDefaults(suiteName: "CopyBudget-\(UUID().uuidString)")!
        // 한 요청(짝 하나)만 들어가고 비슷한 묶음의 몫이 남는 예산.
        let budget = DailyAllowance(key: "rows", limit: WriteBudget.similarReserve + 1 + WriteBudget.copies(1), defaults: defaults)
        budget.use(1)

        let report = await scene.uploader(method: 3, maxPairs: 1, budget: budget).upload()

        #expect(report == CopyUploadReport(sentPairs: 1, isDeferred: true))
        #expect(scene.sending.requests.count == 1)
        #expect(await scene.uploaded == 1)

        scene.sending.clear()
        let unanswered = DailyAllowance(key: "rows", limit: 100_000, defaults: UserDefaults(suiteName: "CopyBudget-\(UUID().uuidString)")!)
        scene.sending.fail(with: APIError.unreachable(.timedOut), PhotoRepositoryError.invalidRequest)
        _ = await scene.uploader(method: 3, maxPairs: 1, budget: unanswered).upload()
        #expect(unanswered.remaining == 100_000 - WriteBudget.copies(1))
        _ = await scene.uploader(method: 3, maxPairs: 1, budget: unanswered).upload()
        // 거절된 b는 돌려받고, 받아 준 c만 센다.
        #expect(unanswered.remaining == 100_000 - 2 * WriteBudget.copies(1))
    }

    /// 서버에 닿지 못하면 그 자리에서 멈추고 다시 보내지 않는다. 다음에는 남은 묶음만 보낸다.
    @Test func resumesAfterAnOutage() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]) + group(["c-1", "c-2"]))
        scene.sending.fail(with: APIError.unreachable(.notConnectedToInternet))

        let first = await scene.uploader(maxPairs: 2).upload()

        #expect(first.isStopped && first.sentPairs == 0)
        #expect(scene.sending.requests.count == 1)
        #expect(await scene.uploaded == 1)
        scene.sending.clear()
        #expect(await scene.uploader(maxPairs: 2).upload().sentPairs == 3)
        scene.sending.clear()
        scene.sending.fail(with: APIError.unreachable(.notConnectedToInternet))
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]) + group(["c-1", "c-2"]) + group(["d-1", "d-2"]))
        #expect(await scene.uploader(maxPairs: 2).upload().isStopped)
        #expect(await scene.uploader(maxPairs: 2).upload().sentPairs == 1)
        #expect(scene.sending.requests.map(photos) == [["d-1", "d-2"], ["d-1", "d-2"]])
    }

    /// 서버가 아직 사본 짝의 주소를 모르면(배포 전) 한 번만 보내 보고 멈춘다. 서버를 올린 뒤 모두 올라간다.
    @Test func waitsForTheServerToKnowTheRoute() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]))
        scene.sending.fail(with: APIError.server(status: 404, code: "route_not_found"), APIError.server(status: 404, code: "route_not_found"))

        #expect(await scene.uploader(maxPairs: 1).upload().isStopped)
        #expect(await scene.uploader(maxPairs: 1).upload().isStopped)
        #expect(scene.sending.requests.count == 2)
        #expect(await scene.ledger.done(step: CopyUploader.sentStep, version: CopyUploader.version(1)).isEmpty)
        #expect(await scene.uploaded == 1)

        scene.sending.clear()
        #expect(await scene.uploader(maxPairs: 1).upload() == CopyUploadReport(sentPairs: 2))
    }

    /// 서버가 거절한 요청(400)은 적지 않고 넘어가 뒤의 묶음이 막히지 않는다. 다 올린 것이 아니라 번호를 적지 않고, 다음에는 그 묶음만 다시 보낸다.
    @Test func skipsARejectedRequestAndKeepsGoing() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]))
        scene.sending.fail(with: PhotoRepositoryError.invalidRequest)

        let report = await scene.uploader(method: 2, maxPairs: 1).upload()

        #expect(report == CopyUploadReport(sentPairs: 1, rejected: 1))
        #expect(await scene.uploaded == 1)
        scene.sending.clear()
        #expect(await scene.uploader(method: 2, maxPairs: 1).upload() == CopyUploadReport(sentPairs: 1))
        #expect(scene.sending.requests.map(photos) == [["a-1", "a-2"]])
        #expect(await scene.uploaded == 2)
    }

    /// 사진이 들거나 나서 묶음이 바뀌면 그 묶음만 통째로 다시 보낸다. 서버는 이미 있는 짝을 그대로 둔다.
    @Test func resendsAGroupThatChanged() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]) + group(["b-1", "b-2"]))
        _ = await scene.uploader().upload()
        scene.sending.clear()

        scene.sending.find(group(["a-1", "a-2", "a-3"]) + group(["b-1", "b-2"]))
        #expect(await scene.uploader().upload().sentPairs == 3)
        #expect(scene.sending.requests.map(photos) == [["a-1", "a-2", "a-3"]])
    }

    /// 방법 번호가 오르면 모든 묶음을 새 번호로 다시 올리고 다 올린 번호를 올린다. 옛 번호로 다 올려도 번호를 내리지 않는다.
    @Test func newMethodSendsEverythingAgain() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"]))
        _ = await scene.uploader(method: 1).upload()
        #expect(await scene.uploaded == 1)

        scene.sending.clear()
        scene.sending.find(group(["a-1", "a-2"], method: 2))
        #expect(await scene.uploader(method: 2).upload().sentPairs == 1)
        #expect(await scene.uploaded == 2)

        scene.sending.find(group(["a-1", "a-2"], method: 1))
        _ = await scene.uploader(method: 1).upload()
        #expect(await scene.uploaded == 2)
    }

    /// 짝을 찾지 못했으면(목록을 못 읽음, 취소) 보내지 않고 다 올렸다고 적지도 않는다. 표에 없는 기준이면 아무것도 하지 않는다.
    @Test func doesNothingWithoutPairs() async throws {
        let scene = CopyScene()
        scene.sending.find(nil)
        #expect(await scene.uploader(method: 2).upload().isStopped)
        #expect(scene.sending.requests.isEmpty)
        #expect(await scene.uploaded == 1)

        scene.sending.find(group(["a-1", "a-2"]))
        let unknown = CopyUploader(ledger: scene.ledger, method: nil) { [sending = scene.sending] in sending.pairs() } send: {
            [sending = scene.sending] in try sending.send($0)
        }
        #expect(await unknown.upload().isStopped)
        #expect(scene.sending.requests.isEmpty)
    }

    /// 앱이 앞으로 와 분석을 돌리면 짝을 올린다. 차례가 끝날 때 다시 불러도 이미 올린 묶음은 보내지 않는다.
    @MainActor
    @Test func runnerUploadsOnce() async throws {
        let scene = CopyScene()
        scene.sending.find(group(["a-1", "a-2"], method: 2))
        let repository = MockPhotoRepository(library: try MockLibrary.load())
        let queue = AnalysisQueue(
            ledger: scene.ledger, images: RepositoryThumbnailSource(repository: repository), analyzers: [SharpnessAnalyzer()]
        )
        let runner = AnalysisRunner(queue: queue, copies: scene.uploader(method: 2)) { ["photo-01", "photo-02"] }

        runner.resume()
        _ = await runner.finished()

        #expect(scene.sending.requests.map(photos) == [["a-1", "a-2"]])
        #expect(await scene.uploaded == 2)
    }

    /// 짝이 하나도 없어도 다 올린 것이다. 새 번호로 찾은 짝이 없으면 옛 번호의 짝은 읽지 않아도 된다.
    @Test func noPairsStillCountsAsUploaded() async throws {
        let scene = CopyScene()
        #expect(await scene.uploader(method: 2).upload() == CopyUploadReport())
        #expect(await scene.uploaded == 2)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPSaveCopyPairsTests {
    /// `POST /copy-pairs`가 서버의 모양(`method`, `photo_ids`, `distance`)으로 나가고 답을 읽는다. 주소가 없는 옛 서버는 404 `route_not_found`다.
    @Test func sendsWhatTheServerExpects() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        server.on("POST", "/copy-pairs", .json(200, #"{"written":1,"skipped_photo_ids":["photo-x"]}"#))

        let saved = try await repository.saveCopyPairs([
            CopyPair("photo-02", "photo-01", distance: 0.002, method: 1), CopyPair("photo-01", "photo-x", distance: -1e-12, method: 1),
        ])

        #expect(saved == SavedCopyPairs(written: 1, skippedPhotoIds: ["photo-x"]))
        let sent = try #require(server.writeLog.last)
        #expect(sent.json as NSDictionary == [
            "method": 1,
            "pairs": [["photo_ids": ["photo-01", "photo-02"], "distance": 0.002], ["photo_ids": ["photo-01", "photo-x"], "distance": 0]],
        ])
        await #expect(throws: APIError.server(status: 404, code: "route_not_found")) {
            try await repository.saveCopyPairs([CopyPair("photo-01", "photo-02", distance: 0, method: 1)])
        }
        #expect(try await repository.sender.unsent().isEmpty)
    }

    /// 서버가 받지 않을 요청은 보내지 않는다. 비었거나, 방법 번호가 섞였거나, 같은 짝이 두 번이거나, 1,000개를 넘는다.
    @Test func refusesWhatTheServerWouldReject() async throws {
        let server = try AttachmentServer()
        let repository = makeRepository(host: FakeServer.start(server.handle))
        let pair = CopyPair("photo-01", "photo-02", distance: 0, method: 1)
        for pairs in [
            [], [pair, CopyPair("photo-01", "photo-03", distance: 0, method: 2)], [pair, CopyPair("photo-02", "photo-01", distance: 0, method: 1)],
            (0...CopyUploader.maxPairs).map { CopyPair("photo-01", "p-\($0)", distance: 0, method: 1) },
        ] {
            await #expect(throws: PhotoRepositoryError.invalidRequest) { try await repository.saveCopyPairs(pairs) }
        }
        #expect(server.writeLog.isEmpty)
    }
}
