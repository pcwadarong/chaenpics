import Foundation
import Testing
@testable import Chaenpics

/// 큐를 몇 번 돌리라고 했는지 센다.
@MainActor
private final class ResumeLog {
    private(set) var count = 0
    func resume() { count += 1 }
}

/// 사진 앱을 바꿔 끼우고, 한 사진을 꺼내는 자리에서 멈춰 세울 수 있는 가짜 사진 앱.
private actor SwitchableLibrary: PhotoLibrarySource {
    private var library: MockPhotoLibrary
    private var held: LibraryAsset.ID?
    private var release: CheckedContinuation<Void, Never>?
    private(set) var isHolding = false
    private var isListingHeld = false
    private var listingRelease: CheckedContinuation<Void, Never>?
    private(set) var isHoldingListing = false

    init(_ library: MockPhotoLibrary) { self.library = library }

    /// 다음 목록 읽기(새 사진, 기간, 고른 사진 세기)를 `releaseListing()`까지 멈춘다.
    /// 풀린 뒤 그 읽기가 취소됐으면 실제 사진 앱처럼 던진다.
    func holdNextListing() { isListingHeld = true }

    func releaseListing() {
        listingRelease?.resume()
        listingRelease = nil
    }

    private func waitIfListingHeld() async throws {
        guard isListingHeld else { return }
        isListingHeld = false
        isHoldingListing = true
        await withCheckedContinuation { listingRelease = $0 }
        isHoldingListing = false
        try Task.checkCancellation()
    }

    func replace(with library: MockPhotoLibrary) { self.library = library }

    /// 다음에 이 사진을 꺼낼 때 `resume()`까지 멈춘다.
    func hold(_ id: LibraryAsset.ID) { held = id }

    func resume() {
        release?.resume()
        release = nil
    }

    func access() async -> LibraryAccess { await library.access() }
    func requestAccess() async -> LibraryAccess { await library.requestAccess() }
    func assets(takenIn period: DateInterval) async throws -> [LibraryAsset] {
        try await waitIfListingHeld()
        return try await library.assets(takenIn: period)
    }

    func assets(ids: [LibraryAsset.ID]) async throws -> [LibraryAsset] {
        try await waitIfListingHeld()
        return try await library.assets(ids: ids)
    }
    func write(_ resource: LibraryResource, of id: LibraryAsset.ID, to url: URL) async throws {
        try await library.write(resource, of: id, to: url)
    }

    func resources(of id: LibraryAsset.ID) async throws -> [LibraryResource] {
        if id == held {
            held = nil
            isHolding = true
            await withCheckedContinuation { release = $0 }
            isHolding = false
        }
        return try await library.resources(of: id)
    }

    func deletionCautions(of ids: [LibraryAsset.ID]) async throws -> [LibraryAsset.ID: LibraryCaution] {
        try await library.deletionCautions(of: ids)
    }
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
        _ library: any PhotoLibrarySource, server: FakeUploadServer = FakeUploadServer(), known: KnownOriginals = KnownOriginals(),
        trashed: Set<LibraryAsset.ID> = [], log: ResumeLog = ResumeLog(), serverAnswers: @escaping @MainActor () -> Bool = { true }
    ) -> ImportModel {
        ImportModel(
            library: library, queue: UploadQueue(directory: directory, library: library, server: server),
            server: { serverAnswers() ? ImportModel.ServerPhotos(known: known, trashedAssetIds: trashed) : nil },
            resume: { _ in log.resume() }
        )
    }

    private func ids(_ candidates: ImportModel.Candidates?) -> [String] { candidates?.fresh.map(\.id) ?? [] }

    /// 가져오기 버튼을 누르고 확인 시트에서 가져오기를 누른 것과 같다.
    private func confirmAndImport(_ model: ImportModel, _ candidates: ImportModel.Candidates?) async {
        guard let confirmation = model.confirmation(for: candidates) else { return }
        await model.importConfirmed(confirmation)
    }

    // MARK: 새 사진

    @Test("앱을 떠날 때 센 새 사진에 이번 주 스크린샷이 있으면 알림을 보내고, 서버 목록을 받지 못해 세지 못했으면 보내지 않아야 한다")
    func checksPhoneNotificationsFromNewPhotos() async throws {
        let library = MockPhotoLibrary([photo("s1", 1, kind: .screenshot), photo("s2", 2, kind: .screenshot), photo("a3", 3)])
        let defaults = try #require(UserDefaults(suiteName: "ImportNotificationTests-\(UUID())"))
        var answers = false
        let model = model(library, known: KnownOriginals(assetIds: ["s2"]), serverAnswers: { answers })
        let center = FakeNotificationCenter()
        let notifier = PhoneNotifier(center: center, defaults: defaults)

        await model.load()
        #expect(model.newPhotos == nil)
        #expect(await notifier.checkNewPhotos(in: model, now: day).isEmpty)

        answers = true
        await model.load()
        #expect(await notifier.checkNewPhotos(in: model, now: day) == [.weeklyScreenshots])
        // 이미 서버에 있는 s2는 세지 않는다.
        #expect(await center.added == [AppNotification.weeklyScreenshots(count: 1)])
    }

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

        let confirmation = try #require(model.confirmation(for: model.newPhotos))
        #expect(confirmation.assets.map(\.id) == ["a2", "a3"])
        #expect(await model.queue.items.isEmpty, "확인 시트를 열기만 해서는 넣지 않는다")

        await model.importConfirmed(confirmation)

        #expect(await model.queue.items.map(\.id) == ["a2", "a3"])
        #expect(log.count == 1)
        #expect(model.notice == "2장을 올릴 차례에 넣었어요")
        #expect(model.lastAdded == ["a2", "a3"])
        #expect(ids(model.newPhotos).isEmpty)
        #expect(model.confirmation(for: model.newPhotos) == nil, "넣을 것이 없으면 확인 시트도 없다")
    }

    @Test("확인한 뒤 사진 앱에 사진이 늘어도 확인 시트에 보인 그 사진만 넣고, 늘어난 사진은 새 사진으로 남아야 한다")
    func importsExactlyWhatWasConfirmed() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary([photo("a1", 1), photo("a2", 2)]))
        let model = model(library)
        await model.load()
        let confirmation = try #require(model.confirmation(for: model.newPhotos))

        await library.replace(with: MockPhotoLibrary((1...4).map { photo("a\($0)", $0) }))
        await model.importConfirmed(confirmation)

        #expect(await model.queue.items.map(\.id) == ["a1", "a2"])
        #expect(model.notice == "2장을 올릴 차례에 넣었어요")
        #expect(ids(model.newPhotos) == ["a3", "a4"])
    }

    @Test("되돌리면 방금 넣은 사진 중 아직 올리기 시작하지 않은 것만 빼고, 꺼내는 중인 사진은 그대로 올려야 한다")
    func undoRemovesOnlyNotStarted() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary((1...3).map { photo("a\($0)", $0) }))
        let model = model(library)
        await model.load()
        await confirmAndImport(model, model.newPhotos)
        #expect(model.lastAdded == ["a1", "a2", "a3"])

        await library.hold("a1")
        let run = Task { try await model.queue.run(known: KnownOriginals()) }
        while !(await library.isHolding) { await Task.yield() }

        await model.undoAdd()

        #expect(await model.queue.items.map(\.id) == ["a1"], "꺼내는 중인 사진은 run이 상태를 쓸 자리라 빼지 않는다")
        #expect(model.notice == "2장을 넣기 전으로 돌렸어요. 1장은 이미 올리기 시작해서 그대로 올려요")
        #expect(model.lastAdded.isEmpty, "한 번만 되돌린다")
        #expect(ids(model.newPhotos) == ["a2", "a3"])

        await library.resume()
        try await run.value
        await model.refresh()
        #expect(model.summary.recorded == 1, "되돌리기가 끼어들어도 run은 멈추지 않는다")
    }

    @Test("되돌리기는 기록되거나 꺼낸 사진, 이번에 넣지 않은 사진은 건드리지 않아야 한다")
    func undoLeavesStartedAndOlder() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let model = model(library)
        await model.load()
        await confirmAndImport(model, model.newPhotos)
        try await model.queue.run(known: KnownOriginals())

        #expect(try await model.queue.cancel(["a1", "a2", "a3"]) == 0, "기록된 사진은 빼지 않는다")
        #expect(await model.queue.items.count == 3)
    }

    @Test("고른 사진을 바꾸면 새로 세는 동안 옛 결과를 비워, 그사이 눌러도 옛 선택을 넣지 않아야 한다")
    func recountClearsOldSelection() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary((1...3).map { photo("a\($0)", $0) }))
        let model = model(library)
        await model.load()
        await model.countPicked(["a1"])
        #expect(ids(model.pickedPhotos) == ["a1"])

        await library.holdNextListing()
        let recount = Task { await model.countPicked(["a2"]) }
        while !(await library.isHoldingListing) { await Task.yield() }

        #expect(model.pickedPhotos == nil, "옛 결과가 남으면 버튼이 켜져 고르지 않은 a1이 들어간다")
        #expect(model.confirmation(for: model.pickedPhotos) == nil)

        await library.releaseListing()
        await recount.value
        #expect(ids(model.pickedPhotos) == ["a2"])
    }

    @Test("먼저 시작한 세기의 답이 늦게 와도 나중에 고른 결과를 덮지 않아야 한다")
    func lateAnswerDoesNotWin() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary((1...3).map { photo("a\($0)", $0) }))
        let model = model(library)
        await model.load()

        await library.holdNextListing()
        let first = Task { await model.countPicked(["a1"]) }
        while !(await library.isHoldingListing) { await Task.yield() }
        await model.countPicked(["a2"])
        #expect(ids(model.pickedPhotos) == ["a2"])

        await library.releaseListing()
        await first.value
        #expect(ids(model.pickedPhotos) == ["a2"], "늦게 온 옛 답이 덮으면 고른 a2 대신 a1이 들어간다")
    }

    @Test("세는 중에 화면을 나가 세기가 취소되어도 홈과 같이 쓰는 새 사진 수를 지우지 않아야 한다")
    func cancelledCountKeepsNewPhotos() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary((1...3).map { photo("a\($0)", $0) }))
        let model = model(library)
        await model.load()
        #expect(ids(model.newPhotos) == ["a1", "a2", "a3"])

        await library.holdNextListing()
        let leaving = Task { await model.countNew() }
        while !(await library.isHoldingListing) { await Task.yield() }
        leaving.cancel()
        await library.releaseListing()
        await leaving.value

        #expect(ids(model.newPhotos) == ["a1", "a2", "a3"], "지우면 홈의 새 사진 알림이 사라진다")
    }

    @Test("켠 직후 홈이 세는 사이 가져오기 화면을 열었다 바로 나가도, 홈의 세기가 끝나면 새 사진 수를 써야 한다")
    func earlierCountWritesWhenLaterIsCancelled() async throws {
        let library = SwitchableLibrary(MockPhotoLibrary((1...3).map { photo("a\($0)", $0) }))
        let model = model(library)

        // 켤 때 홈이 처음 센다.
        await library.holdNextListing()
        let home = Task { await model.load() }
        while !(await library.isHoldingListing) { await Task.yield() }
        // 가져오기 화면의 세기. 시작하자마자 화면을 나가 취소된다.
        let screen = Task { await model.countNew() }
        screen.cancel()
        await screen.value
        #expect(model.newPhotos == nil)

        await library.releaseListing()
        await home.value
        #expect(ids(model.newPhotos) == ["a1", "a2", "a3"], "마지막 세기만 쓰면 홈 배너가 다음에 앞으로 올 때까지 뜨지 않는다")
    }

    @Test("서버 목록을 받지 못하면 새 사진을 세지 않고, 앱 휴지통에 있는 사진은 새 사진으로 세지 않아야 한다")
    func countsOnlyWithServerListAndSkipsTrash() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        var answers = false
        let model = model(library, trashed: ["a2"], serverAnswers: { answers })

        await model.load()
        #expect(model.newPhotos == nil, "이미 올린 사진까지 새 사진으로 셀 수 있어 수를 보이지 않는다")
        #expect(model.isServerUnknown)

        answers = true
        await model.countNew()
        #expect(!model.isServerUnknown)
        #expect(ids(model.newPhotos) == ["a1", "a3"])
    }

    @Test("확인 시트의 크기는 사진은 화소, 영상은 길이와 해상도로 어림한다")
    func estimatesSize() {
        let photo = LibraryAsset(id: "p", kind: .photo, takenAt: day, width: 4_032, height: 3_024, duration: nil)
        let video = LibraryAsset(id: "v", kind: .video, takenAt: day, width: 3_840, height: 2_160, duration: .seconds(10))
        #expect(photo.estimatedBytes == 3_048_192)
        #expect(video.estimatedBytes == 60_000_000)
        #expect(ImportModel.Confirmation(assets: [photo, video]).estimatedBytes.byteText == "63.0MB")
    }

    @Test("사진 앱 권한을 아직 묻지 않았으면 열 때 묻지 않고, 세지도 넣지도 않아야 한다")
    func noAccessDoesNothing() async throws {
        let library = MockPhotoLibrary([photo("a1", 1)], access: .notDetermined)
        let log = ResumeLog()
        let model = model(library, log: log)

        await model.load()
        await confirmAndImport(model, model.newPhotos)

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
        #expect(model.confirmation(for: model.newPhotos) != nil)
        await confirmAndImport(model, model.newPhotos)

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

        await model.countPeriod(period)
        await confirmAndImport(model, model.periodPhotos)

        #expect(model.periodPhotos?.total == 2)
        #expect(await model.queue.items.map(\.id) == ["in1"])

        await model.countPicked(["late", "in1"])
        await confirmAndImport(model, model.pickedPhotos)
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
        await model.countPicked(["a1", "a2"])
        await confirmAndImport(model, model.pickedPhotos)
        #expect(model.progress == (0, 2))

        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.progress == (2, 2))
        #expect(model.summary.recorded == 2)

        await model.countPicked(["a3"])
        await confirmAndImport(model, model.pickedPhotos)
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
        await confirmAndImport(model, model.newPhotos)
        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.failedItems.map(\.id) == ["a1"])

        await model.retryFailed()

        #expect(model.progress == (0, 1), "끝난 묶음에 다시 올릴 사진이 생기면 새 묶음으로 센다")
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
        await confirmAndImport(model, model.newPhotos)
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
        await model.countPicked(["broken", "ok"])
        await confirmAndImport(model, model.pickedPhotos)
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
        #expect(ids(model.pickedPhotos) == ["broken"], "고른 사진의 수도 다시 센다")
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
        await confirmAndImport(model, model.newPhotos)
        try await model.queue.run(known: KnownOriginals())
        model.dismissNotice()

        UserDefaults.standard.removeObject(forKey: UploadSettings.wifiOnlyKey)
        let screen = try HostedScreen(ImportScreen(model: model, network: NetworkPathWatch(fixed: .cellular)))
        try await screen.find("실패한 사진 1장")
        try await screen.find("올림 확인, 1장")
        #expect(screen.elements.contains { ($0.accessibilityLabel ?? "").contains(UploadFailure.libraryUnreadable.text) })

        try await screen.tap("다시 올리기")
        try await screen.find("1장을 다시 올려요")
        #expect(await model.queue.items.filter(\.isPending).map(\.id) == ["a1"])
        try await screen.find("와이파이를 기다리는 중 · 남은 1장")
    }
}
