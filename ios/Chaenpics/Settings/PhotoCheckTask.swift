import BackgroundTasks
import os

/// iOS가 가끔 앱을 깨울 때 사진 앱의 새 사진을 세고 폰 알림(필름 스캔, 이번 주 스크린샷)을 확인한다.
/// 언제 깨울지는 iOS가 정한다. 앱을 자주 쓸수록 자주 깨우고, 하루 한두 번이거나 아예 없을 수도 있다.
@MainActor
final class PhotoCheckTask {
    /// `project.yml`의 `BGTaskSchedulerPermittedIdentifiers`와 같아야 한다. 다르면 등록하는 순간 앱이 꺼진다.
    static let identifier = "com.pcwadarong.chaenpics.photo-check"
    /// 다음에 깨울 수 있는 가장 이른 때. 같은 알림은 일주일에 한 번이라 더 자주 깨워도 보낼 게 늘지 않는다.
    static let interval: TimeInterval = 6 * 60 * 60

    private let notifier: PhoneNotifier
    private let makeModel: @MainActor () -> ImportModel?
    private let schedule: @MainActor (Date) -> Void
    private let clock: @MainActor () -> Date
    /// 앱이 살아 있는 동안 다음 깨우기에도 쓴다. 한 번 읽은 사진의 EXIF를 기억해서, 시간이 모자라 끊긴 확인을 다음에 이어 간다.
    private var model: ImportModel?

    init(
        notifier: PhoneNotifier, makeModel: @escaping @MainActor () -> ImportModel?,
        schedule: @escaping @MainActor (Date) -> Void, clock: @escaping @MainActor () -> Date = { .now }
    ) {
        self.notifier = notifier
        self.makeModel = makeModel
        self.schedule = schedule
        self.clock = clock
    }

    /// 앱이 뜰 때 부른다. iOS는 앱이 다 뜨기 전에 등록한 작업만 실행한다.
    /// 서버를 쓰는 빌드에만 등록한다. 목데이터 빌드에는 새 사진을 가를 서버 목록이 없다(폴더 홈의 새 사진 알림과 같다).
    static func register(repository: any PhotoRepository) {
        guard UploadCenter.shared != nil else { return }
        let task = PhotoCheckTask(
            notifier: .live, makeModel: { ImportModel.live(repository: repository) }, schedule: submit
        )
        // 메인 큐로 받아 화면 쪽 모델(`ImportModel`)을 바로 쓴다.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { bgTask in
            MainActor.assumeIsolated { _ = task.handle(RefreshTaskHandle(bgTask)) }
        }
        submit(Date.now.addingTimeInterval(interval))
    }

    /// 같은 id로 다시 넣으면 앞의 예약을 바꾼다. 시뮬레이터처럼 예약을 받지 않는 곳에서는 던지는데, 알림을 못 볼 뿐이라 넘긴다.
    private static func submit(_ earliest: Date) {
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = earliest
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Logger(subsystem: "com.pcwadarong.chaenpics", category: "photo-check").info("예약하지 못했다: \(error)")
        }
    }

    /// iOS가 깨웠다. 다음 깨우기를 먼저 예약한다. 확인하다 끊겨도 다음 기회가 남는다.
    /// 시간이 다 되면 iOS가 만료를 알린다. 그때 확인을 멈추고 바로 끝났다고 알려야 iOS가 앱을 강제로 끄지 않는다.
    @discardableResult
    func handle(_ task: RefreshTaskHandle) -> Task<Void, Never> {
        schedule(clock().addingTimeInterval(Self.interval))
        let work = Task { await check() }
        task.onExpiration {
            work.cancel()
            task.finish(success: false)
        }
        return Task {
            _ = await work.value
            task.finish(success: !work.isCancelled)
        }
    }

    /// 앱을 떠날 때와 같은 확인(`PhoneNotifier.checkNewPhotos`). 사진 앱을 읽지 못했거나 서버 목록을 받지 못하면 보내지 않는다.
    private func check() async -> [AppNotification.Kind] {
        guard let model = model ?? makeModel() else { return [] }
        self.model = model
        await model.load()
        // 끊긴 확인은 필름 스캔을 다 읽지 못했을 수 있다. 반쯤 센 수로 보내지 않는다.
        guard !Task.isCancelled else { return [] }
        return await notifier.checkNewPhotos(in: model, now: clock())
    }
}

/// iOS가 준 백그라운드 작업. 끝났다는 신호는 한 번만 보낸다. 만료와 확인이 거의 같이 끝나도 두 번 부르지 않는다.
final class RefreshTaskHandle: Sendable {
    private let setExpiration: @Sendable (@escaping @Sendable () -> Void) -> Void
    private let complete: @Sendable (Bool) -> Void
    private let isFinished = OSAllocatedUnfairLock(initialState: false)

    init(
        setExpiration: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
        complete: @escaping @Sendable (Bool) -> Void
    ) {
        self.setExpiration = setExpiration
        self.complete = complete
    }

    convenience init(_ task: BGTask) {
        // BGTask는 Sendable이 아니지만 iOS가 어느 스레드에서든 만료를 알리고 끝을 받는 객체다.
        nonisolated(unsafe) let task = task
        self.init(setExpiration: { handler in task.expirationHandler = handler }, complete: { task.setTaskCompleted(success: $0) })
    }

    func onExpiration(_ handler: @escaping @Sendable () -> Void) { setExpiration(handler) }

    func finish(success: Bool) {
        let isFirst = isFinished.withLock { finished in
            defer { finished = true }
            return !finished
        }
        if isFirst { complete(success) }
    }
}
