import Foundation
import Testing
@testable import Chaenpics

/// iOS 알림 센터 대신 받은 알림을 남긴다.
actor FakeNotificationCenter: NotificationCenterClient {
    var current: NotificationAccess
    /// 허용 창에서 누를 답.
    let answer: NotificationAccess
    private(set) var added: [AppNotification] = []
    private(set) var removed: [AppNotification.Kind] = []
    private var failures = 0

    init(access: NotificationAccess = .allowed, answer: NotificationAccess = .allowed) {
        current = access
        self.answer = answer
    }

    func failNext(_ count: Int) { failures = count }

    func access() async -> NotificationAccess { current }

    func requestAccess() async -> NotificationAccess {
        if current == .notDetermined { current = answer }
        return current
    }

    func add(_ notification: AppNotification) async throws {
        if failures > 0 {
            failures -= 1
            throw CancellationError()
        }
        added.append(notification)
    }

    func remove(_ kind: AppNotification.Kind) async { removed.append(kind) }
}

@MainActor
struct NotificationTests {
    private static let day: TimeInterval = 86_400
    private static let start = Date(timeIntervalSince1970: 1_798_000_000)
    private let defaults = UserDefaults(suiteName: "NotificationTests-\(UUID())")!

    private static var seoul: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }

    private static var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// 서울 시각으로 그날 그 시각.
    private static func seoulDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        seoul.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private static func asset(_ id: String, _ kind: Photo.Kind, at date: Date) -> LibraryAsset {
        LibraryAsset(id: id, kind: kind, takenAt: date, width: 10, height: 10, duration: nil)
    }

    private static func filmBatch(_ count: Int) -> FilmScanBatch {
        FilmScanBatch(items: (0..<count).map {
            FilmScanBatch.Item(
                id: "scan-\($0)", fileName: "roll07_\($0).jpg", addedAt: start, exifTakenAt: nil, isScreenshot: false, isVideo: false
            )
        })
    }

    // MARK: 일주일 제한

    @Test("같은 알림을 보낸 뒤에는 7일이 될 때까지 막고, 정확히 7일이면 다시 보내야 한다")
    func limiterHoldsForAWeek() {
        let limiter = NotificationLimiter(defaults: defaults)
        #expect(limiter.allows(.filmScan, at: Self.start))

        limiter.record(.filmScan, at: Self.start)
        #expect(!limiter.allows(.filmScan, at: Self.start))
        #expect(!limiter.allows(.filmScan, at: Self.start.addingTimeInterval(7 * Self.day - 1)))
        #expect(limiter.allows(.filmScan, at: Self.start.addingTimeInterval(7 * Self.day)))
        // 다른 종류는 따로 센다.
        #expect(limiter.allows(.weeklyScreenshots, at: Self.start))
    }

    @Test("시계를 뒤로 돌려 마지막으로 보낸 때가 앞날이 되면, 그날까지 멈추지 않고 보내야 한다")
    func limiterAllowsWhenClockMovedBack() {
        let limiter = NotificationLimiter(defaults: defaults)
        limiter.record(.filmScan, at: Self.start)
        #expect(limiter.allows(.filmScan, at: Self.start.addingTimeInterval(-1)))
    }

    @Test("일주일 안에 같은 알림을 여러 번 확인해도 한 번만 보내고, 7일이 지나면 다시 보내야 한다")
    func sendsOncePerWeek() async {
        let center = FakeNotificationCenter()
        let notifier = PhoneNotifier(center: center, defaults: defaults)
        let due = [AppNotification.filmScan(count: 36)]

        #expect(await notifier.send(due, now: Self.start) == [.filmScan])
        for hours: Double in [1, 24, 6 * 24, 7 * 24 - 0.01] {
            #expect(await notifier.send(due, now: Self.start.addingTimeInterval(hours * 3_600)).isEmpty)
        }
        #expect(await center.added.count == 1)

        #expect(await notifier.send(due, now: Self.start.addingTimeInterval(7 * Self.day)) == [.filmScan])
        #expect(await center.added.count == 2)
    }

    @Test("iOS에 넘기지 못한 알림은 보낸 것으로 남기지 않고, 다음 확인 때 다시 보내야 한다")
    func failedAddIsRetried() async {
        let center = FakeNotificationCenter()
        await center.failNext(1)
        let notifier = PhoneNotifier(center: center, defaults: defaults)
        let due = [AppNotification.filmScan(count: 36), AppNotification.weeklyScreenshots(count: 4)]

        // 하나가 실패해도 다른 하나는 보낸다.
        #expect(await notifier.send(due, now: Self.start) == [.weeklyScreenshots])
        #expect(await notifier.send(due, now: Self.start.addingTimeInterval(60)) == [.filmScan])
    }

    // MARK: 켜고 끄기

    @Test("끈 종류는 보내지 않고, 끈 순간 아직 안 뜬 알림을 지우고, 다시 켜면 보내야 한다")
    func disabledKindIsNotSent() async {
        let center = FakeNotificationCenter()
        let notifier = PhoneNotifier(center: center, defaults: defaults)
        await notifier.setEnabled(.weeklyScreenshots, false)
        #expect(await center.removed == [.weeklyScreenshots])

        let due = [AppNotification.filmScan(count: 36), AppNotification.weeklyScreenshots(count: 4)]
        #expect(await notifier.send(due, now: Self.start) == [.filmScan])
        #expect(await center.added.map(\.kind) == [.filmScan])
        // 꺼 둔 동안 보내지 않았으니 켜자마자 보낼 수 있다.
        await notifier.setEnabled(.weeklyScreenshots, true)
        #expect(await notifier.send(due, now: Self.start.addingTimeInterval(60)) == [.weeklyScreenshots])
        #expect(await center.removed == [.weeklyScreenshots])
    }

    @Test("처음에는 모든 종류가 켜져 있고, 끈 값은 다시 만들어도 남아 있어야 한다")
    func settingsPersist() async {
        let notifier = PhoneNotifier(center: FakeNotificationCenter(), defaults: defaults)
        #expect(AppNotification.Kind.allCases.allSatisfy(notifier.settings.isEnabled))
        await notifier.setEnabled(.backup, false)
        let reopened = NotificationSettings(defaults: defaults)
        #expect(!reopened.isEnabled(.backup))
        #expect(reopened.isEnabled(.blogWaiting))
    }

    @Test("알림을 허용하지 않았으면 보내지도 남기지도 않고, 허용을 묻지도 않아야 한다")
    func notAllowedSendsNothing() async {
        for access in [NotificationAccess.notDetermined, .denied] {
            let center = FakeNotificationCenter(access: access)
            let notifier = PhoneNotifier(center: center, defaults: defaults)
            #expect(await notifier.send([AppNotification.filmScan(count: 36)], now: Self.start).isEmpty)
            #expect(await center.added.isEmpty)
            #expect(await center.access() == access)
            #expect(notifier.limiter.lastSent(.filmScan) == nil)
        }
    }

    @Test("서버가 보낼 종류는 폰이 띄우지 않아야 한다")
    func serverKindsAreNotSentByPhone() async {
        let center = FakeNotificationCenter()
        let notifier = PhoneNotifier(center: center, defaults: defaults)
        let backup = AppNotification(kind: .backup, title: "백업", body: "백업할 때예요")
        #expect(await notifier.send([backup], now: Self.start).isEmpty)
        #expect(await center.added.isEmpty)
    }

    // MARK: 보낼 알림

    @Test("필름 스캔 묶음의 장 수를 모두 더하고, 개수에 쉼표를 넣어야 한다")
    func filmScanCountsAllBatches() {
        let due = AppNotification.phoneDue(filmScans: [Self.filmBatch(36), Self.filmBatch(8)], fresh: [], now: Self.start)
        #expect(due == [AppNotification.filmScan(count: 44)])
        #expect(due.first?.body == "촬영 정보 없는 사진 44장, 필름 스캔인가요?")
        #expect(AppNotification.weeklyScreenshots(count: 1_234).body == "이번 주 스크린샷 1,234장, 아카이브로 옮길까요?")
    }

    @Test("이번 주는 이 폰의 시간대로 일요일 0시부터 세고, 화면 녹화도 스크린샷으로 세야 한다")
    func screenshotsOfThisWeek() {
        // 2026-12-26은 토요일이다. 이번 주는 서울 시각 12-20(일) 0시부터다.
        let now = Self.seoulDate(2026, 12, 26, 23, 30)
        let fresh = [
            Self.asset("sunday-midnight", .screenshot, at: Self.seoulDate(2026, 12, 20)),
            Self.asset("recording", .screenRecording, at: Self.seoulDate(2026, 12, 23, 12)),
            Self.asset("last-saturday", .screenshot, at: Self.seoulDate(2026, 12, 19, 23, 59)),
            Self.asset("photo", .photo, at: Self.seoulDate(2026, 12, 24)),
            LibraryAsset(id: "no-date", kind: .screenshot, takenAt: nil, width: 10, height: 10, duration: nil),
        ]
        #expect(AppNotification.phoneDue(filmScans: [], fresh: fresh, now: now, calendar: Self.seoul)
            == [AppNotification.weeklyScreenshots(count: 2)])
        // 같은 순간도 UTC 폰에서는 일요일 0시(서울)가 아직 토요일 15시라 지난주다.
        #expect(AppNotification.phoneDue(filmScans: [], fresh: fresh, now: now, calendar: Self.utc)
            == [AppNotification.weeklyScreenshots(count: 1)])
        // 폰 달력의 한 주 시작이 월요일이어도 일요일부터 센다.
        var monday = Self.seoul
        monday.firstWeekday = 2
        #expect(AppNotification.thisWeek(containing: now, calendar: monday).start == Self.seoulDate(2026, 12, 20))
    }

    @Test("보낼 것이 없으면 알림이 없어야 한다")
    func nothingDue() {
        let fresh = [Self.asset("photo", .photo, at: Self.start)]
        #expect(AppNotification.phoneDue(filmScans: [], fresh: fresh, now: Self.start).isEmpty)
    }
}
