import Foundation

/// 폰으로 오는 알림 한 통. 종류마다 일주일에 한 번만 보낸다(`NotificationLimiter`).
struct AppNotification: Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        /// 폰이 사진 앱을 보고 띄운다.
        case filmScan = "film_scan"
        case weeklyScreenshots = "weekly_screenshots"
        /// 서버가 푸시로 보낸다(#18 뒤). 이름은 서버의 `NotificationKind`와 같다(`api/src/jobs/notify.ts`).
        case backup
        case blogWaiting = "blog_waiting"

        var isServerPush: Bool {
            switch self {
            case .filmScan, .weeklyScreenshots: false
            case .backup, .blogWaiting: true
            }
        }

        /// 설정 탭의 줄 이름.
        var title: String {
            switch self {
            case .filmScan: "필름 스캔으로 보이는 사진"
            case .weeklyScreenshots: "이번 주 스크린샷"
            case .backup: "백업할 때"
            case .blogWaiting: "블로그 대기 30일 넘음"
            }
        }
    }

    let kind: Kind
    let title: String
    let body: String
    /// 폰이 사진 앱에서 읽은 것으로 정하는 알림. 서버 알림은 서버가 문구를 정한다.
    static func filmScan(count: Int) -> AppNotification {
        AppNotification(kind: .filmScan, title: "필름 스캔", body: "촬영 정보 없는 사진 \(count.photoCountText), 필름 스캔인가요?")
    }

    static func weeklyScreenshots(count: Int) -> AppNotification {
        AppNotification(
            kind: .weeklyScreenshots, title: "스크린샷", body: "이번 주 스크린샷 \(count.photoCountText), 아카이브로 옮길까요?"
        )
    }

    /// 사진 앱에서 아직 가져오지 않은 사진을 보고 폰이 띄울 알림. 켜고 끄기와 일주일 제한은 여기서 보지 않는다.
    /// - Parameters:
    ///   - filmScans: 가져오기가 찾은 필름 스캔 묶음(`FilmScanBatch.detected`). 가져오기 화면과 같은 묶음이라 알림을 누르고 들어가도 장 수가 같다.
    ///   - fresh: 서버에도 큐에도 없는 사진(`ImportModel.Candidates.fresh`).
    ///   - calendar: 이 폰의 달력. 이번 주는 이 폰의 시간대로 센다.
    static func phoneDue(
        filmScans: [FilmScanBatch], fresh: [LibraryAsset], now: Date, calendar: Calendar = .current
    ) -> [AppNotification] {
        let filmCount = filmScans.reduce(0) { $0 + $1.items.count }
        let week = thisWeek(containing: now, calendar: calendar)
        // 정리 화면의 스크린샷처럼 화면 녹화도 센다.
        let screenshotCount = fresh.count(where: { asset in
            [.screenshot, .screenRecording].contains(asset.kind) && asset.isTaken(in: week)
        })
        return [
            filmCount > 0 ? filmScan(count: filmCount) : nil,
            screenshotCount > 0 ? weeklyScreenshots(count: screenshotCount) : nil,
        ].compactMap { $0 }
    }

    /// `now`가 든 주. 날짜별 보기의 주(`DayPeriod`)처럼 일요일 0시부터 다음 일요일 0시 전까지다.
    static func thisWeek(containing now: Date, calendar: Calendar) -> DateInterval {
        var calendar = calendar
        calendar.firstWeekday = 1
        // 그레고리력의 주는 늘 있다. 없으면 달력 설정이 잘못된 것이라 오늘 하루만 본다.
        return calendar.dateInterval(of: .weekOfYear, for: now) ?? calendar.dateInterval(of: .day, for: now)!
    }
}

/// 알림 종류마다 켜고 끈 값. 폰에 둔다. 서버 알림의 값은 기기를 서버에 등록할 때 함께 보낸다(`DeviceRegistrar`).
struct NotificationSettings {
    let defaults: UserDefaults

    /// `@AppStorage`도 같은 키를 쓴다.
    static func key(_ kind: AppNotification.Kind) -> String { "notify.enabled.\(kind.rawValue)" }
    /// 처음에는 모두 켠다. 알림을 받을지는 iOS의 허용을 한 번 더 거친다.
    static let enabledDefault = true

    func isEnabled(_ kind: AppNotification.Kind) -> Bool {
        defaults.object(forKey: Self.key(kind)) as? Bool ?? Self.enabledDefault
    }

    func setEnabled(_ kind: AppNotification.Kind, _ isEnabled: Bool) {
        defaults.set(isEnabled, forKey: Self.key(kind))
    }
}

/// 같은 종류의 알림을 일주일에 한 번만 보내게 마지막으로 보낸 때를 기억한다. 서버의 `sentWithinWeek`와 같은 규칙이다.
struct NotificationLimiter {
    let defaults: UserDefaults

    static let resendAfter: TimeInterval = 7 * 24 * 60 * 60
    private static let key = "notify.lastSent"

    /// 마지막으로 보낸 지 7일이 안 됐으면 보내지 않는다. 정확히 7일이면 보낸다.
    /// 시계를 뒤로 돌려 마지막으로 보낸 때가 앞날이 되면 보낸다. 그대로 두면 시계가 그날을 지날 때까지 알림이 멈춘다.
    func allows(_ kind: AppNotification.Kind, at now: Date) -> Bool {
        guard let last = lastSent(kind) else { return true }
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 || elapsed >= Self.resendAfter
    }

    func lastSent(_ kind: AppNotification.Kind) -> Date? {
        (defaults.dictionary(forKey: Self.key)?[kind.rawValue] as? Double).map(Date.init(timeIntervalSince1970:))
    }

    /// iOS가 알림을 받은 뒤에 남긴다. 받기 전에 남기면 실패한 알림 때문에 일주일을 쉰다.
    func record(_ kind: AppNotification.Kind, at now: Date) {
        var sent = defaults.dictionary(forKey: Self.key) ?? [:]
        sent[kind.rawValue] = now.timeIntervalSince1970
        defaults.set(sent, forKey: Self.key)
    }
}
