import UIKit
import UserNotifications

/// iOS가 이 앱의 알림을 허용했는지.
enum NotificationAccess: Sendable {
    /// 아직 묻지 않았다.
    case notDetermined
    case allowed
    /// 사용자가 거절했거나 설정 앱에서 껐다. 앱에서 다시 물을 수 없다.
    case denied
}

/// 알림을 iOS에 넘기는 곳. 시험에서는 가짜로 바꾼다.
protocol NotificationCenterClient: Sendable {
    func access() async -> NotificationAccess
    /// iOS의 허용 창을 띄운다. 이미 답했으면 창 없이 그 답을 준다.
    func requestAccess() async -> NotificationAccess
    func add(_ notification: AppNotification) async throws
    /// 아직 안 뜬 것과 알림 센터에 남은 것을 지운다. 끈 종류가 끈 뒤에 보이지 않게 한다.
    func remove(_ kind: AppNotification.Kind) async
}

/// 폰이 띄우는 알림을 켜고 끈 값과 일주일 제한을 보고 iOS에 넘긴다.
@MainActor
final class PhoneNotifier {
    let center: any NotificationCenterClient
    let settings: NotificationSettings
    let limiter: NotificationLimiter
    /// iOS에 넘기는 중인 종류. 앱을 떠날 때의 확인과 iOS가 깨운 확인이 겹치면 둘 다 일주일 제한을 통과해 두 번 보낸다.
    private var sending: Set<AppNotification.Kind> = []

    init(center: any NotificationCenterClient, defaults: UserDefaults = .standard) {
        self.center = center
        settings = NotificationSettings(defaults: defaults)
        limiter = NotificationLimiter(defaults: defaults)
    }

    static let live = PhoneNotifier(center: UserNotificationCenter())

    /// 보낼 것을 보내고 보낸 종류를 돌려준다. 꺼 둔 종류, 일주일 안에 보낸 종류, 서버가 보낼 종류는 넘긴다.
    /// 허용을 묻지 않는다. 묻는 창은 설정 탭의 "알림 허용" 버튼을 누를 때만 띄운다.
    @discardableResult
    func send(_ notifications: [AppNotification], now: Date = .now) async -> [AppNotification.Kind] {
        let sendable = notifications.filter {
            !$0.kind.isServerPush && settings.isEnabled($0.kind) && limiter.allows($0.kind, at: now) && !sending.contains($0.kind)
        }
        guard !sendable.isEmpty else { return [] }
        // 첫 await 전에 잡아야 겹친 확인이 이 종류를 건너뛴다.
        let kinds = Set(sendable.map(\.kind))
        sending.formUnion(kinds)
        defer { sending.subtract(kinds) }
        guard await center.access() == .allowed else { return [] }
        var sent: [AppNotification.Kind] = []
        for notification in sendable {
            // iOS가 깨운 확인이 만료되면 앱은 곧 멈춘다. 다음에 깨어나 마저 넘기면, 앱이 앞에 있을 때라 뜨지 않는데도
            // 보낸 것으로 남아 그 주 알림을 잃는다.
            guard !Task.isCancelled else { break }
            do {
                try await center.add(notification)
            } catch {
                // 남기지 않아서 다음 확인 때 다시 보낸다.
                continue
            }
            limiter.record(notification.kind, at: now)
            sent.append(notification.kind)
        }
        return sent
    }

    /// 가져오기가 센 새 사진으로 보낼 것을 보낸다. 사진 앱을 읽지 못했거나 서버 목록을 받지 못해 세지 못했으면 보내지 않는다.
    /// 앱이 백그라운드로 갈 때 부른다. iOS가 앱을 깨워 확인할 때(20-N2)도 새 사진을 센 뒤 이것을 부른다.
    @discardableResult
    func checkNewPhotos(in photos: ImportModel, now: Date = .now) async -> [AppNotification.Kind] {
        guard let fresh = photos.newPhotos?.fresh else { return [] }
        return await send(AppNotification.phoneDue(filmScans: photos.filmScans, fresh: fresh, now: now))
    }

    /// 백그라운드로 막 간 앱에서 `checkNewPhotos`를 부른다. 시간을 받아 두지 않으면 iOS가 앱을 멈춰 넘기기 전에 끊길 수 있다.
    func checkInBackground(_ photos: ImportModel) {
        let time = BackgroundTime()
        time.begin()
        Task {
            await checkNewPhotos(in: photos)
            time.end()
        }
    }

    /// 설정 탭에서 켜고 끈다. 끄면 아직 안 뜬 알림도 지운다.
    func setEnabled(_ kind: AppNotification.Kind, _ isEnabled: Bool) async {
        settings.setEnabled(kind, isEnabled)
        if !isEnabled { await center.remove(kind) }
    }
}

/// 백그라운드에서 일을 마칠 시간. 다 쓰기 전에 끝내야 iOS가 앱을 강제로 끄지 않는다.
@MainActor
private final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask(withName: "phone-notifications") { [weak self] in self?.end() }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// iOS의 알림 센터. 종류 이름을 알림 id로 써서 같은 종류는 새 알림이 옛 알림을 바꾼다.
struct UserNotificationCenter: NotificationCenterClient {
    private var center: UNUserNotificationCenter { .current() }

    func access() async -> NotificationAccess {
        switch await center.notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .authorized, .provisional, .ephemeral: .allowed
        case .denied: .denied
        @unknown default: .denied
        }
    }

    func requestAccess() async -> NotificationAccess {
        // 거절해도 던지지 않고 false를 준다. 던지면 iOS가 허용 창을 띄우지 못한 것이라 지금 상태를 다시 읽는다.
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        return await access()
    }

    func add(_ notification: AppNotification) async throws {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.sound = .default
        try await center.add(UNNotificationRequest(identifier: notification.kind.rawValue, content: content, trigger: nil))
    }

    func remove(_ kind: AppNotification.Kind) async {
        center.removePendingNotificationRequests(withIdentifiers: [kind.rawValue])
        center.removeDeliveredNotifications(withIdentifiers: [kind.rawValue])
    }
}
