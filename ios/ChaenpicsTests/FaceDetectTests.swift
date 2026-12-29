import CoreGraphics
import Foundation
import Testing
@testable import Chaenpics

private func emptyLedger() -> AnalysisLedger {
    AnalysisLedger(file: URL.temporaryDirectory.appending(path: "FaceDetectTests-\(UUID().uuidString)/ledger.sqlite"))
}

private func close(_ box: FaceBox?, _ x: Double, _ y: Double, _ width: Double, _ height: Double) -> Bool {
    guard let box else { return false }
    return [box.x - x, box.y - y, box.width - width, box.height - height].allSatisfy { abs($0) < 1e-12 }
}

/// 서버가 받는 범위(api/src/routes/people.ts `detectedFace`). 0~1이고 넓이가 있고 사진 밖으로 1e-9보다 더 나가지 않는다.
private func serverAccepts(_ box: FaceBox) -> Bool {
    [box.x, box.y, box.width, box.height].allSatisfy { (0...1).contains($0) } && box.width > 0 && box.height > 0
        && box.x + box.width <= 1 + 1e-9 && box.y + box.height <= 1 + 1e-9
}

/// 사진마다 찾은 얼굴을 계산이 끝난 것처럼 장부에 적는다.
private func record(_ ledger: AnalysisLedger, _ boxes: [Photo.ID: [FaceBox]]) async throws {
    for (photoId, faces) in boxes {
        try await ledger.record(
            photoId, step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, result: FaceDetectAnalyzer.encode(faces)
        )
    }
}

private let box = FaceBox(x: 0.1, y: 0.2, width: 0.3, height: 0.3)

/// 목데이터 저장소에 보내고, 보낸 요청을 남긴다. `failures`가 남아 있으면 서버에 닿지 못한 것처럼 던진다.
private actor Sending {
    let repository: MockPhotoRepository
    var requests: [[DetectedFace]] = []
    var failures = 0

    init(repository: MockPhotoRepository) { self.repository = repository }

    func setFailures(_ count: Int) { failures = count }

    func send(_ faces: [DetectedFace], _ changeId: PhotoChange.ID) async throws -> AddedFaces {
        requests.append(faces)
        if failures > 0 {
            failures -= 1
            throw APIError.unreachable(.notConnectedToInternet)
        }
        return try await repository.addFaces(faces, changeId: changeId)
    }
}

private func uploader(_ ledger: AnalysisLedger, _ sending: Sending) -> FaceUploader {
    FaceUploader(ledger: ledger) { faces, changeId in try await sending.send(faces, changeId) }
}

