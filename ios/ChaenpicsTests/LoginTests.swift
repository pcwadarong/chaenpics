import Foundation
import os
import SwiftUI
import Testing
@testable import Chaenpics

/// Keychain 대신 메모리에 둔다.
final class MemoryTokenStore: SessionTokenStore {
    private let token: OSAllocatedUnfairLock<String?>

    init(_ token: String? = nil) { self.token = OSAllocatedUnfairLock(initialState: token) }

    var saved: String? { token.withLock { $0 } }
    func read() -> String? { saved }
    func save(_ token: String) throws { self.token.withLock { $0 = token } }
    func delete() { token.withLock { $0 = nil } }
}

private func sessionClient(host: String, session: SessionLogin) -> APIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeServer.self]
    return APIClient(baseURL: URL(string: "http://\(host)")!, login: session, configuration: configuration)
}

private struct Folders: Decodable { let items: [String] }
private let emptyList = #"{"items":[]}"#

private func answer(_ status: Int, to token: String, headers: [String: String] = [:]) -> (HTTPURLResponse, URLRequest) {
    var request = URLRequest(url: URL(string: "https://api.test/folders")!)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, request)
}

struct LoginNonceTests {
    @Test func hashesLikeTheServer() {
        // api/src/auth/apple.ts는 원래 값의 SHA-256을 16진수 소문자로 만들어 토큰의 nonce와 비교한다.
        #expect(LoginNonce(raw: "abc").hashed == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    @Test func makesALongNewValueEachTime() {
        let first = LoginNonce.random(), second = LoginNonce.random()
        #expect(first != second)
        // 서버는 16자보다 짧은 nonce를 받지 않는다.
        #expect(first.raw.count == 64)
        let isHex = first.raw.allSatisfy { $0.isHexDigit }
        #expect(isHex)
    }
}

struct SessionLoginTests {
    @Test func sendsTheTokenAndKeepsTheRenewedOne() async throws {
        let store = MemoryTokenStore("old")
        let session = SessionLogin(store: store)
        let host = FakeServer.start { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer old"
                ? .jsonWithHeaders(200, emptyList, headers: [SessionLogin.renewalHeader: "new"])
                : .json(200, emptyList)
        }
        let client = sessionClient(host: host, session: session)

        _ = try await client.send(.get, "/folders", as: Folders.self)
        _ = try await client.send(.get, "/folders", as: Folders.self)

        #expect(FakeServer.requests(host).map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", "Bearer new"])
        #expect(store.saved == "new")
        #expect(session.isSignedIn)
    }

    @Test func signsOutOn401AndStopsSending() async throws {
        let store = MemoryTokenStore("expired")
        let session = SessionLogin(store: store)
        let host = FakeServer.start { _ in .json(401, #"{"error":"unauthorized"}"#) }
        let client = sessionClient(host: host, session: session)

        await #expect(throws: APIError.server(status: 401, code: "unauthorized")) {
            try await client.send(.get, "/folders", as: Folders.self)
        }
        #expect(!session.isSignedIn)
        #expect(store.saved == nil)
        var changes = session.changes.makeAsyncIterator()
        #expect(await changes.next() == .expired)

        // 로그아웃된 뒤에는 서버에 보내지 않고 같은 오류를 준다.
        await #expect(throws: APIError.server(status: 401, code: "unauthorized")) {
            try await client.send(.get, "/folders", as: Folders.self)
        }
        #expect(FakeServer.requests(host).count == 1)
    }

    @Test func ignoresA401ForAnEarlierLogin() throws {
        let store = MemoryTokenStore("first")
        let session = SessionLogin(store: store)
        try session.signIn(token: "second")

        let (response, request) = answer(401, to: "first")
        session.received(response, for: request)

        #expect(session.isSignedIn)
        #expect(store.saved == "second")
    }

    @Test func aLateRenewalDoesNotUndoSignOut() {
        let store = MemoryTokenStore("old")
        let session = SessionLogin(store: store)
        session.signOut()

        let (response, request) = answer(200, to: "old", headers: [SessionLogin.renewalHeader: "new"])
        session.received(response, for: request)

        #expect(!session.isSignedIn)
        #expect(store.saved == nil)
    }

