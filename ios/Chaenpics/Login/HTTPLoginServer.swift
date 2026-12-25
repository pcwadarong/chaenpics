import Foundation

/// `POST /auth/apple`로 identity token을 세션 토큰으로 바꾼다(`api/src/routes/auth.ts`).
/// 세션 없이 받는 유일한 라우트라 로그인 헤더를 붙이지 않는다.
struct HTTPLoginServer: LoginServer {
    private struct Body: Encodable {
        let identityToken: String
        let nonce: String
    }

    private struct Reply: Decodable {
        let sessionToken: String
    }

    private struct NoLogin: Login {
        func authorize(_ request: inout URLRequest) async throws {}
    }

    private let client: APIClient

    init(baseURL: URL, configuration: URLSessionConfiguration = .ephemeral) {
        client = APIClient(baseURL: baseURL, login: NoLogin(), configuration: configuration)
    }

    func sessionToken(identityToken: String, nonce: String) async throws -> String {
        let reply = try await client.send(.post, "/auth/apple", body: Body(identityToken: identityToken, nonce: nonce), as: Reply.self)
        return reply.sessionToken
    }
}