private func faces(of photoId: Photo.ID, in repository: MockPhotoRepository) async throws -> [Face] {
    try await repository.faces().filter { $0.photoId == photoId }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceBoxTests {
    /// Vision은 왼쪽 아래가 원점이고 서버는 왼쪽 위가 원점이다. 사진 위쪽의 얼굴은 Vision에서 y가 크다.
    @Test func flipsVisionOriginToTopLeft() {
        let top = FaceDetectAnalyzer.box(fromVision: CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.3))
        #expect(close(top, 0.1, 0.1, 0.2, 0.3))
        let bottom = FaceDetectAnalyzer.box(fromVision: CGRect(x: 0.5, y: 0, width: 0.25, height: 0.25))
        #expect(close(bottom, 0.5, 0.75, 0.25, 0.25))
        let whole = FaceDetectAnalyzer.box(fromVision: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(whole == FaceBox(x: 0, y: 0, width: 1, height: 1))
    }

    /// 사진 끝에 걸린 얼굴은 Vision이 사진 밖까지 준다. 사진 안만 남겨 서버가 400으로 거절하지 않게 한다.
    @Test func clipsToThePhoto() throws {
        let corner = try #require(FaceDetectAnalyzer.box(fromVision: CGRect(x: -0.1, y: -0.05, width: 0.3, height: 0.25)))
        #expect(close(corner, 0, 0.8, 0.2, 0.2))
        let topRight = try #require(FaceDetectAnalyzer.box(fromVision: CGRect(x: 0.9, y: 0.85, width: 0.2, height: 0.3)))
        #expect(close(topRight, 0.9, 0, 0.1, 0.15))
        // 계산 끝자리가 1을 조금 넘지 않는지는 서버가 받는 범위로 본다.
        for rect in [
            CGRect(x: 0.7, y: 0.3, width: 0.30000000000000004, height: 0.7),
            CGRect(x: 1.0 / 3, y: 1.0 / 3, width: 2.0 / 3, height: 2.0 / 3),
            CGRect(x: -2, y: -2, width: 5, height: 5),
        ] {
            let clipped = try #require(FaceDetectAnalyzer.box(fromVision: rect))
            #expect(serverAccepts(clipped), "\(rect)")
        }
    }

    /// 자르고 나면 넓이가 없는 것과 숫자가 아닌 것은 뺀다. 서버는 넓이 0을 거절한다.
    @Test func dropsBoxesWithoutArea() {
        #expect(FaceDetectAnalyzer.box(fromVision: CGRect(x: 1.2, y: 0.2, width: 0.3, height: 0.3)) == nil)
        #expect(FaceDetectAnalyzer.box(fromVision: CGRect(x: 0.2, y: -0.5, width: 0.3, height: 0.5)) == nil)
        #expect(FaceDetectAnalyzer.box(fromVision: CGRect(x: 0.2, y: 0.2, width: 0, height: 0.3)) == nil)
        #expect(FaceDetectAnalyzer.box(fromVision: CGRect(x: CGFloat.nan, y: 0.2, width: 0.3, height: 0.3)) == nil)
    }

    /// Vision이 주는 순서와 상관없이 위에서 아래, 왼쪽에서 오른쪽 순이다. 그래서 다시 계산해도 같은 얼굴이 같은 순번(id)이 된다.
    @Test func ordersFacesSoIdsAreStable() throws {
        let rects = [
            CGRect(x: 0.6, y: 0.6, width: 0.2, height: 0.2), // 위 오른쪽
            CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), // 아래
            CGRect(x: 0.1, y: 0.6, width: 0.2, height: 0.2), // 위 왼쪽
        ]
        let boxes = FaceDetectAnalyzer.boxes(fromVision: rects)
        #expect(FaceDetectAnalyzer.boxes(fromVision: rects.reversed()) == boxes)
        #expect(boxes.map(\.x) == [0.1, 0.6, 0.1])

        let faces = try #require(FaceDetectAnalyzer.faces(from: FaceDetectAnalyzer.encode(boxes), photoId: "photo-01"))
        #expect(faces.map(\.id) == ["face-photo-01-0", "face-photo-01-1", "face-photo-01-2"])
        #expect(faces.allSatisfy { $0.photoId == "photo-01" && $0.embedding.isEmpty })
        #expect(faces.map(\.bbox) == boxes)
    }

    /// 사진 id에 `-`와 숫자가 들어 있어도 다른 사진의 얼굴과 id가 겹치지 않는다. 순번은 마지막 `-` 뒤의 숫자뿐이다.
    @Test func faceIdsOfDifferentPhotosDoNotCollide() {
        let photoIds = ["a", "a-1", "a-1-0", "a-10", "1", "photo-1"]
        let ids = photoIds.flatMap { photoId in (0..<12).map { FaceDetectAnalyzer.faceId(photoId: photoId, index: $0) } }
        #expect(Set(ids).count == ids.count)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceDetectAnalyzerTests {
    /// 끝난 기준: 얼굴이 없는 사진도 분석이 끝난 사진으로 남아 다시 계산하지 않는다. 실제 Vision을 단색 그림에 돌린다.
    @Test func photoWithoutFacesIsRecordedAsDone() async throws {
        let ledger = emptyLedger()
        let queue = AnalysisQueue(ledger: ledger, images: BlankImages(), analyzers: [FaceDetectAnalyzer()])

        let report = await queue.run(["photo-01"])

        #expect(report.analyzed == ["photo-01"])
        #expect(report.failed.isEmpty)
        #expect(await ledger.done(step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version) == ["photo-01"])
        let result = try #require(await ledger.result(for: "photo-01", step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version))
        #expect(FaceDetectAnalyzer.faces(from: result, photoId: "photo-01") == [])
        // 올릴 얼굴이 없으니 서버에 보내지 않는다.
        let sending = Sending(repository: MockPhotoRepository(library: try .load()))
        #expect(await uploader(ledger, sending).upload() == FaceUploadReport())
        #expect(await sending.requests.isEmpty)
    }

    /// 버전에 Vision 개정이 들어 있어, 개정을 바꾸면 전에 계산한 사진도 다시 계산한다.
    @Test func versionNamesTheVisionRevision() {
        #expect(FaceDetectAnalyzer.version.contains("r\(FaceDetectAnalyzer.revision)"))
        #expect(PhotoAnalyzers.all(ledger: emptyLedger(), faceModel: nil).contains { $0.step == FaceDetectAnalyzer.step })
    }
}

private struct BlankImages: AnalysisImageSource {
    func image(for photoId: Photo.ID) async throws -> CGImage? {
        let context = CGContext(
            data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(red: 0.52, green: 0.81, blue: 0.82, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        return context.makeImage()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceUploaderTests {
    /// 올린 사진은 장부에 적어 다시 보내지 않는다. 올린 얼굴은 이름이 없고 위치가 그대로다.
    @Test func uploadsOnceAndRemembers() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        try await record(ledger, ["photo-01": [box, FaceBox(x: 0.5, y: 0.2, width: 0.2, height: 0.2)], "photo-02": []])

        let report = await uploader(ledger, sending).upload()

        #expect(report == FaceUploadReport(sent: ["photo-01"], added: 2))
        let added = try await faces(of: "photo-01", in: repository)
        #expect(added.map(\.id) == ["face-photo-01-0", "face-photo-01-1"])
        #expect(added.allSatisfy { $0.tagId == nil && $0.embedding == [] })
        #expect(added.first?.bbox == box)

        #expect(await uploader(ledger, sending).upload() == FaceUploadReport())
        #expect(await sending.requests.count == 1)
    }

    /// 끝난 기준: 같은 사진을 다시 계산해도 얼굴이 늘지 않는다. 장부를 잃어(다른 서버에 붙었다 돌아옴, 버전 바뀜) 다시 올려도 같다.
    @Test func analyzingAgainDoesNotAddFaces() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        let before = try await repository.faces().count

        for _ in 0..<2 {
            let ledger = emptyLedger()
            try await record(ledger, ["photo-01": [box]])
            _ = await uploader(ledger, sending).upload()
        }

        #expect(await sending.requests.count == 2)
        #expect(try await repository.faces().count == before + 1)
        #expect(try await faces(of: "photo-01", in: repository).map(\.id) == ["face-photo-01-0"])
    }

    /// 끝난 기준: 네트워크가 없으면 장부에 남겨 두고, 다음에 올린다. 그사이 계산한 것도 같이 간다.
    @Test func offlineKeepsFacesForLater() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        try await record(ledger, ["photo-01": [box]])
        await sending.setFailures(1)

        let offline = await uploader(ledger, sending).upload()

        #expect(offline.isStopped)
        #expect(offline.sent.isEmpty)
        #expect(try await faces(of: "photo-01", in: repository).isEmpty)

        try await record(ledger, ["photo-03": [box]])
        let online = await uploader(ledger, sending).upload()
        #expect(online == FaceUploadReport(sent: ["photo-01", "photo-03"], added: 2))
    }

    /// 서버에서 사진이 없어졌으면(완전히 지움) 그 사진만 빼고 올린다. 그 사진은 다시 보내지 않는다.
    @Test func photoGoneFromServerIsLeftOut() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        try await record(ledger, ["photo-01": [box], "photo-purged": [box], "photo-03": [box]])

        let report = await uploader(ledger, sending).upload()

        #expect(report.gone == ["photo-purged"])
        #expect(report.sent == ["photo-01", "photo-03"])
        #expect(report.added == 2)
        #expect(await sending.requests.last?.map(\.photoId) == ["photo-01", "photo-03"])
        #expect(await uploader(ledger, sending).upload() == FaceUploadReport())
    }

    /// 지우는 중인 사진은 이번에만 뺀다. 비우기가 취소되면 다음에 올라간다.
    @Test func purgingPhotoWaits() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        await repository.startPurging(["photo-01"])
        let sending = Sending(repository: repository)
        try await record(ledger, ["photo-01": [box], "photo-03": [box]])

        let report = await uploader(ledger, sending).upload()

        #expect(report == FaceUploadReport(sent: ["photo-03"], added: 1))
        let left = await ledger.results(step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, notDoneIn: FaceUploader.sentStep)
        #expect(left.map(\.photoId) == ["photo-01"])
    }

    /// 다른 사진의 얼굴이 이미 쓰는 id면 서버가 건너뛴다. 그 얼굴(이름이 붙어 있을 수 있다)은 그대로고, 다시 보내지 않는다.
    @Test func idOfAnotherPhotosFaceIsNotOverwritten() async throws {
        var library = try MockLibrary.load()
        let taken = Face(id: "face-photo-01-0", photoId: "photo-28", tagId: "tag-mom", embedding: [0.9, 0.1, 0], bbox: box)
        library.faces.append(taken)
        let repository = MockPhotoRepository(library: library)
        let sending = Sending(repository: repository)
        let ledger = emptyLedger()
        try await record(ledger, ["photo-01": [FaceBox(x: 0.6, y: 0.6, width: 0.1, height: 0.1)]])

        let report = await uploader(ledger, sending).upload()

        #expect(report == FaceUploadReport(sent: ["photo-01"], skipped: ["face-photo-01-0"]))
        #expect(try await repository.faces().filter { $0.id == taken.id } == [taken])
        #expect(await uploader(ledger, sending).upload() == FaceUploadReport())
    }

    /// 요청 하나는 100개까지, 본문은 바이트로 끊는다. 사진의 얼굴이 두 요청에 나뉘면 끝 요청까지 가야 그 사진을 적는다.
    @Test func splitsByCountAndBytes() async throws {
        let many = (0..<250).map { DetectedFace(id: "f\($0)", photoId: "p", bbox: box) }
        #expect(FaceUploader.batches(many).map(\.count) == [100, 100, 50])
        // 서버 한도 안의 벡터(512개)로는 바이트가 먼저 차지 않는다. 벡터가 길어졌을 때를 보려고 한도를 낮춘다.
        let long = Array(repeating: -0.12345678901234568, count: 512)
        let heavy = (0..<10).map { DetectedFace(id: "f\($0)", photoId: "p", bbox: box, embedding: long) }
        let limit = 40_000
        let split = FaceUploader.batches(heavy, maxBytes: limit)
        #expect(split.count > 1)
        #expect(split.flatMap { $0 } == heavy)
        for batch in split {
            let body = try APIClient.encoder.encode(["change_id": PhotoChange.newId()]).count + APIClient.encoder.encode(batch).count
            #expect(body < limit)
        }
        #expect(try APIClient.encoder.encode(FaceUploader.batches(heavy + heavy.map {
            DetectedFace(id: $0.id + "x", photoId: "p", bbox: box, embedding: long)
        })[0]).count < FaceUploader.maxBytes)

        // photo-01의 얼굴 150개가 두 요청에 나뉘고 두 번째가 서버에 닿지 못한다.
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        let crowd = (0..<150).map { FaceBox(x: Double($0) / 200, y: 0.1, width: 0.004, height: 0.004) }
        try await record(ledger, ["photo-01": crowd])
        let gate = Sending(repository: repository)
        let cut = FaceUploader(ledger: ledger) { faces, changeId in
            if await gate.requests.count == 1 { throw APIError.unreachable(.timedOut) }
            return try await gate.send(faces, changeId)
        }
        let first = await cut.upload()
        #expect(first.isStopped && first.sent.isEmpty && first.added == 100)

        let second = await uploader(ledger, sending).upload()
        #expect(second == FaceUploadReport(sent: ["photo-01"], added: 50))
        #expect(try await faces(of: "photo-01", in: repository).count == 150)
    }
}