    @Test func keychainKeepsReplacesAndDeletes() throws {
        let store = KeychainTokenStore(server: URL(string: "https://keychain-\(UUID().uuidString.lowercased()).test")!)
        defer { store.delete() }
        #expect(store.read() == nil)

        try store.save("first")
        try store.save("second")
        #expect(store.read() == "second")

        store.delete()
        #expect(store.read() == nil)
    }

    @Test func keychainKeepsEachServerApart() throws {
        let staging = KeychainTokenStore(server: URL(string: "https://staging-\(UUID().uuidString.lowercased()).test")!)
        let other = KeychainTokenStore(server: URL(string: "https://other-\(UUID().uuidString.lowercased()).test")!)
        defer { staging.delete(); other.delete() }

        try staging.save("staging-token")

        #expect(other.read() == nil)
    }
}

struct HTTPLoginServerTests {
    private func server(_ host: String) -> HTTPLoginServer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        return HTTPLoginServer(baseURL: URL(string: "http://\(host)")!, configuration: configuration)
    }

    @Test func sendsTheTokenAndRawNonceWithoutASession() async throws {
        let host = FakeServer.start { _ in .json(200, #"{"client":"app","session_token":"session-1"}"#) }

        let token = try await server(host).sessionToken(identityToken: "identity", nonce: "raw-nonce-0123456789")

        #expect(token == "session-1")
        let request = try #require(FakeServer.requests(host).first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path() == "/auth/apple")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = try #require(request.httpBodyStream.map(Self.read) ?? request.httpBody)
        let sent = try JSONSerialization.jsonObject(with: body) as? [String: String]
        #expect(sent == ["identity_token": "identity", "nonce": "raw-nonce-0123456789"])
    }

    @Test func passesTheRejectionThrough() async {
        let host = FakeServer.start { _ in .json(401, #"{"error":"login_rejected"}"#) }

        await #expect(throws: APIError.server(status: 401, code: "login_rejected")) {
            try await server(host).sessionToken(identityToken: "identity", nonce: "raw-nonce-0123456789")
        }
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

/// 서버 대신 답한다. 받은 값을 남긴다.
private final class FakeLoginServer: LoginServer {
    private let answer: @Sendable () throws -> String
    private let received = OSAllocatedUnfairLock<[[String]]>(initialState: [])

    init(_ answer: @escaping @Sendable () throws -> String) { self.answer = answer }

    var calls: [[String]] { received.withLock { $0 } }

    func sessionToken(identityToken: String, nonce: String) async throws -> String {
        received.withLock { $0.append([identityToken, nonce]) }
        return try answer()
    }
}

@MainActor
struct LoginModelTests {
    private let nonce = LoginNonce(raw: "nonce-for-test-0001")

    private func model(store: MemoryTokenStore = MemoryTokenStore(), server: FakeLoginServer) -> (LoginModel, SessionLogin) {
        let session = SessionLogin(store: store)
        let nonce = nonce
        return (LoginModel(session: session, server: server, makeNonce: { nonce }), session)
    }

    @Test func givesAppleTheHashAndTheServerTheRawNonce() async {
        let store = MemoryTokenStore()
        let server = FakeLoginServer { "session-1" }
        let (model, session) = model(store: store, server: server)
        #expect(!model.isSignedIn)

        #expect(model.startSignIn() == nonce.hashed)
        await model.finish(.identityToken("identity"))

        #expect(server.calls == [["identity", nonce.raw]])
        #expect(model.isSignedIn)
        #expect(model.notice == nil)
        #expect(session.isSignedIn)
        #expect(store.saved == "session-1")
    }

    @Test(arguments: [
        (APIError.unreachable(.notConnectedToInternet) as any Error, LoginModel.Notice.unreachable),
        (APIError.server(status: 502, code: "apple_keys_unavailable"), .unreachable),
        (APIError.server(status: 401, code: "login_rejected"), .rejected),
        (APIError.server(status: 400, code: "invalid_body"), .failed),
        (APIError.invalidResponse(status: 200), .failed),
    ])
    func showsWhyTheServerDidNotLetIn(error: any Error, notice: LoginModel.Notice) async {
        let (model, session) = model(server: FakeLoginServer { throw error })

        _ = model.startSignIn()
        await model.finish(.identityToken("identity"))

        #expect(model.notice == notice)
        #expect(!model.isSignedIn)
        #expect(!session.isSignedIn)
    }

    @Test func clearsTheNoticeOnceSignedIn() async {
        let answers = OSAllocatedUnfairLock(initialState: [false, true])
        let server = FakeLoginServer {
            guard answers.withLock({ $0.removeFirst() }) else { throw APIError.server(status: 401, code: "login_rejected") }
            return "session-1"
        }
        let (model, _) = model(server: server)

        _ = model.startSignIn()
        await model.finish(.identityToken("other account"))
        #expect(model.notice == .rejected)

        _ = model.startSignIn()
        await model.finish(.identityToken("mine"))
        #expect(model.notice == nil)
        #expect(model.isSignedIn)
    }

    @Test func closingTheAppleSheetSaysNothing() async {
        let server = FakeLoginServer { throw APIError.unreachable(.timedOut) }
        let (model, _) = model(server: server)
        _ = model.startSignIn()
        await model.finish(.identityToken("identity"))
        #expect(model.notice == .unreachable)

        _ = model.startSignIn()
        await model.finish(.canceled)

        // 닫기 전의 안내를 그대로 둔다. 버튼 자리는 늘 같다.
        #expect(model.notice == .unreachable)
        #expect(server.calls.count == 1)
    }

    @Test func anAppleFailureShowsTheShortNotice() async {
        let server = FakeLoginServer { "session-1" }
        let (model, _) = model(server: server)

        _ = model.startSignIn()
        await model.finish(.failed)

        #expect(model.notice == .failed)
        #expect(server.calls.isEmpty)
    }

    @Test func ignoresAResultWithoutARequest() async {
        let server = FakeLoginServer { "session-1" }
        let (model, _) = model(server: server)

        await model.finish(.identityToken("identity"))

        #expect(server.calls.isEmpty)
        #expect(!model.isSignedIn)
    }

    @Test func goesBackToLoginWhenTheServerEndsTheSession() async throws {
        let (model, session) = model(store: MemoryTokenStore("session-1"), server: FakeLoginServer { "unused" })
        #expect(model.isSignedIn)
        let watching = Task { await model.watch() }
        defer { watching.cancel() }

        let (response, request) = answer(401, to: "session-1")
        session.received(response, for: request)

        for _ in 0..<200 where model.isSignedIn { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!model.isSignedIn)
        #expect(model.notice == .expired)
    }

    @Test func signOutForgetsTheTokenOnThisPhone() async throws {
        let store = MemoryTokenStore("session-1")
        let (model, session) = model(store: store, server: FakeLoginServer { "unused" })
        let watching = Task { await model.watch() }
        defer { watching.cancel() }

        await model.signOut()
        // 직접 로그아웃은 안내 없이 로그인 화면으로 간다. watch가 받은 뒤에도 그대로다.
        try await Task.sleep(for: .milliseconds(100))

        #expect(!model.isSignedIn)
        #expect(model.notice == nil)
        #expect(!session.isSignedIn)
        #expect(store.saved == nil)
    }

    @Test func signOutRemovesTheDeviceWhileTheSessionIsStillThere() async {
        let session = SessionLogin(store: MemoryTokenStore("session-1"))
        let seen = SignOutSeen()
        var model: LoginModel!
        model = LoginModel(
            session: session, server: FakeLoginServer { "unused" },
            beforeSignOut: { [session] in
                // 화면은 이미 로그인 화면이고, 서버에 보낼 세션은 아직 있어야 한다.
                seen.value = (model.isSignedIn, session.isSignedIn)
            }
        )

        await model.signOut()

        #expect(seen.value.map { [$0.0, $0.1] } == [false, true])
        #expect(!session.isSignedIn)
    }

    @Test func signInDuringSignOutKeepsTheNewToken() async {
        let store = MemoryTokenStore("session-1")
        let session = SessionLogin(store: store)
        let model = LoginModel(
            session: session, server: FakeLoginServer { "unused" },
            beforeSignOut: { [session] in
                // 서버에서 기기를 지우는 사이 로그인 화면에서 다시 로그인했다.
                try? session.signIn(token: "session-2")
            }
        )

        await model.signOut()

        #expect(session.isSignedIn)
        #expect(store.saved == "session-2")
    }

    @Test func renewalDuringSignOutDoesNotKeepTheSession() async {
        let store = MemoryTokenStore("session-1")
        let session = SessionLogin(store: store)
        let model = LoginModel(
            session: session, server: FakeLoginServer { "unused" },
            beforeSignOut: { [session] in
                // 기기를 지우는 요청의 답에 서버가 새 토큰을 붙였다.
                let (response, request) = answer(200, to: "session-1", headers: [SessionLogin.renewalHeader: "session-1-renewed"])
                session.received(response, for: request)
                #expect(store.saved == "session-1-renewed")
            }
        )

        await model.signOut()

        #expect(!session.isSignedIn)
        #expect(store.saved == nil)
    }

    @Test func noticeWordsFollowTheMockup() {
        // 시안 docs/mockups/Login.dc.html의 2, 3.
        #expect(LoginModel.Notice.unreachable.title == "로그인하지 못했어요")
        #expect(LoginModel.Notice.unreachable.detail == "서버에 닿지 못했어요. 다시 눌러 주세요")
        #expect(LoginModel.Notice.rejected.title == "이 Apple 계정은 들어올 수 없어요")
        #expect(LoginModel.Notice.rejected.detail == "다른 계정으로 로그인해 주세요")
        #expect(LoginModel.Notice.expired.detail == "다시 로그인해 주세요")
    }
}

@MainActor
struct LoginScreenTests {
    @Test func showsTheNoticeAboveTheButton() async throws {
        let session = SessionLogin(store: MemoryTokenStore())
        let model = LoginModel(session: session, server: FakeLoginServer { throw APIError.server(status: 401, code: "login_rejected") })
        let screen = try HostedScreen(LoginScreen(model: model))
        try await screen.find("Chaenpics")
        #expect(!screen.exists("이 Apple 계정은 들어올 수 없어요, 다른 계정으로 로그인해 주세요"))

        _ = model.startSignIn()
        await model.finish(.identityToken("identity"))

        try await screen.find("이 Apple 계정은 들어올 수 없어요, 다른 계정으로 로그인해 주세요")
    }

    @Test func gateFollowsEverySessionEnd() async throws {
        let session = SessionLogin(store: MemoryTokenStore("session-1"))
        let model = LoginModel(session: session, server: FakeLoginServer { "session-2" })
        let screen = try HostedScreen(LoginGate(model: model) { Text("앱 화면") })
        try await screen.find("앱 화면")

        let (first, firstRequest) = answer(401, to: "session-1")
        session.received(first, for: firstRequest)
        try await screen.find("로그인이 풀렸어요, 다시 로그인해 주세요")

        _ = model.startSignIn()
        await model.finish(.identityToken("identity"))
        try await screen.find("앱 화면")

        // 화면이 한 번 바뀐 뒤의 401도 받아야 한다.
        let (second, secondRequest) = answer(401, to: "session-2")
        session.received(second, for: secondRequest)
        try await screen.find("로그인이 풀렸어요, 다시 로그인해 주세요")
    }

    @Test func settingsSignsOutAfterOneConfirmation() async throws {
        let signedOut = OSAllocatedUnfairLock(initialState: false)
        let homes = HomeLocationStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let screen = try HostedScreen(
            SettingsScreen(notifier: .live, homes: homes).environment(\.signOut) { signedOut.withLock { $0 = true } }
        )

        try await screen.tap("로그아웃")
        #expect(!signedOut.withLock { $0 })
        try await screen.tap("이 폰에서 로그아웃")

        // 확인 메뉴가 닫힌 뒤에 버튼의 동작이 돈다.
        for _ in 0..<200 where !signedOut.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(signedOut.withLock { $0 })
    }

    @Test func settingsHasNoSignOutWithoutLogin() async throws {
        let homes = HomeLocationStore(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let screen = try HostedScreen(SettingsScreen(notifier: .live, homes: homes))
        try await screen.find("집 위치 정하기")

        #expect(!screen.exists("로그아웃"))
    }
}

@MainActor
private final class SignOutSeen {
    var value: (Bool, Bool)?
}
