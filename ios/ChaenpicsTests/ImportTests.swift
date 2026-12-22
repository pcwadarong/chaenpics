import Foundation
import Testing
@testable import Chaenpics

/// 큐를 몇 번 돌리라고 했는지 센다.
@MainActor
private final class ResumeLog {
    private(set) var count = 0
    func resume() { count += 1 }
}

/// 가져오기 화면의 규칙. 사진 앱은 가짜(`MockPhotoLibrary`), 큐는 진짜, 서버는 `FakeUploadServer`다.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct ImportTests {
    private let directory = URL.temporaryDirectory.appending(path: "import-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func photo(_ id: String, _ seed: Int, daysLater: Int = 0, kind: Photo.Kind = .photo) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: LibraryAsset(
                id: id, kind: kind, takenAt: day.addingTimeInterval(Double(daysLater) * 86_400), width: 64, height: 48, duration: nil
            ),
            files: [(LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"),
                     imageData(.jpeg, width: 100 + seed, height: 80, hasLocation: false))]
        )
    }

    private func model(
        _ library: MockPhotoLibrary, server: FakeUploadServer = FakeUploadServer(), known: KnownOriginals = KnownOriginals(),
        log: ResumeLog = ResumeLog()
    ) -> ImportModel {
        ImportModel(
            library: library, queue: UploadQueue(directory: directory, library: library, server: server),
            known: { known }, resume: { _ in log.resume() }
        )
    }

    private func ids(_ candidates: ImportModel.Candidates?) -> [String] { candidates?.fresh.map(\.id) ?? [] }

    // MARK: 새 사진

    @Test("앱을 열면 서버에도 큐에도 없는 사진만 새 사진으로 세고, 누르기 전에는 큐에 넣지 않아야 한다")
    func countsNewWithoutImporting() async throws {
        let library = MockPhotoLibrary((1...4).map { photo("a\($0)", $0) })
        let model = model(library, known: KnownOriginals(assetIds: ["a1"]))
        try await model.queue.open()
        try await model.queue.add([photo("a2", 2).asset])

        await model.load()

        #expect(model.newPhotos?.total == 4)
        #expect(ids(model.newPhotos) == ["a3", "a4"])
        #expect(await model.queue.items.map(\.id) == ["a2"], "열 때는 세기만 한다")
    }

    @Test("새 사진 가져오기를 누르면 새 사진만 큐에 넣고 큐를 돌리며, 다시 누르면 넣을 것이 없어야 한다")
    func importsNewOnTap() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let log = ResumeLog()
        let model = model(library, known: KnownOriginals(assetIds: ["a1"]), log: log)
        await model.load()

        await model.importNew()

        #expect(await model.queue.items.map(\.id) == ["a2", "a3"])
        #expect(log.count == 1)
        #expect(model.notice == "2장을 올릴 차례에 넣었어요")
        #expect(ids(model.newPhotos).isEmpty)

        await model.importNew()
        #expect(await model.queue.items.count == 2)
        #expect(model.notice == "새로 가져올 사진이 없어요")
    }

    @Test("사진 앱 권한을 아직 묻지 않았으면 열 때 묻지 않고, 세지도 넣지도 않아야 한다")
    func noAccessDoesNothing() async throws {
        let library = MockPhotoLibrary([photo("a1", 1)], access: .notDetermined)
        let log = ResumeLog()
        let model = model(library, log: log)

        await model.load()
        await model.importNew()

        #expect(model.newPhotos == nil)
        #expect(!model.canAdd)
        #expect(await model.queue.items.isEmpty)
        #expect(log.count == 0)
        #expect(await library.access() == .notDetermined, "권한 확인창은 사용자가 허용을 누를 때만 뜬다")

        await model.requestAccess()
        #expect(ids(model.newPhotos) == ["a1"])
    }

    @Test("큐 저장 파일을 읽지 못하면 넣기를 막고 파일을 덮어쓰지 않아야 한다")
    func damagedStoreBlocksImport() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = directory.appending(path: "queue.json")
        let damaged = Data("{\"version\": 2, \"items\": [".utf8)
        try damaged.write(to: store)
        let model = model(MockPhotoLibrary([photo("a1", 1)]))

        await model.load()
        await model.importNew()

        #expect(model.isStoreDamaged)
        #expect(!model.canAdd)
        #expect(try Data(contentsOf: store) == damaged)
    }

    // MARK: 기간과 직접 고르기

    private func instant(_ text: String) throws -> Date { try Date(text, strategy: .iso8601) }

    @Test("기간은 고른 두 날을 모두 담고, 날은 폰의 시간대로 나눠야 한다")
    func periodCoversBothDays() throws {
        var seoul = Calendar(identifier: .gregorian)
        seoul.timeZone = try #require(TimeZone(identifier: "Asia/Seoul"))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        // 서울 2026-12-18 12:10, 2026-12-19 12:10
        let first = day, last = day.addingTimeInterval(86_400)

        let inSeoul = ImportModel.period(from: first, to: last, calendar: seoul)
        #expect(inSeoul.start == (try instant("2026-12-17T15:00:00Z")), "서울 12월 18일 0시")
        #expect(inSeoul.end == (try instant("2026-12-19T15:00:00Z")), "서울 12월 20일 0시")
        #expect(ImportModel.period(from: last, to: first, calendar: seoul) == inSeoul, "거꾸로 골라도 같다")

        let inUTC = ImportModel.period(from: first, to: last, calendar: utc)
        #expect(inUTC.start == (try instant("2026-12-18T00:00:00Z")))
        #expect(inUTC.end == (try instant("2026-12-20T00:00:00Z")))
    }

    @Test("기간으로 가져오면 그 기간의 새 사진만, 직접 고르면 고른 새 사진만 넣어야 한다")
    func importsPeriodAndPicked() async throws {
        let library = MockPhotoLibrary([photo("old", 1, daysLater: -10), photo("in1", 2), photo("in2", 3, daysLater: 1), photo("late", 4, daysLater: 5)])
        let model = model(library, known: KnownOriginals(assetIds: ["in2"]))
        await model.load()
        let period = ImportModel.period(from: day, to: day.addingTimeInterval(86_400), calendar: .current)

        await model.importPeriod(period)

        #expect(model.periodPhotos?.total == 2)
        #expect(await model.queue.items.map(\.id) == ["in1"])

        await model.importPicked(["late", "in1"])
        #expect(model.pickedPhotos?.total == 2)
        #expect(await model.queue.items.map(\.id) == ["in1", "late"])
        #expect(ids(model.newPhotos) == ["old"])
    }

    // MARK: 진행률

    @Test("진행률은 이번에 올리기 시작한 묶음 안에서 세고, 다 끝난 뒤 넣으면 새 묶음이어야 한다")
    func progressCountsTheBatch() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let model = model(library)
        await model.load()
        await model.importPicked(["a1", "a2"])
        #expect(model.progress == (0, 2))

        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.progress == (2, 2))
        #expect(model.summary.recorded == 2)

        await model.importPicked(["a3"])
        #expect(model.progress == (0, 1))
    }

    // MARK: 실패와 올릴 수 없는 사진

    @Test("실패한 사진은 다시 올리기로 실패한 것만 다시 올릴 차례로 돌아가야 한다")
    func retriesFailed() async throws {
        let library = MockPhotoLibrary([photo("a1", 1), photo("a2", 2)])
        await library.makeUnreadable(.original, of: "a1")
        let log = ResumeLog()
        let model = model(library, log: log)
        await model.load()
        await model.importNew()
        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.failedItems.map(\.id) == ["a1"])

        await model.retryFailed()

        #expect(model.failedItems.isEmpty)
        #expect(model.items.filter(\.isPending).map(\.id) == ["a1"])
        #expect(log.count == 2)
    }

    @Test("영상 없이 기록된 같은 사진 때문에 멈춘 사진은, 서버에서 그 사진이 지워진 뒤 다시 시도하면 올라가야 한다")
    func retriesStoppedAfterServerChanges() async throws {
        let still = imageData(.jpeg, width: 140, height: 90, hasLocation: false)
        let live = MockPhotoLibrary.Item(
            asset: LibraryAsset(id: "live", kind: .live, takenAt: day, width: 64, height: 48, duration: nil),
            files: [
                (LibraryResource(role: .original, fileName: "IMG_L.JPG", uti: "public.jpeg"), still),
                (LibraryResource(role: .pairedVideo, fileName: "IMG_L.MOV", uti: "com.apple.quicktime-movie"), Data("motion".utf8)),
            ]
        )
        let library = MockPhotoLibrary([live]), server = FakeUploadServer()
        await server.storeStillOnly(sha256: still.sha256)
        let model = model(library, server: server)
        await model.load()
        await model.importNew()
        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.stoppedItems.map(\.state) == [.notUploadable(.recordedWithoutLiveVideo)])

        await server.forgetPhoto(sha256: still.sha256)
        await model.retryStopped("live")
        try await model.queue.run(known: KnownOriginals())
        await model.refresh()

        guard case let .recorded(recorded) = model.items.first?.state else {
            Issue.record("다시 시도한 사진이 기록되지 않음: \(String(describing: model.items.first?.state))")
            return
        }
        #expect(recorded.isFullyBackedUp)
    }

    @Test("올릴 수 없는 사진만 치울 수 있고, 치우면 새 사진으로 다시 세야 한다. 기록되거나 올릴 차례인 사진은 치우지 않는다")
    func removesOnlyStopped() async throws {
        // 고친 버전만 있고 원본이 없는 사진. 사진 앱 목록에는 있지만 올릴 수 없다.
        let broken = MockPhotoLibrary.Item(
            asset: LibraryAsset(id: "broken", kind: .photo, takenAt: day, width: 64, height: 48, duration: nil),
            files: [(LibraryResource(role: .alternate, fileName: "IMG_B.JPG", uti: "public.jpeg"), Data([1, 2, 3]))]
        )
        let library = MockPhotoLibrary([broken, photo("ok", 2), photo("wait", 3)])
        let model = model(library)
        await model.load()
        await model.importPicked(["broken", "ok"])
        try await model.queue.run(known: KnownOriginals())
        try await model.queue.add([photo("wait", 3).asset])
        await model.refresh()
        #expect(model.stoppedItems.map(\.state) == [.notUploadable(.missingOriginal)])

        #expect(try await model.queue.remove("ok") == false, "기록된 사진은 사진 앱에서 지워도 되는지의 근거라 치우지 않는다")
        #expect(try await model.queue.remove("wait") == false, "올릴 차례인 사진은 치우지 않는다")
        #expect(try await model.queue.retryStopped("broken") == false, "원본이 없는 사진은 다시 해도 같다")

        await model.remove("broken")

        #expect(await model.queue.items.map(\.id) == ["ok", "wait"])
        #expect(ids(model.newPhotos) == ["broken"])
        #expect(await library.access() == .authorized)
    }

    // MARK: 상태 한 줄

    @Test("와이파이에서만 올리기일 때 셀룰러면 와이파이를 기다리는 중이고, 끄면 올리는 중이어야 한다")
    func statusSeparatesWaitingForWifi() {
        #expect(UploadStatus(remaining: 3, wifiOnly: true, path: .cellular) == .waitingForWifi(remaining: 3))
        #expect(UploadStatus(remaining: 3, wifiOnly: false, path: .cellular) == .uploading(remaining: 3))
        #expect(UploadStatus(remaining: 3, wifiOnly: true, path: .wifi) == .uploading(remaining: 3))
        #expect(UploadStatus(remaining: 3, wifiOnly: true, path: .offline) == .offline(remaining: 3))
        #expect(UploadStatus(remaining: 0, wifiOnly: true, path: .cellular) == .idle)
        #expect(UploadStatus(remaining: 1_234, wifiOnly: true, path: .cellular).text == "와이파이를 기다리는 중 · 남은 1,234장")
    }

    // MARK: 화면

    @Test("화면에 실패한 사진과 이유가 보이고, 다시 올리기를 누르면 다시 올릴 차례로 돌아가 셀룰러에서는 와이파이를 기다린다고 보여야 한다")
    func screenShowsFailuresAndRetries() async throws {
        let library = MockPhotoLibrary([photo("a1", 1), photo("a2", 2)])
        await library.makeUnreadable(.original, of: "a1")
        let model = model(library)
        await model.load()
        await model.importNew()
        try await model.queue.run(known: KnownOriginals())
        model.notice = nil

        UserDefaults.standard.removeObject(forKey: UploadSettings.wifiOnlyKey)
        let screen = try HostedScreen(ImportScreen(model: model, network: NetworkWatch(fixed: .cellular)))
        try await screen.find("실패한 사진 1장")
        try await screen.find("올림 확인, 1장")
        #expect(screen.elements.contains { ($0.accessibilityLabel ?? "").contains(UploadFailure.libraryUnreadable.text) })

        try await screen.tap("다시 올리기")
        try await screen.find("1장을 다시 올려요")
        #expect(await model.queue.items.filter(\.isPending).map(\.id) == ["a1"])
        try await screen.find("와이파이를 기다리는 중 · 남은 1장")
    }
}