extension FaceUploaderTests {
    /// 끝난 기준: 처음 계산한 날 얼굴이 몰려도 하루(UTC) 쓰기 예산을 넘지 않는다. 남은 얼굴은 장부에 두고 다음 날 올린다.
    /// 요청 중간에 끊긴 사진은 다음 날 같은 id로 다시 보내 서버가 있는 얼굴을 건너뛴다. 얼굴이 늘지 않는다.
    @Test func splitsUploadsAcrossDays() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        // 요청이 100개씩이라 photo-02의 두 얼굴이 두 요청에 나뉜다.
        let crowd = (0..<99).map { FaceBox(x: Double($0) / 200, y: 0.1, width: 0.004, height: 0.004) }
        try await record(ledger, ["photo-01": crowd, "photo-02": [box, FaceBox(x: 0.5, y: 0.5, width: 0.2, height: 0.2)]])
        let suite = "FaceAllowance-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let day = Day(Date(timeIntervalSince1970: 1_798_502_340))
        // 얼굴 100개 요청 하나만 들어가는 예산. 얼굴은 비슷한 묶음의 몫을 남긴다.
        let budget = DailyAllowance(key: "faces", limit: WriteBudget.similarReserve + WriteBudget.faces(100), defaults: defaults) { day.now }
        let upload = { FaceUploader(ledger: ledger, budget: budget) { faces, changeId in try await sending.send(faces, changeId) } }

