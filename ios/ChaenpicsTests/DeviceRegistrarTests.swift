import Foundation
import Testing
@testable import Chaenpics

/// 서버 대신 받은 기기 등록과 지우기를 남긴다.
actor FakeDeviceServer: DeviceServer {
    private(set) var registered: [(id: String, registration: DeviceRegistration)] = []
    private(set) var removed: [String] = []
    /// 서버가 처리한 순서.
    private(set) var handled: [String] = []
    private var failures = 0
    /// 지우는 요청이 서버에 닿은 사이에 할 일.
    private var whileRemoving: (@Sendable () async -> Void)?
    /// 등록 요청이 서버에 닿기 전에 할 일.
    private var beforeRegistering: (@Sendable () async -> Void)?

    func failNext(_ count: Int) { failures = count }
    func whileRemoving(_ action: @escaping @Sendable () async -> Void) { whileRemoving = action }
    func beforeRegistering(_ action: @escaping @Sendable () async -> Void) { beforeRegistering = action }

    func register(_ registration: DeviceRegistration, id: String) async throws {
        await beforeRegistering?()
        if failures > 0 {
            failures -= 1
            throw APIError.unreachable(.notConnectedToInternet)
        }
        registered.append((id, registration))
        handled.append("register")
    }

    func remove(id: String) async throws {
        removed.append(id)
        handled.append("remove")
        await whileRemoving?()
        if failures > 0 {
            failures -= 1
            throw APIError.unreachable(.timedOut)
        }
    }
}

@MainActor
struct DeviceRegistrarTests {
    // 시험에서만 쓰는 가짜 기기 토큰이다.
    private static let token = Data(repeating: 0xab, count: 32)
    private static let tokenHex = String(repeating: "ab", count: 32)
    private static let newToken = Data(repeating: 0xcd, count: 32)

    private let defaults = UserDefaults(suiteName: "DeviceRegistrarTests-\(UUID())")!
    private let server = FakeDeviceServer()
    private let signedIn = DeviceTestState(true)
    private let tokenRequests = DeviceTestState(0)

    private func registrar(environment: APNsEnvironment = .sandbox) -> DeviceRegistrar {
        DeviceRegistrar(
            server: server, serverName: "api.example.test", environment: environment, defaults: defaults,
            isSignedIn: { [signedIn] in signedIn.value }, requestToken: { [tokenRequests] in tokenRequests.value += 1 }
        )
    }

    @Test func doesNothingWhileSignedOut() async {
        signedIn.value = false
        let registrar = registrar()

        await registrar.refresh()
        await registrar.received(token: Self.token)
        await registrar.sync()

        #expect(tokenRequests.value == 0)
        #expect(await server.registered.isEmpty)
        #expect(registrar.lastSent == nil)
    }

