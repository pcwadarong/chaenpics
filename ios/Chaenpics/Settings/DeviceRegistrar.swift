import Foundation
import UIKit

/// 기기 토큰이 통하는 APNs. 빌드 설정(`project.yml`의 `CHAENPICS_APNS_ENVIRONMENT`)이 Info.plist에 넣은 값이다.
/// entitlements의 `aps-environment`와 짝이다. development면 sandbox, TestFlight와 App Store는 production(docs/APPLE.md 6번).
enum APNsEnvironment: String, Codable, Sendable {
    case sandbox, production

    struct Unknown: Error, Equatable { let value: String }

    static let infoKey = "ChaenpicsAPNsEnvironment"

    /// 값이 없으면 sandbox다. 지금은 Xcode로 폰에 바로 설치해서다. 모르는 값이면 빌드 설정이 틀린 것이라 던진다.
    init(info: [String: Any]) throws {
        let value = info[Self.infoKey] as? String ?? ""
        if value.isEmpty {
            self = .sandbox
        } else if let environment = Self(rawValue: value) {
            self = environment
        } else {
            throw Unknown(value: value)
        }
    }
}

/// 서버에 보내는 기기 등록 한 건(`POST /devices/:id`, api/README "기기"). 지난번에 보낸 것과 같으면 다시 보내지 않는다.
struct DeviceRegistration: Codable, Equatable, Sendable {
    let apnsToken: String
    let apnsEnv: APNsEnvironment
    let notifyBackup: Bool
    let notifyBlogWaiting: Bool
}

/// 기기를 서버에 등록하고 없앤다. 앱은 `HTTPDeviceServer`, 시험은 가짜를 쓴다.
protocol DeviceServer: Sendable {
    func register(_ registration: DeviceRegistration, id: String) async throws
    func remove(id: String) async throws
}

struct HTTPDeviceServer: DeviceServer {
    private struct Ignored: Decodable {}
    private struct Empty: Encodable {}

    let client: APIClient

    /// 로그아웃이 기다리는 요청이라 짧게 끊는다. 닿지 못하면 서버에 남은 줄은 푸시를 보낼 때 APNs가 거절해 지운다.
    static let removeTimeout: Duration = .seconds(5)

    func register(_ registration: DeviceRegistration, id: String) async throws {
        _ = try await client.send(.post, "/devices/\(id)", body: registration, as: Ignored.self)
    }

    func remove(id: String) async throws {
        let body = try APIClient.encoder.encode(Empty())
        let (status, data) = try await client.exchange(.post, "/devices/\(id)/remove", body: body, timeout: Self.removeTimeout)
        _ = try APIClient.decode(status: status, data: data, as: Ignored.self)
    }
}

/// 서버 푸시를 받으려고 이 폰을 서버에 등록한다(#20 조각 4). 로그인한 동안에만 기기 토큰을 받고 보낸다.
///
/// ```
/// 로그인, 앱 켜짐 ─refresh→ iOS에 토큰 요청 ─didRegister→ received ─┐
/// 설정 탭에서 서버 알림 켜고 끔, 앱이 앞으로 옴 ───────────────────── sync → 지난번과 다르면 POST /devices/:id
/// 로그아웃 ─signOut→ POST /devices/:id/remove(실패해도 넘어감) → 보낸 기록을 지움
/// ```
///
/// 보내다 실패하면 보낸 것으로 남기지 않아 다음 `sync`에서 다시 보낸다. 무엇이 실패해도 사진 작업에는 닿지 않는다.
/// 기기 토큰은 로그에 남기지 않는다.
@MainActor
final class DeviceRegistrar {
    /// 서버를 쓰는 빌드에만 있다. 목데이터 빌드에는 보낼 곳이 없다.
    private(set) static var shared: DeviceRegistrar?

    private let server: any DeviceServer
    private let settings: NotificationSettings
    private let defaults: UserDefaults
    private let environment: APNsEnvironment
    /// 보낸 기록을 서버마다 따로 둔다. Local과 Staging 빌드는 번들 id가 같아 한 폰에서 바꿔 깔 수 있다.
    private let sentKey: String
    private let isSignedIn: @MainActor () -> Bool
    /// iOS에 기기 토큰을 달라고 한다. 앱은 `registerForRemoteNotifications`다. 답은 `received(token:)`로 온다.
    private let requestToken: @MainActor () -> Void
    private var isSyncing = false
    /// 서버에서 이 기기를 지우는 중. 세션이 아직 있어도 다시 등록하지 않는다. 등록하면 로그아웃 뒤에도 줄이 남는다.
    private var isSigningOut = false
    /// 보내는 중에 값이 또 바뀌었다. 끝나면 한 번 더 본다.
    private var syncAgain = false

