import CryptoKit
import Foundation
import Observation

/// Apple 로그인 창이 끝난 결과. 시스템 창(`ASAuthorization`)은 시뮬레이터에서 띄울 수 없어 이 값으로 옮겨 시험한다.
enum AppleSignInOutcome: Equatable, Sendable {
    case identityToken(String)
    /// 사용자가 창을 닫았다. 알리지 않는다(docs/PLAN.md "로그인").
    case canceled
    /// Apple 쪽에서 끝내지 못했다. 폰에 Apple 계정이 없거나 토큰이 오지 않았다.
    case failed
}

/// identity token을 서버의 세션 토큰으로 바꾼다(`POST /auth/apple`).
protocol LoginServer: Sendable {
    func sessionToken(identityToken: String, nonce: String) async throws -> String
}

/// 로그인 한 번에 쓰는 값. 원래 값은 서버에, 해시는 Apple에 보낸다.
/// 토큰에는 해시만 들어가서 토큰만 빼 간 사람은 원래 값을 몰라 서버를 넘지 못한다(docs/APPLE.md "조각 1의 규칙").
struct LoginNonce: Equatable, Sendable {
    let raw: String

    /// 32바이트 난수의 16진수 64자. 서버는 16자보다 짧으면 받지 않는다.
    static func random() -> LoginNonce {
        LoginNonce(raw: SymmetricKey(size: .bits256).withUnsafeBytes { Self.hex($0) })
    }

    /// Apple에 넘기는 값. 서버와 같이 SHA-256의 16진수 소문자다.
    var hashed: String { Self.hex(SHA256.hash(data: Data(raw.utf8))) }

    private static func hex(_ bytes: some Sequence<UInt8>) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// 로그인 화면의 상태. 버튼 위 안내 한 칸과 로그인 여부를 맡는다.
@MainActor @Observable
final class LoginModel {
    /// 버튼 위 안내(시안 Login.dc.html의 2, 3).
    enum Notice: Equatable {
        /// 서버에 닿지 못했거나 서버가 5xx로 답했다.
        case unreachable
        /// 서버가 이 Apple 계정을 받지 않았다(401).
        case rejected
        /// 쓰는 중에 서버가 세션을 받지 않아(401) 로그인 화면으로 돌아왔다. 직접 로그아웃했을 때는 띄우지 않는다.
        case expired
        /// Apple 창이 실패했거나, 서버가 뜻밖의 답을 줬거나, 받은 토큰을 폰에 두지 못했다. 시안에 없어 2번 모양에 이유만 뺐다.
        case failed

        var title: String {
            switch self {
            case .unreachable, .failed: "로그인하지 못했어요"
            case .rejected: "이 Apple 계정은 들어올 수 없어요"
            case .expired: "로그인이 풀렸어요"
            }
        }

        var detail: String {
            switch self {
            case .unreachable: "서버에 닿지 못했어요. 다시 눌러 주세요"
            case .rejected: "다른 계정으로 로그인해 주세요"
            case .failed: "다시 눌러 주세요"
            case .expired: "다시 로그인해 주세요"
            }
        }
    }

    private(set) var isSignedIn: Bool
    private(set) var notice: Notice?
    /// 서버에 토큰을 바꾸러 간 동안. 버튼을 다시 누를 수 없다.
    private(set) var isSigningIn = false

    private let session: SessionLogin
    private let server: any LoginServer
    private let makeNonce: @Sendable () -> LoginNonce
    /// 로그아웃에서 토큰을 지우기 전에 할 일. 서버에서 이 기기를 지운다(`DeviceRegistrar.signOut`). 세션이 있어야 한다.
    private let beforeSignOut: @MainActor () async -> Void
    /// Apple 창을 연 로그인의 값. 창이 끝나면 비운다.
    private var pending: LoginNonce?

    init(
        session: SessionLogin, server: any LoginServer, makeNonce: @escaping @Sendable () -> LoginNonce = LoginNonce.random,
        beforeSignOut: @escaping @MainActor () async -> Void = {}
    ) {
        self.session = session
        self.server = server
        self.makeNonce = makeNonce
        self.beforeSignOut = beforeSignOut
        isSignedIn = session.isSignedIn
    }

    /// Apple 창을 열 때 부른다. 돌려준 해시를 Apple 요청의 nonce로 넣는다.
    func startSignIn() -> String {
        let nonce = makeNonce()
        pending = nonce
        return nonce.hashed
    }

    func finish(_ outcome: AppleSignInOutcome) async {
        guard let nonce = pending, !isSigningIn else { return }
        pending = nil
        switch outcome {
        case .canceled:
            return
        case .failed:
            notice = .failed
        case .identityToken(let identityToken):
            isSigningIn = true
            defer { isSigningIn = false }
            do {
                let token = try await server.sessionToken(identityToken: identityToken, nonce: nonce.raw)
                try session.signIn(token: token)
                notice = nil
                isSignedIn = true
            } catch {
                notice = Self.notice(for: error)
            }
        }
    }

    /// 401이나 로그아웃으로 세션이 끝나면 로그인 화면으로 돌아간다. 화면이 떠 있는 동안 돈다.
    func watch() async {
        isSignedIn = session.isSignedIn
        for await change in session.changes {
            isSignedIn = change == .signedIn
            switch change {
            case .signedIn, .signedOut: notice = nil
            case .expired: notice = .expired
            }
        }
    }

    /// 설정의 로그아웃. 화면은 바로 로그인 화면으로 가고, `beforeSignOut`이 끝난 뒤 기기에서 토큰을 지운다.
    /// 서버의 세션은 끊지 않는다. 서명 토큰이라 끊을 것이 없다(docs/APPLE.md "정한 것").
    func signOut() async {
        let token = session.currentToken
        isSignedIn = false
        notice = nil
        await beforeSignOut()
        // 기다리는 사이 다시 로그인했으면 그 토큰은 두고 간다(SessionLogin.received와 같은 "지금 토큰의 일만" 규칙).
        session.signOut(ifCurrent: token)
    }

    static func notice(for error: any Error) -> Notice {
        switch error {
        case APIError.server(status: 401, _): .rejected
        case let error where error.isUnreachable: .unreachable
        default: .failed
        }
    }
}
