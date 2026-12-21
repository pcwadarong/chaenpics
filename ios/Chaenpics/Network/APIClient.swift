import Foundation

/// 요청 하나에 로그인 정보를 붙인다. 로컬은 `LocalLogin`, 그 밖의 환경은 #18에서 만든다.
protocol Login: Sendable {
    func authorize(_ request: inout URLRequest) async throws
}

/// 서버에 닿지 못했거나, 서버의 답을 `PhotoRepositoryError`로 옮기지 못했다.
enum APIError: Error, Equatable {
    /// 답을 받지 못했다. 저장됐는지 모른다. 주소는 담지 않는다. 서명된 주소가 로그에 남으면 5분 동안 누구나 그 파일을 받는다.
    case unreachable(URLError.Code)
    /// 서버가 답했지만 오류 표(`ServerError`)에 없는 코드이거나, 표에 있어도 함께 와야 할 값이 빠졌다.
    case server(status: Int, code: String)
    /// JSON이 아니거나 모양이 다른 답.
    case invalidResponse(status: Int)
}

/// 로컬 서버(`api/`)와 JSON으로 주고받는다. 키는 snake_case, 시각은 초까지만 있는 UTC다(api/README "라우트").
struct APIClient: Sendable {
    enum Method: String, Sendable {
        case get = "GET", post = "POST", patch = "PATCH"
    }

    let baseURL: URL
    private let login: any Login
    private let session: URLSession

    /// `configuration`은 테스트가 가짜 응답을 끼울 때만 바꾼다.
    init(baseURL: URL, login: any Login, configuration: URLSessionConfiguration = .ephemeral) {
        // 서명된 주소가 폰에 남지 않게 캐시를 끈다. 로그인 헤더는 세션이 아니라 요청마다 넣는다.
        // 세션에 넣으면 R2로 넘어갈 때도 따라가고, R2는 서명된 주소에 Authorization이 같이 오면 거절한다(api/README "앱이 지킬 것").
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.baseURL = baseURL
        self.login = login
        self.session = URLSession(configuration: configuration)
    }

    func send<Response: Decodable>(
        _ method: Method, _ path: String, body: (any Encodable)? = nil, as _: Response.Type = Response.self
    ) async throws -> Response {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.httpMethod = method.rawValue
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        try await login.authorize(&request)

        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIError.unreachable(error.code)
        }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.invalidResponse(status: 0) }
        guard (200..<300).contains(status) else { throw ServerError.decode(status: status, data: data) }
        do {
            return try Self.decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.invalidResponse(status: status)
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()
}