    static let idKey = "device.id"
    static let tokenKey = "device.apnsToken"
    static func sentKey(server: String) -> String { "device.sent.\(server)" }

    init(
        server: any DeviceServer, serverName: String, environment: APNsEnvironment, defaults: UserDefaults = .standard,
        isSignedIn: @escaping @MainActor () -> Bool, requestToken: @escaping @MainActor () -> Void
    ) {
        self.server = server
        self.environment = environment
        self.defaults = defaults
        settings = NotificationSettings(defaults: defaults)
        sentKey = Self.sentKey(server: serverName)
        self.isSignedIn = isSignedIn
        self.requestToken = requestToken
    }

    static func start(client: APIClient, environment: APNsEnvironment, isSignedIn: @escaping @MainActor () -> Bool) {
        guard shared == nil else { return }
        shared = DeviceRegistrar(
            server: HTTPDeviceServer(client: client), serverName: client.baseURL.host() ?? client.baseURL.absoluteString,
            environment: environment, isSignedIn: isSignedIn,
            requestToken: { UIApplication.shared.registerForRemoteNotifications() }
        )
    }

    /// 설치마다 한 번 만든 id. 토큰이 바뀌어도 서버의 같은 줄을 고친다.
    var deviceId: String {
        if let id = defaults.string(forKey: Self.idKey) { return id }
        let id = UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.idKey)
        return id
    }

    /// 지난번에 서버가 받은 등록. 없으면 아직 보내지 않았거나 로그아웃한 뒤다.
    var lastSent: DeviceRegistration? {
        defaults.data(forKey: sentKey).flatMap { try? JSONDecoder().decode(DeviceRegistration.self, from: $0) }
    }

    /// 앱이 켜질 때와 로그인한 뒤에 부른다. 토큰은 바뀔 수 있어 Apple이 켤 때마다 다시 받으라고 한다.
    /// 푸시 허용 창은 여기서 띄우지 않는다. 설정 탭의 "알림 허용"만 띄운다(PhoneNotifier). 허용 전에도 토큰은 받는다.
    func refresh() async {
        guard isSignedIn() else { return }
        requestToken()
        await sync()
    }

    /// iOS가 준 기기 토큰. 로그아웃돼 있으면 두기만 하고 보내지 않는다.
    func received(token: Data) async {
        defaults.set(token.map { String(format: "%02x", $0) }.joined(), forKey: Self.tokenKey)
        await sync()
    }

    /// 지금 값(토큰, 환경, 서버 알림 설정)이 지난번에 보낸 것과 다르면 보낸다. 설정 탭에서 서버 알림을 바꿨을 때와
    /// 앱이 앞으로 올 때(지난번 실패를 다시 보내려고)도 부른다.
    func sync() async {
        if isSyncing {
            syncAgain = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        repeat {
            syncAgain = false
            guard !isSigningOut, isSignedIn(), let registration = current, registration != lastSent else { return }
            do {
                try await server.register(registration, id: deviceId)
                // 보내는 사이 로그아웃했으면 남기지 않는다. 남기면 다시 로그인했을 때 보내지 않는다.
                if isSignedIn() { defaults.set(try? JSONEncoder().encode(registration), forKey: sentKey) }
            } catch {
                // 남기지 않아서 다음 sync에서 다시 보낸다.
                return
            }
        } while syncAgain
    }

    /// 로그아웃 직전에 부른다. 세션이 아직 있어야 서버에서 지울 수 있다. 실패해도 로그아웃은 이어 간다.
    func signOut() async {
        isSigningOut = true
        defer { isSigningOut = false }
        if defaults.string(forKey: Self.tokenKey) != nil { try? await server.remove(id: deviceId) }
        forget()
    }

    /// 세션이 끝났다(로그아웃, 401). 다시 로그인하면 처음부터 보낸다.
    func forget() {
        defaults.removeObject(forKey: sentKey)
    }

    private var current: DeviceRegistration? {
        guard let token = defaults.string(forKey: Self.tokenKey) else { return nil }
        return DeviceRegistration(
            apnsToken: token, apnsEnv: environment,
            notifyBackup: settings.isEnabled(.backup), notifyBlogWaiting: settings.isEnabled(.blogWaiting)
        )
    }
}