        let first = await upload().upload()
        #expect(first == FaceUploadReport(sent: ["photo-01"], added: 100, isDeferred: true))
        #expect(await upload().upload() == FaceUploadReport(isDeferred: true))
        #expect(await sending.requests.count == 1)

        day.now = day.now.addingTimeInterval(60)
        let next = await upload().upload()
        #expect(next == FaceUploadReport(sent: ["photo-02"], added: 1))
        #expect(try await faces(of: "photo-02", in: repository).count == 2)
    }

    private final class Day: @unchecked Sendable {
        var now: Date
        init(_ now: Date) { self.now = now }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceUploaderRetryTests {
    private func left(_ ledger: AnalysisLedger) async -> [Photo.ID] {
        await ledger.results(step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, notDoneIn: FaceUploader.sentStep).map(\.photoId)
    }

    /// 서버가 거절한 요청 하나가 뒤의 얼굴을 막지 않는다. 사진마다 나눠 다시 보내 거절된 사진만 적고 건너뛴다.
    @Test func rejectedPhotoDoesNotBlockTheRest() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        try await record(ledger, ["photo-01": [box], "photo-02": [box], "photo-03": [box]])
        let uploader = FaceUploader(ledger: ledger) { faces, changeId in
            if faces.contains(where: { $0.photoId == "photo-02" }) { throw PhotoRepositoryError.invalidRequest }
            return try await sending.send(faces, changeId)
        }

        let report = await uploader.upload()

        #expect(report == FaceUploadReport(sent: ["photo-01", "photo-03"], added: 2, rejected: ["photo-02"]))
        #expect(await left(ledger).isEmpty)
        #expect(await uploader.upload() == FaceUploadReport())
    }

    /// 거절된 요청과, 나눠 다시 보낸 뒤에도 거절된 사진의 요청은 쓰기 예산을 돌려받는다. 받아 준 요청만 센다.
    @Test func rejectedSplitCountsOnlyAcceptedRequests() async throws {
        let ledger = emptyLedger()
        let sending = Sending(repository: MockPhotoRepository(library: try .load()))
        try await record(ledger, ["photo-01": [box], "photo-02": [box], "photo-03": [box]])
        let budget = DailyAllowance(key: "rows", limit: 100_000, defaults: UserDefaults(suiteName: "FaceBudget-\(UUID().uuidString)")!)
        let uploader = FaceUploader(ledger: ledger, budget: budget) { faces, changeId in
            if faces.contains(where: { $0.photoId == "photo-02" }) { throw PhotoRepositoryError.invalidRequest }
            return try await sending.send(faces, changeId)
        }

        #expect(await uploader.upload().rejected == ["photo-02"])
        #expect(budget.remaining == 100_000 - 2 * WriteBudget.faces(1))
    }

    /// 로그인, 잦음, 화면이 낡음은 나중에 될 수 있어 거절로 보지 않고 멈춘다. 장부에 적지 않는다.
    @Test func retryableRefusalsStop() async throws {
        let refusals: [any Error] = [
            // 앱이 서버보다 먼저 나가 `POST /faces`가 없다. 로컬이 아닌 주소에 붙었다(#18 전).
            APIError.server(status: 404, code: "route_not_found"), APIError.server(status: 403, code: "local_only"),
            APIError.server(status: 401, code: "unauthorized"), APIError.server(status: 429, code: "x"), LibraryOutdated(),
        ]
        for error in refusals {
            let ledger = emptyLedger()
            try await record(ledger, ["photo-01": [box]])
            let report = await FaceUploader(ledger: ledger) { _, _ in throw error }.upload()
            #expect(report.isStopped && report.rejected.isEmpty, "\(error)")
            #expect(await left(ledger) == ["photo-01"])
        }
    }

    /// 서버 전체가 404 `route_not_found`로 답하면(새 앱, 옛 서버) 사진을 하나도 적지 않고 멈춘다. 서버를 고친 뒤 모두 올라간다.
    @Test func serverWideRefusalMarksNothing() async throws {
        let ledger = emptyLedger()
        try await record(ledger, ["photo-01": [box], "photo-02": [box], "photo-03": [box]])
        let attempts = Sending(repository: MockPhotoRepository(library: try .load()))
        let report = await FaceUploader(ledger: ledger) { faces, changeId in
            _ = try? await attempts.send([], changeId)
            throw APIError.server(status: 404, code: "route_not_found")
        }.upload()

        #expect(report == FaceUploadReport(isStopped: true))
        #expect(await attempts.requests.count == 1)
        #expect(await left(ledger) == ["photo-01", "photo-02", "photo-03"])
    }

    /// 사진 탓인 거절이라도 나눠 보낸 사진이 모두 거절되면 서버나 앱이 어긋난 것으로 보고 적지 않는다.
    /// 앞 요청이 받아졌어도 같다. 하나라도 받아진 묶음의 거절만 적는다.
    @Test func allPhotosRejectedMarksNothing() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        // 101개라 photo-01 혼자 앞 요청, photo-02와 photo-03이 뒤 요청에 간다.
        let crowd = (0..<100).map { FaceBox(x: Double($0) / 200, y: 0.1, width: 0.004, height: 0.004) }
        try await record(ledger, ["photo-01": crowd, "photo-02": [box], "photo-03": [box]])
        let report = await FaceUploader(ledger: ledger) { faces, changeId in
            if faces.contains(where: { $0.photoId != "photo-01" }) { throw PhotoRepositoryError.invalidRequest }
            return try await sending.send(faces, changeId)
        }.upload()

        #expect(report == FaceUploadReport(sent: ["photo-01"], added: 100, isStopped: true))
        #expect(await left(ledger) == ["photo-02", "photo-03"])
    }

    /// 얼굴이 없는 사진은 한 번 적어 두어 다음 올리기에서 다시 읽지 않는다.
    @Test func photosWithoutFacesAreReadOnce() async throws {
        let ledger = emptyLedger()
        try await record(ledger, ["photo-01": [], "photo-02": []])
        #expect(await left(ledger) == ["photo-01", "photo-02"])

        let report = await uploader(ledger, Sending(repository: MockPhotoRepository(library: try .load()))).upload()

        #expect(report == FaceUploadReport())
        #expect(await left(ledger).isEmpty)
    }

    /// 사진의 얼굴이 두 요청에 걸치고 앞 요청에서 지우는 중이었으면, 그사이 비우기가 취소돼도 뒤 요청에서 끝 얼굴만 가서
    /// 그 사진을 다 올렸다고 적지 않는다. 다음 올리기에서 처음부터 다시 간다.
    @Test func purgingPhotoSplitAcrossRequestsIsNotMarked() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        let sending = Sending(repository: repository)
        let crowd = (0..<150).map { FaceBox(x: Double($0) / 200, y: 0.1, width: 0.004, height: 0.004) }
        try await record(ledger, ["photo-01": crowd])
        let calls = Sending(repository: repository)
        let first = FaceUploader(ledger: ledger) { faces, changeId in
            // 첫 요청에서만 지우는 중이고, 그 뒤 비우기가 취소됐다.
            if await calls.requests.isEmpty {
                _ = try? await calls.send([], changeId)
                throw PhotoRepositoryError.photoPurging(["photo-01"])
            }
            return try await sending.send(faces, changeId)
        }

        let report = await first.upload()

        #expect(report.sent.isEmpty)
        #expect(await sending.requests.isEmpty)
        #expect(await left(ledger) == ["photo-01"])
        let again = await uploader(ledger, sending).upload()
        #expect(again == FaceUploadReport(sent: ["photo-01"], added: 150))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPAddFacesTests {
    /// `POST /faces`가 서버의 모양(`change_id`, 왼쪽 위 원점 `bbox`, 빈 `embedding`)으로 나가고 답을 읽는다. 목록의 얼굴 위치도 읽는다.
    @Test func sendsWhatTheServerExpects() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let seeded = try await repository.faces()
        #expect(seeded.first { $0.id == "face-mom-1" }?.bbox == FaceBox(x: 0.3, y: 0.2, width: 0.2, height: 0.2))

        let face = DetectedFace(id: "face-photo-01-0", photoId: "photo-01", bbox: box)
        let added: [String: Any] = [
            "id": "face-photo-01-0", "photo_id": "photo-01", "tag_id": NSNull(),
            "bbox": ["x": 0.1, "y": 0.2, "width": 0.3, "height": 0.3], "embedding": [Any](),
        ]
        let body = try JSONSerialization.data(withJSONObject: ["change_id": "c", "added": [added], "skipped": ["face-x-0"]])
        server.on(
            "POST", "/faces", .json(200, String(decoding: body, as: UTF8.self)),
            .json(404, #"{"error":"photo_not_found","photo_ids":["photo-01"]}"#)
        )
        let changeId = PhotoChange.newId()

        let answer = try await repository.addFaces([face], changeId: changeId)

        #expect(answer.added == [Face(id: "face-photo-01-0", photoId: "photo-01", tagId: nil, embedding: [], bbox: box)])
        #expect(answer.skipped == ["face-x-0"])
        let sent = try #require(server.writeLog.last)
        #expect(sent.json as NSDictionary == [
            "change_id": changeId,
            "faces": [["id": "face-photo-01-0", "photo_id": "photo-01", "bbox": ["x": 0.1, "y": 0.2, "width": 0.3, "height": 0.3], "embedding": []]],
        ])
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-01")) {
            try await repository.addFaces([face], changeId: PhotoChange.newId())
        }
        // 답을 못 받은 변경으로 남기지 않는다. 다시 보내는 건 장부를 보는 `FaceUploader`가 한다.
        #expect(try await repository.sender.unsent().isEmpty)
    }

    /// 서버가 꺼져 디스크의 목록을 보이던 중 네트워크가 돌아와 얼굴을 올려도, 앱 자신의 올리기가 바꾼 `revision` 때문에
    /// "화면을 모두 새로 읽으세요"가 켜지지 않는다. 켜지면 사용자는 아무것도 바뀌지 않았는데 쓰기가 막힌다.
    @Test func uploadAfterOfflineDoesNotBlockWrites() async throws {
        let server = try AttachmentServer()
        let power = ServerSwitch()
        let reply = #"{"change_id":"c","added":[],"skipped":[]}"#
        let host = FakeServer.start(power.wrap { request in
            guard request.httpMethod == "POST", request.path == "/faces" else { return server.handle(request) }
            // 서버는 얼굴을 더하면 `person_changes`에 detect를 남겨 `revision`이 바뀐다.
            server.change { _ in }
            return .json(200, reply)
        })
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "FaceCache-\(UUID().uuidString)", directoryHint: .isDirectory))
        _ = try await makeRepository(host: host, cache: cache).allPhotos()

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        power.isDown = false

        _ = try await restarted.addFaces([DetectedFace(id: "face-photo-01-0", photoId: "photo-01", bbox: box)], changeId: PhotoChange.newId())
        _ = try await restarted.allPhotos()

        #expect(await restarted.state().mustReread == false)
    }

    /// 디스크의 목록을 보인 사이 다른 기기가 바꿨으면 올리지 않고 `LibraryOutdated`를 던진다. 올리기는 멈췄다가 다음에 다시 한다.
    @Test func outdatedScreensStopTheUpload() async throws {
        let server = try AttachmentServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "FaceCache-\(UUID().uuidString)", directoryHint: .isDirectory))
        _ = try await makeRepository(host: host, cache: cache).allPhotos()

        power.isDown = true
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        _ = try await restarted.allPhotos()
        power.isDown = false
        // `revision`만 바뀌면 이 앱의 쓰기와 구별하지 못해 막지 않는다(`HTTPLibrary.showsSame`). 값을 바꾼다.
        server.change { $0.photos[0].favorite.toggle() }

        // 꺼진 채 켠 뒤 처음 닿은 받기라 조용히 다시 읽을 수도 있다. 어느 쪽이든 보내지 않는다.
        await #expect(throws: LibraryOutdated.self) {
            try await restarted.addFaces([DetectedFace(id: "face-photo-01-0", photoId: "photo-01", bbox: box)], changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.isEmpty)
    }
}