    @Test func sendsTokenEnvironmentAndServerSettingsOnce() async {
        NotificationSettings(defaults: defaults).setEnabled(.blogWaiting, false)
        // 폰 알림은 서버에 보내지 않는다.
        NotificationSettings(defaults: defaults).setEnabled(.filmScan, false)
        let registrar = registrar()

        await registrar.refresh()
        #expect(tokenRequests.value == 1)
        // 토큰이 오기 전에는 보낼 것이 없다.
        #expect(await server.registered.isEmpty)

        await registrar.received(token: Self.token)
        await registrar.sync()
        await registrar.received(token: Self.token)

        let registered = await server.registered
        #expect(registered.count == 1)
        #expect(registered.first?.id == registrar.deviceId)
        #expect(
            registered.first?.registration
                == DeviceRegistration(apnsToken: Self.tokenHex, apnsEnv: .sandbox, notifyBackup: true, notifyBlogWaiting: false)
        )
    }

    @Test func resendsWithTheSameIdWhenTheTokenChanges() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)
        await registrar.received(token: Self.newToken)

        let registered = await server.registered
        #expect(registered.map(\.registration.apnsToken) == [Self.tokenHex, String(repeating: "cd", count: 32)])
        #expect(Set(registered.map(\.id)) == [registrar.deviceId])
    }

    @Test func resendsWhenAServerToggleChanges() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)

        NotificationSettings(defaults: defaults).setEnabled(.backup, false)
        await registrar.sync()
        // 폰 알림을 바꾼 것은 서버의 값이 같아 보내지 않는다.
        NotificationSettings(defaults: defaults).setEnabled(.weeklyScreenshots, false)
        await registrar.sync()

        let flags = await server.registered.map { [$0.registration.notifyBackup, $0.registration.notifyBlogWaiting] }
        #expect(flags == [[true, true], [false, true]])
    }

    @Test func failedRegistrationIsSentAgainLater() async {
        let registrar = registrar()
        await server.failNext(1)
        await registrar.received(token: Self.token)
        #expect(registrar.lastSent == nil)

        await registrar.sync()
        #expect(await server.registered.count == 1)
        #expect(registrar.lastSent?.apnsToken == Self.tokenHex)
    }

    @Test func productionBuildSendsProduction() async {
        let registrar = registrar(environment: .production)
        await registrar.received(token: Self.token)
        #expect(await server.registered.first?.registration.apnsEnv == .production)
    }

    @Test func signOutRemovesThisDeviceAndSignInSendsAgain() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)

        await registrar.signOut()
        signedIn.value = false
        #expect(await server.removed == [registrar.deviceId])
        #expect(registrar.lastSent == nil)

        // 다시 로그인하면 값이 같아도 다시 보낸다. 서버에서 지웠으니까.
        signedIn.value = true
        await registrar.refresh()
        #expect(await server.registered.count == 2)
    }

    @Test func doesNotRegisterAgainWhileRemoving() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)
        // 로그아웃 화면이 먼저 바뀌어 보낸 기록이 지워졌고, 세션은 아직 있다.
        registrar.forget()
        await server.whileRemoving { await registrar.sync() }

        await registrar.signOut()

        #expect(await server.registered.count == 1)
        #expect(registrar.lastSent == nil)
    }

    @Test func signOutRemovesAfterTheRegistrationInFlight() async throws {
        let registrar = registrar()
        let (arrived, arrive) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        await server.beforeRegistering {
            arrive.finish()
            for await _ in released {}
        }
        let registering = Task { await registrar.received(token: Self.token) }
        for await _ in arrived {}

        let signingOut = Task { await registrar.signOut() }
        // 기다리지 않는다면 이 사이에 지우기가 먼저 닿는다.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await server.handled.isEmpty)
        release.finish()
        await registering.value
        await signingOut.value

        // 세션은 아직 있다. 그래도 늦게 끝난 등록을 보낸 것으로 남기지 않는다.
        #expect(await server.handled == ["register", "remove"])
        #expect(registrar.lastSent == nil)
    }

    @Test func signOutGoesOnWhenTheServerCannotRemove() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)
        await server.failNext(1)

        await registrar.signOut()

        #expect(await server.removed.count == 1)
        #expect(registrar.lastSent == nil)
    }

    @Test func signOutWithoutATokenSendsNothing() async {
        let registrar = registrar()
        await registrar.signOut()
        #expect(await server.removed.isEmpty)
    }

    @Test func expiredSessionForgetsWhatWasSent() async {
        let registrar = registrar()
        await registrar.received(token: Self.token)

        // 401로 로그인이 풀렸다. 서버에 닿을 수 없어 지우지 못하고 기록만 지운다.
        signedIn.value = false
        registrar.forget()
        signedIn.value = true
        await registrar.sync()

        #expect(await server.registered.count == 2)
        #expect(await server.removed.isEmpty)
    }

    @Test func environmentComesFromTheBuildSetting() throws {
        #expect(try APNsEnvironment(info: [:]) == .sandbox)
        #expect(try APNsEnvironment(info: [APNsEnvironment.infoKey: ""]) == .sandbox)
        #expect(try APNsEnvironment(info: [APNsEnvironment.infoKey: "production"]) == .production)
        #expect(throws: APNsEnvironment.Unknown(value: "development")) {
            try APNsEnvironment(info: [APNsEnvironment.infoKey: "development"])
        }
        // 테스트가 도는 Debug 빌드도 Xcode로 바로 설치하는 앱이라 sandbox다.
        #expect(try APNsEnvironment(info: Bundle.main.infoDictionary ?? [:]) == .sandbox)
    }

    @Test func httpServerSendsTheDocumentedRequests() async throws {
        let host = FakeServer.start { request in
            request.url!.path().hasSuffix("/remove") ? .json(200, #"{"removed":true}"#) : .json(200, #"{"device":{}}"#)
        }
        let server = HTTPDeviceServer(client: makeClient(host: host))
        let registration = DeviceRegistration(apnsToken: Self.tokenHex, apnsEnv: .sandbox, notifyBackup: true, notifyBlogWaiting: false)

        try await server.register(registration, id: "device-1")
        try await server.remove(id: "device-1")

        let requests = FakeServer.requests(host)
        #expect(requests.map { "\($0.httpMethod!) \($0.url!.path())" } == ["POST /devices/device-1", "POST /devices/device-1/remove"])
        let body = try JSONSerialization.jsonObject(with: requests[0].bodyData) as? [String: Any]
        #expect(body?["apns_token"] as? String == Self.tokenHex)
        #expect(body?["apns_env"] as? String == "sandbox")
        #expect(body?["notify_backup"] as? Bool == true)
        #expect(body?["notify_blog_waiting"] as? Bool == false)
        #expect(requests[0].url!.absoluteString.contains(Self.tokenHex) == false)
    }
}

@MainActor
private final class DeviceTestState<Value> {
    var value: Value
    init(_ value: Value) { self.value = value }
}
