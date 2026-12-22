import Foundation
import os
import Testing
@testable import Chaenpics

/// iOS가 준 작업 대신 만료를 걸 수 있고, 끝났다는 신호를 받은 순서대로 남긴다.
private final class FakeRefreshTask: Sendable {
    private let state: OSAllocatedUnfairLock<(expiration: (@Sendable () -> Void)?, completions: [Bool])>
    let handle: RefreshTaskHandle

    init() {
        let state = OSAllocatedUnfairLock<(expiration: (@Sendable () -> Void)?, completions: [Bool])>(
            initialState: (expiration: nil, completions: [])
        )
        self.state = state
        handle = RefreshTaskHandle(
            setExpiration: { handler in state.withLock { $0.expiration = handler } },
            complete: { success in state.withLock { $0.completions.append(success) } }
        )
    }

    var completions: [Bool] { state.withLock { $0.completions } }

    func expire() { state.withLock { $0.expiration }?() }
}

/// 예약한 때를 남긴다.
@MainActor
private final class ScheduleLog {
    private(set) var dates: [Date] = []
    func append(_ date: Date) { dates.append(date) }
}

/// 목록을 읽는 자리에서 취소될 때까지 멈추는 사진 앱. iOS가 준 시간을 다 쓰는 큰 보관함을 흉내 낸다.
private actor SlowLibrary: PhotoLibrarySource {
    private(set) var isListing = false

    func access() async -> LibraryAccess { .authorized }
    func requestAccess() async -> LibraryAccess { .authorized }
    func assets(takenIn period: DateInterval) async throws -> [LibraryAsset] {
        isListing = true
        try await Task.sleep(for: .seconds(60))
        return []
    }
    func assets(ids: [LibraryAsset.ID]) async throws -> [LibraryAsset] { [] }
    func resources(of id: LibraryAsset.ID) async throws -> [LibraryResource] { [] }
    func write(_ resource: LibraryResource, of id: LibraryAsset.ID, to url: URL) async throws {}
    func deletionCautions(of ids: [LibraryAsset.ID]) async throws -> [LibraryAsset.ID: LibraryCaution] { [:] }
}

