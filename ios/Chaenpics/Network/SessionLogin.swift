import Foundation
import os
import Security

/// 서버가 준 세션 토큰을 두는 곳. 앱은 Keychain(`KeychainTokenStore`), 테스트는 메모리에 둔다.
protocol SessionTokenStore: Sendable {
    /// 없거나 읽지 못하면 nil. 로그아웃된 것으로 본다.
    func read() -> String?
    func save(_ token: String) throws
    func delete()
}

/// 세션 토큰을 Keychain에 둔다(docs/APPLE.md "정한 것"). 서버마다 따로 둬서 staging의 토큰을 다른 서버에 보내지 않는다.
struct KeychainTokenStore: SessionTokenStore {
    struct SaveFailed: Error { let status: OSStatus }

    static let service = "com.pcwadarong.chaenpics.session"
    /// 서버의 호스트. 주소가 바뀌면 다른 칸이라 다시 로그인한다.
    let account: String

    init(server: URL) {
        account = server.host() ?? server.absoluteString
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }

    func read() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func save(_ token: String) throws {
        let data = Data(token.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else {
            if status != errSecSuccess { throw SaveFailed(status: status) }
            return
        }
        var item = query
        item[kSecValueData as String] = data
        // 폰을 처음 잠금 해제한 뒤에는 백그라운드 작업(PhotoCheckTask)도 읽어야 한다.
        // ThisDeviceOnly라 iCloud 키체인과 기기 백업으로 다른 폰에 옮겨 가지 않는다.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(item as CFDictionary, nil)
        if added != errSecSuccess { throw SaveFailed(status: added) }
    }

    func delete() {
        SecItemDelete(query as CFDictionary)
    }
}

/// 서버가 서명한 세션 토큰으로 요청마다 로그인한다(docs/APPLE.md "조각 1의 규칙").
/// 서버가 응답 헤더로 새 토큰을 주면 바꿔 두고, 401이면 토큰을 지워 로그인 화면으로 돌아간다.
/// 토큰은 요청마다 읽어서 여러 요청이 함께 돌아도 된다. 바뀔 때마다 `changes`로 로그인 여부를 알린다.
final class SessionLogin: Login {
    enum Change: Equatable, Sendable {
        case signedIn
        /// 사용자가 로그아웃했다.
        case signedOut
        /// 서버가 401로 세션을 받지 않았다. 로그인 화면이 다시 로그인하라고 알린다.
        case expired
    }

    /// 남은 기간이 절반 아래면 서버가 이 헤더로 새 토큰을 준다(`api/src/auth/session.ts`의 `SESSION_HEADER`).
    static let renewalHeader = "X-Session-Token"

    /// 로그인 여부가 바뀔 때마다 새 값. 받는 쪽은 하나다(`LoginModel.watch`).
    let changes: AsyncStream<Change>
    private let continuation: AsyncStream<Change>.Continuation
    private let store: any SessionTokenStore
    private let state: OSAllocatedUnfairLock<State>

    private struct State {
        var token: String?
        /// 로그인할 때마다 하나씩 는다. 서버가 토큰을 새로 줘도 같은 로그인이라 그대로다.
        var generation = 0
    }

    init(store: any SessionTokenStore) {
        self.store = store
        state = OSAllocatedUnfairLock(initialState: State(token: store.read()))
        (changes, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    var isSignedIn: Bool { state.withLock { $0.token != nil } }

    /// 토큰이 없거나 토큰에 적힌 만료(`exp`)가 지났다. 서버가 401로 답할 것이라 폰에 받아 둔 목록을 먼저 보이지 않는다.
    /// 토큰을 지우지는 않는다. 폰의 시계가 틀렸을 수 있어 로그아웃은 서버의 401로만 한다.
    var isKnownExpired: Bool {
        guard let token = state.withLock({ $0.token }) else { return true }
        guard let expiry = Self.expiry(of: token) else { return false }
        return expiry <= .now
    }

    /// 토큰 앞부분(`{c, exp}` JSON의 base64url, api/src/auth/session.ts `issueSession`)의 만료. 읽지 못하면 nil이다.
    static func expiry(of token: String) -> Date? {
        guard let payload = token.split(separator: ".").first else { return nil }
        var base64 = payload.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        struct Claims: Decodable { let exp: Double }
        guard let data = Data(base64Encoded: base64), let claims = try? JSONDecoder().decode(Claims.self, from: data) else { return nil }
        return Date(timeIntervalSince1970: claims.exp)
    }

    /// 로그인으로 받은 토큰을 둔다. Keychain에 두지 못하면 로그인하지 않은 것으로 남는다.
    func signIn(token newToken: String) throws {
        // 저장도 잠금 안에서 한다. 밖에서 하면 로그아웃이나 늦은 갱신이 끼어들어 Keychain과 메모리의 토큰이 달라질 수 있다.
        try state.withLock { current in
            try store.save(newToken)
            current.token = newToken
            current.generation += 1
        }
        continuation.yield(.signedIn)
    }

    /// 기기에서 토큰을 지운다. 서버의 세션은 끊지 않는다. 서명 토큰이라 끊을 것이 없다(docs/APPLE.md "정한 것").
    /// 서버에 등록한 이 기기는 그 전에 `LoginModel.signOut`이 지운다.
    func signOut() {
        state.withLock { current in
            store.delete()
            current.token = nil
        }
        continuation.yield(.signedOut)
    }

    /// 지금 로그인의 번호. 로그아웃을 시작할 때 잡아 두고 `signOut(ifGeneration:)`에 넘긴다.
    var generation: Int { state.withLock { $0.generation } }

    /// 그 뒤로 다시 로그인하지 않았을 때만 로그아웃한다. 토큰 값으로 비교하면 기다리는 사이 서버가 토큰을 새로 줬을 때
    /// 다시 로그인한 것으로 잘못 보고 새 토큰을 Keychain에 남긴다.
    func signOut(ifGeneration expected: Int) {
        let ended = state.withLock { current in
            guard current.generation == expected, current.token != nil else { return false }
            store.delete()
            current.token = nil
            return true
        }
        if ended { continuation.yield(.signedOut) }
    }

    func authorize(_ request: inout URLRequest) async throws {
        // 로그아웃된 채로 서버에 보내지 않는다. 서버가 401로 답할 때와 같은 오류라 받는 쪽은 둘을 나누지 않는다.
        guard let token = state.withLock({ $0.token }) else { throw APIError.server(status: 401, code: "unauthorized") }
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    }

    /// 지금 토큰으로 보낸 요청의 답만 본다. 로그아웃하거나 다시 로그인한 뒤에 늦게 온 답이
    /// 새 로그인을 끊거나, 지운 토큰 대신 새 토큰을 되살리지 않게 한다.
    func received(_ response: HTTPURLResponse, for request: URLRequest) {
        guard let sent = Self.bearer(request) else { return }
        if response.statusCode == 401 {
            let ended = state.withLock { current in
                guard current.token == sent else { return false }
                store.delete()
                current.token = nil
                return true
            }
            if ended { continuation.yield(.expired) }
        } else if let renewed = response.value(forHTTPHeaderField: Self.renewalHeader), !renewed.isEmpty {
            state.withLock { current in
                guard current.token == sent else { return }
                // Keychain에 두지 못해도 지금 토큰은 아직 쓸 수 있다. 다음 답에서 다시 받는다.
                guard (try? store.save(renewed)) != nil else { return }
                current.token = renewed
            }
        }
    }

    private static func bearer(_ request: URLRequest) -> String? {
        guard let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Bearer ") else { return nil }
        return String(header.dropFirst("Bearer ".count))
    }
}
