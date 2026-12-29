import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import Chaenpics

/// 합성 장면을 가우시안으로 흐리게 한 그림. 같은 크기로 잘라 둔다.
private func blurred(_ image: CGImage, radius: Double) throws -> CGImage {
    let input = CIImage(cgImage: image)
    let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
    return try #require(CIContext().createCGImage(output, from: input.extent))
}

private func flat(width: Int = 512, height: Int = 384) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(srgbRed: 0.4, green: 0.6, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

@Suite(.timeLimit(.minutes(1)))
struct SharpnessAnalyzerTests {
    /// 같은 장면이면 흐리게 할수록 점수가 낮다. Vision을 쓰지 않아 시뮬레이터에서도 폰과 같이 잰다.
    @Test func blurLowersTheScore() throws {
        let sharp = SyntheticScene.image(seed: 7)
        let soft = try blurred(sharp, radius: 1)
        let softer = try blurred(sharp, radius: 4)

        let scores = [sharp, soft, softer].map(SharpnessAnalyzer.score)

        #expect(scores[0] > scores[1] && scores[1] > scores[2], "\(scores)")
        // 임시 기준값(#17 T1)이 합성 그림의 선명한 것과 많이 흐린 것 사이에 있다. 실제 사진의 값은 T1에서 잰다.
        #expect(scores[0] > SharpnessAnalyzer.blurryBelow && scores[2] < SharpnessAnalyzer.blurryBelow, "\(scores)")
    }

    /// 무늬 없는 한 색은 0이고, 테두리를 경계로 잡지 않는다. 3×3보다 작은 그림도 0이다.
    @Test func flatImageScoresZero() {
        #expect(SharpnessAnalyzer.score(of: flat()) == 0)
        #expect(SharpnessAnalyzer.score(of: flat(width: 2, height: 2)) == 0)
    }

    /// 같은 그림은 늘 같은 점수다. 다시 재도 남길 한 장이 흔들리지 않는다.
    @Test func sameImageSameScore() async throws {
        let image = SyntheticScene.image(seed: 3)
        let first = try await SharpnessAnalyzer().analyze(image, photoId: "photo-01")
        let second = try await SharpnessAnalyzer().analyze(image, photoId: "photo-01")
        #expect(first == second)
        #expect(SharpnessAnalyzer.decode(first) == SharpnessAnalyzer.score(of: image))
    }

    /// 장부의 값이 깨졌으면 점수가 아니다.
    @Test func brokenLedgerValueIsNotAScore() {
        #expect(SharpnessAnalyzer.decode(SharpnessAnalyzer.encode(12.5)) == 12.5)
        #expect(SharpnessAnalyzer.decode(Data([1, 2, 3])) == nil)
        #expect(SharpnessAnalyzer.decode(SharpnessAnalyzer.encode(-1)) == nil)
        #expect(SharpnessAnalyzer.decode(SharpnessAnalyzer.encode(.infinity)) == nil)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct KeepRankTests {
    private func rank(area: Int = 100, exif: Bool = true, sharpness: Double?) -> KeepRank {
        KeepRank(area: area, hasExif: exif, sharpness: sharpness)
    }

    /// 끝난 기준: 해상도와 촬영 정보가 같으면 더 선명한 쪽이 앞이다.
    @Test func sharperWinsWhenResolutionAndExifMatch() {
        #expect(rank(sharpness: 300) < rank(sharpness: 50))
        #expect(!(rank(sharpness: 50) < rank(sharpness: 300)))
    }

    /// 흔들림은 해상도와 촬영 정보 다음이다.
    @Test func resolutionAndExifComeFirst() {
        #expect(rank(area: 200, sharpness: 1) < rank(area: 100, sharpness: 900))
        #expect(rank(exif: true, sharpness: 1) < rank(exif: false, sharpness: 900))
    }

    /// 끝난 기준: 둘 다 아직 재지 않았으면 같다(부르는 쪽의 id 순 그대로). 잰 사진은 재지 않은 사진보다 앞이다.
    @Test func unmeasuredKeepsTheOldOrder() {
        #expect(rank(sharpness: nil) == rank(sharpness: nil))
        #expect(!(rank(sharpness: nil) < rank(sharpness: nil)))
        #expect(rank(sharpness: 0) < rank(sharpness: nil))
    }

    /// 끝난 기준: 정렬이 결정적이다. 섞어서 넣어도, 재지 않은 사진이 섞여도 같은 순서다.
    @Test func sortingIsDeterministic() {
        let photos: [(id: String, rank: KeepRank)] = [
            ("e", rank(sharpness: nil)), ("a", rank(sharpness: 20)), ("d", rank(sharpness: nil)), ("c", rank(sharpness: 20)),
            ("b", rank(sharpness: 80)), ("f", rank(area: 50, sharpness: 999)),
        ]
        let expected = ["b", "a", "c", "d", "e", "f"]
        for _ in 0..<10 {
            #expect(photos.shuffled().sorted { ($0.rank, $0.id) < ($1.rank, $1.id) }.map(\.id) == expected)
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct SharperKeepTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)

    private func candidate(_ id: Photo.ID, x: Float, sharpness: Double?) -> SimilarCandidate {
        SimilarCandidate(id: id, takenAt: start, vector: [x, 0], area: 100, hasExif: true, sharpness: sharpness)
    }

    /// 끝난 기준: 서버에 보낼 `keep`은 해상도, 촬영 정보가 같으면 더 선명한 사진이다. 거리는 남길 사진에서 잰다.
    @Test func groupKeepsTheSharper() throws {
        let photos = [candidate("a", x: 0, sharpness: 40), candidate("b", x: 0.1, sharpness: 400), candidate("c", x: 0.3, sharpness: 90)]
        let group = try #require(SimilarPhotoFinder.groups(in: photos, rule: SimilarRule(threshold: 0.5)).first)
        #expect(group.members.map(\.photoId) == ["b", "a", "c"])
        #expect(group.members.map(\.keep) == [true, false, false])
    }

    /// 끝난 기준: 아직 재지 않았으면 전처럼 id 순이다.
    @Test func withoutScoresKeepsByIdAsBefore() throws {
        let photos = [candidate("b", x: 0.1, sharpness: nil), candidate("a", x: 0, sharpness: nil)]
        let group = try #require(SimilarPhotoFinder.groups(in: photos, rule: SimilarRule(threshold: 0.5)).first)
        #expect(group.members.first?.photoId == "a")
    }

    /// 정리 화면이 추천해 둔 사진이 휴지통으로 갔을 때도 같은 순서로 다음 사진을 고른다. 점수가 없으면 전처럼 거리 순이다.
    @Test func cleanupPicksTheSharperNext() throws {
        var library = try MockLibrary.load()
        library.photos.removeAll { $0.id == "photo-46" }
        // 목데이터에는 점수가 있다. 재기 전과 같게 지운다.
        for index in library.photos.indices { library.photos[index].blurScore = nil }
        func kept(_ library: MockLibrary) -> Photo.ID? {
            CleanupContents(
                photos: library.photos, folders: library.folders, similarMembers: library.similarMembers, dismissed: [],
                inboxId: "folder-inbox", readAt: Date(timeIntervalSince1970: 1_790_000_000)
            ).items(.similarGroup).first?.keptPhoto?.id
        }
        #expect(kept(library) == "photo-47", "점수가 없으면 거리가 가장 가깝다")

        for (id, score) in [("photo-45", 30.0), ("photo-47", 10.0), ("photo-48", 500.0), ("photo-49", 20.0)] {
            let index = try #require(library.photos.firstIndex { $0.id == id })
            library.photos[index].blurScore = score
        }
        #expect(kept(library) == "photo-48")
    }
}

/// 장부에 점수를 적어 두고 목데이터 저장소로 올린다. `failures`가 남아 있으면 서버에 닿지 못한 것처럼 던진다.
private actor BlurSending {
    let repository: MockPhotoRepository
    var requests: [[BlurScore]] = []
    var failures = 0
    var rejections = 0

    init(repository: MockPhotoRepository) { self.repository = repository }

    func set(failures: Int = 0, rejections: Int = 0) {
        self.failures = failures
        self.rejections = rejections
    }

    func send(_ scores: [BlurScore]) async throws -> [BlurScore] {
        requests.append(scores)
        if failures > 0 {
            failures -= 1
            throw URLError(.notConnectedToInternet)
        }
        if rejections > 0 {
            rejections -= 1
            throw PhotoRepositoryError.invalidRequest
        }
        return try await repository.saveBlurScores(scores)
    }
}

private struct BlurScene {
    let ledger = AnalysisLedger(file: URL.temporaryDirectory.appending(path: "BlurTests-\(UUID().uuidString)/ledger.sqlite"))
    let repository: MockPhotoRepository
    let sending: BlurSending

    init() throws {
        repository = MockPhotoRepository(library: try MockLibrary.load())
        sending = BlurSending(repository: repository)
    }

    func measure(_ scores: [Photo.ID: Double], version: String = SharpnessAnalyzer.version) async throws {
        for (id, score) in scores {
            try await ledger.record(id, step: SharpnessAnalyzer.step, version: version, result: SharpnessAnalyzer.encode(score))
        }
    }

    func uploader(maxPhotos: Int = BlurScoreUploader.maxPhotos, budget: DailyAllowance? = nil) -> BlurScoreUploader {
        BlurScoreUploader(ledger: ledger, maxPhotos: maxPhotos, budget: budget) { [sending] in try await sending.send($0) }
    }

    func score(of id: Photo.ID) async throws -> Double? {
        try await repository.allPhotos().first { $0.id == id }?.blurScore
    }
}

@Suite(.timeLimit(.minutes(1)))
struct BlurScoreUploaderTests {
    /// 잰 점수를 올리고, 올린 사진은 다시 보내지 않는다.
    @Test func uploadsOnceAndRemembers() async throws {
        let scene = try BlurScene()
        try await scene.measure(["photo-01": 12.5, "photo-02": 300, "photo-06": 0])

        let report = await scene.uploader(maxPhotos: 2).upload()

        #expect(report == BlurUploadReport(sent: 3))
        #expect(try await scene.score(of: "photo-01") == 12.5)
        #expect(try await scene.score(of: "photo-06") == 0)
        #expect(await scene.sending.requests.map(\.count) == [2, 1])
        #expect(await scene.uploader().upload() == BlurUploadReport())
        #expect(await scene.sending.requests.count == 2)
    }

    /// 서버에 없는 사진(완전히 지운 사진)이 섞이면 서버가 아무것도 쓰지 않는다. 그 사진만 빼고 다시 보내고, 다시 올리지 않는다.
    @Test func dropsGonePhotosAndSendsTheRest() async throws {
        let scene = try BlurScene()
        try await scene.measure(["photo-01": 50, "photo-gone": 70])

        let report = await scene.uploader().upload()

        #expect(report == BlurUploadReport(sent: 1, gone: ["photo-gone"]))
        #expect(try await scene.score(of: "photo-01") == 50)
        #expect(await scene.uploader().upload() == BlurUploadReport())
    }

    /// 서버에 없는 사진이 섞여 아무것도 쓰지 않은 요청은 쓰기 예산을 돌려받는다. 다시 보낸 요청만 센다.
    @Test func goneRequestGivesTheBudgetBack() async throws {
        let scene = try BlurScene()
        try await scene.measure(["photo-01": 50, "photo-gone": 70])
        let budget = DailyAllowance(key: "rows", limit: 100_000, defaults: UserDefaults(suiteName: "BlurBudget-\(UUID().uuidString)")!)

        #expect(await scene.uploader(budget: budget).upload() == BlurUploadReport(sent: 1, gone: ["photo-gone"]))
        #expect(budget.remaining == 100_000 - WriteBudget.blur(1))
    }

    /// 서버에 닿지 못하면 적지 않고 멈춘다. 다음에 같은 점수를 올린다.
    @Test func offlineKeepsScoresForLater() async throws {
        let scene = try BlurScene()
        let before = try await scene.score(of: "photo-01")
        try await scene.measure(["photo-01": 50])
        await scene.sending.set(failures: 1)

        #expect(await scene.uploader().upload().isStopped)
        #expect(try await scene.score(of: "photo-01") == before)

        #expect(await scene.uploader().upload() == BlurUploadReport(sent: 1))
        #expect(try await scene.score(of: "photo-01") == 50)
    }

    /// 서버가 거절한 요청은 적지 않고 넘어가, 뒤의 요청이 막히지 않는다. 다음에 다시 해 본다.
    @Test func rejectedRequestDoesNotBlockTheRest() async throws {
        let scene = try BlurScene()
        try await scene.measure(["photo-01": 50, "photo-02": 60])
        await scene.sending.set(rejections: 1)

        let report = await scene.uploader(maxPhotos: 1).upload()

        #expect(report == BlurUploadReport(sent: 1, rejected: 1))
        #expect(try await scene.score(of: "photo-02") == 60)
        #expect(await scene.uploader().upload() == BlurUploadReport(sent: 1))
        #expect(try await scene.score(of: "photo-01") == 50)
    }

    /// 재는 방법이 바뀌어 다시 잰 점수는 다시 올린다. 다른 버전의 점수는 올리지 않는다.
    @Test func newVersionResends() async throws {
        let scene = try BlurScene()
        try await scene.measure(["photo-01": 50], version: "old")
        #expect(await scene.uploader().upload() == BlurUploadReport())

        try await scene.measure(["photo-01": 80])
        #expect(await scene.uploader().upload() == BlurUploadReport(sent: 1))
        #expect(try await scene.score(of: "photo-01") == 80)
    }

    /// 앱이 앞으로 와 분석을 돌리면, 선명도를 재고 올린다. 목데이터의 썸네일은 한 색이라 0이다.
    @MainActor
    @Test func runnerMeasuresAndUploads() async throws {
        let scene = try BlurScene()
        let queue = AnalysisQueue(
            ledger: scene.ledger, images: RepositoryThumbnailSource(repository: scene.repository), analyzers: [SharpnessAnalyzer()]
        )
        let runner = AnalysisRunner(queue: queue, blur: scene.uploader()) { ["photo-01", "photo-02"] }

        runner.resume()
        _ = await runner.finished()

        #expect(try await scene.score(of: "photo-01") == 0)
        #expect(try await scene.score(of: "photo-02") == 0)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct MockBlurScoresTests {
    /// 서버처럼 덮어쓰고, 휴지통에 있는 사진에도 쓴다.
    @Test func writesAndOverwrites() async throws {
        let repository = MockPhotoRepository(library: try MockLibrary.load())
        _ = try await repository.trashPhotos(["photo-02"], confirmedCount: 1, changeId: PhotoChange.newId())

        _ = try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: 10), BlurScore(id: "photo-02", blurScore: 5)])
        _ = try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: 20)])

        #expect(try await repository.allPhotos().first { $0.id == "photo-01" }?.blurScore == 20)
        #expect(try await repository.trashedPhotos().first { $0.id == "photo-02" }?.photo.blurScore == 5)
    }

    /// 없는 사진이 섞이면 아무것도 쓰지 않는다. 같은 사진이 두 번 있거나 음수면 거절한다.
    @Test func rejectsWithoutWriting() async throws {
        let repository = MockPhotoRepository(library: try MockLibrary.load())
        let before = try await repository.allPhotos().first { $0.id == "photo-01" }?.blurScore
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-x")) {
            try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: 10), BlurScore(id: "photo-x", blurScore: 1)])
        }
        #expect(try await repository.allPhotos().first { $0.id == "photo-01" }?.blurScore == before)
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: 1), BlurScore(id: "photo-01", blurScore: 2)])
        }
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: -1)])
        }
    }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPSaveBlurScoresTests {
    /// `POST /photos/blur`가 서버의 모양으로 나가고 답을 읽는다. 없는 사진은 `photoNotFound`다. 보내지 못한 변경으로 남기지 않는다.
    @Test func sendsWhatTheServerExpects() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        server.on(
            "POST", "/photos/blur",
            .json(200, #"{"photos":[{"id":"photo-01","blur_score":12.5}]}"#),
            .json(404, #"{"error":"photo_not_found","photo_ids":["photo-x"]}"#)
        )

        let saved = try await repository.saveBlurScores([BlurScore(id: "photo-01", blurScore: 12.5)])

        #expect(saved == [BlurScore(id: "photo-01", blurScore: 12.5)])
        let sent = try #require(server.writeLog.last)
        #expect(sent.json as NSDictionary == ["photos": [["id": "photo-01", "blur_score": 12.5]]])
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-x")) {
            try await repository.saveBlurScores([BlurScore(id: "photo-x", blurScore: 1)])
        }
        #expect(try await repository.sender.unsent().isEmpty)
    }

    /// 목록의 `blur_score`를 읽는다. 아직 재지 않은 사진(null, 없는 칸)은 nil이다.
    @Test func photoReadsBlurScore() throws {
        var json = try #require(JSONSerialization.jsonObject(
            with: APIClient.encoder.encode(try MockLibrary.load().photos[0])
        ) as? [String: Any])
        json["blur_score"] = 42.5
        #expect(try APIClient.decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)).blurScore == 42.5)
        json["blur_score"] = NSNull()
        #expect(try APIClient.decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)).blurScore == nil)
        json.removeValue(forKey: "blur_score")
        #expect(try APIClient.decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)).blurScore == nil)
    }
}