/// 허용 상태를 묻는 자리에서 `release()`까지 멈추는 알림 센터. 알림을 넘기기 직전에 만료가 오는 때를 흉내 낸다.
private actor HeldNotificationCenter: NotificationCenterClient {
    private(set) var added: [AppNotification] = []
    private(set) var isHolding = false
    private var held: CheckedContinuation<Void, Never>?

    func access() async -> NotificationAccess {
        isHolding = true
        await withCheckedContinuation { held = $0 }
        return .allowed
    }

    func release() { held?.resume() }
    func requestAccess() async -> NotificationAccess { .allowed }
    func add(_ notification: AppNotification) async throws { added.append(notification) }
    func remove(_ kind: AppNotification.Kind) async {}
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct PhotoCheckTaskTests {
    private let directory = URL.temporaryDirectory.appending(path: "photo-check-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let defaults = UserDefaults(suiteName: "PhotoCheckTaskTests-\(UUID())")!
    /// 2026-12-18 03:10:00 UTC. 어느 시간대에서도 같은 주(12-13 일요일부터)다.
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func screenshot(_ id: String) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: LibraryAsset(id: id, kind: .screenshot, takenAt: day, width: 64, height: 48, duration: nil), files: []
        )
    }

    private func model(_ library: any PhotoLibrarySource, serverAnswers: Bool = true) -> ImportModel {
        ImportModel(
            library: library, queue: UploadQueue(directory: directory, library: library, server: FakeUploadServer()),
            server: { serverAnswers ? ImportModel.ServerPhotos() : nil }, resume: { _ in }
        )
    }

    private func checker(
        _ center: FakeNotificationCenter, model: @escaping @MainActor () -> ImportModel?, scheduled: @escaping @MainActor (Date) -> Void = { _ in }
    ) -> PhotoCheckTask {
        PhotoCheckTask(
            notifier: PhoneNotifier(center: center, defaults: defaults), makeModel: model, schedule: scheduled, clock: { day }
        )
    }

    @Test("깨우면 다음 깨우기를 예약하고, 이번 주 스크린샷이 있으면 알림을 보낸 뒤 끝났다고 알려야 한다")
    func sendsAndReschedules() async {
        let center = FakeNotificationCenter()
        let library = MockPhotoLibrary([screenshot("s1"), screenshot("s2")])
        let scheduled = ScheduleLog()
        let task = FakeRefreshTask()

        await checker(center, model: { model(library) }, scheduled: { scheduled.append($0) }).handle(task.handle).value

        #expect(scheduled.dates == [day.addingTimeInterval(PhotoCheckTask.interval)])
        #expect(await center.added == [AppNotification.weeklyScreenshots(count: 2)])
        #expect(task.completions == [true])
    }

    @Test("일주일 안에 다시 깨워도 같은 알림을 보내지 않고, 서버 목록을 받지 못하면 보내지 않아야 한다")
    func keepsWeeklyLimitAndNeedsServer() async {
        let center = FakeNotificationCenter()
        let library = MockPhotoLibrary([screenshot("s1")])

        let offline = FakeRefreshTask()
        await checker(center, model: { model(library, serverAnswers: false) }).handle(offline.handle).value
        #expect(await center.added.isEmpty)
        // 세지 못한 것은 실패가 아니다. 다음 깨우기에 다시 센다.
        #expect(offline.completions == [true])

        let checker = checker(center, model: { model(library) })
        await checker.handle(FakeRefreshTask().handle).value
        await checker.handle(FakeRefreshTask().handle).value
        #expect(await center.added.count == 1)
    }

    @Test("목데이터 빌드처럼 셀 모델이 없으면 아무것도 보내지 않고 바로 끝나야 한다")
    func noModel() async {
        let center = FakeNotificationCenter()
        let task = FakeRefreshTask()
        await checker(center, model: { nil }).handle(task.handle).value
        #expect(await center.added.isEmpty)
        #expect(task.completions == [true])
    }

    @Test("시간이 다 되면 읽기를 멈추고 실패로 한 번만 끝났다고 알리며, 알림을 보내지 않아야 한다")
    func expirationFinishesOnce() async {
        let center = FakeNotificationCenter()
        let library = SlowLibrary()
        let task = FakeRefreshTask()
        let running = checker(center, model: { model(library) }).handle(task.handle)
        while await !library.isListing { await Task.yield() }

        task.expire()
        #expect(task.completions == [false])
        await running.value
        #expect(task.completions == [false])
        #expect(await center.added.isEmpty)
    }

    @Test("알림을 넘기기 직전에 시간이 다 되면 넘기지도, 보낸 것으로 남기지도 않아야 한다")
    func expirationBeforeAddSendsNothing() async {
        let center = HeldNotificationCenter()
        let library = MockPhotoLibrary([screenshot("s1")])
        let task = FakeRefreshTask()
        let checker = PhotoCheckTask(
            notifier: PhoneNotifier(center: center, defaults: defaults), makeModel: { model(library) }, schedule: { _ in },
            clock: { day }
        )
        let running = checker.handle(task.handle)
        while await !center.isHolding { await Task.yield() }

        task.expire()
        await center.release()
        await running.value

        #expect(task.completions == [false])
        #expect(await center.added.isEmpty)
        #expect(NotificationLimiter(defaults: defaults).lastSent(.weeklyScreenshots) == nil)
    }

    @Test("앱을 떠날 때의 확인과 iOS가 깨운 확인이 겹쳐도 같은 알림은 한 번만 보내야 한다")
    func overlappingChecksSendOnce() async {
        let center = FakeNotificationCenter()
        let notifier = PhoneNotifier(center: center, defaults: defaults)
        let notification = AppNotification.weeklyScreenshots(count: 1)

        async let first = notifier.send([notification], now: day)
        async let second = notifier.send([notification], now: day)
        let sent = await [first, second]

        #expect(sent.flatMap(\.self) == [.weeklyScreenshots])
        #expect(await center.added == [notification])
    }
}
