import Foundation

/// 요청 하나에 로그인 정보를 붙인다. 로컬은 `LocalLogin`, 그 밖의 서버는 `SessionLogin`이다.
protocol Login: Sendable {
    func authorize(_ request: inout URLRequest) async throws
    /// 서버의 답을 본다. `request`는 `authorize`를 지난 요청이다. 세션을 바꾸거나 끊는 데 쓴다.
    func received(_ response: HTTPURLResponse, for request: URLRequest)
    /// 서버에 묻지 않아도 로그인이 풀린 것을 안다. 그때는 폰에 받아 둔 목록을 먼저 보이지 않는다(`HTTPLibrarySync`).
    var isKnownExpired: Bool { get }
}

extension Login {
    func received(_ response: HTTPURLResponse, for request: URLRequest) {}
    var isKnownExpired: Bool { false }
}

/// 서버에 닿지 못했거나, 서버의 답을 `PhotoRepositoryError`로 옮기지 못했다.
enum APIError: Error, Equatable {
    /// 답을 받지 못했다. 저장됐는지 모른다. 주소는 담지 않는다. 서명된 주소가 로그에 남으면 5분 동안 누구나 그 파일을 받는다.
    case unreachable(URLError.Code)
    /// 서버가 답했지만 오류 표(`ServerError`)에 없는 코드이거나, 표에 있어도 함께 와야 할 값이 빠졌다.
    case server(status: Int, code: String)
    /// JSON이 아니거나 모양이 다른 답.
    case invalidResponse(status: Int)
    /// 사진 정보는 있는데 R2에 파일이 없다(404 XML `NoSuchKey`). 다시 받아도 같다.
    case fileMissing
    /// 서명된 주소를 다시 받아도 R2가 계속 403을 줬다.
    case fileLinkRefused
    /// 목록이 끝나지 않는다. 받은 적 있는 `next_cursor`가 다시 왔거나 장 수가 상한을 넘었다.
    case listNeverEnds
}

/// 로컬 서버(`api/`)와 JSON으로 주고받는다. 키는 snake_case, 시각은 초까지만 있는 UTC다(api/README "라우트").
struct APIClient: Sendable {
    enum Method: String, Sendable, Codable {
        case get = "GET", post = "POST", patch = "PATCH"
    }

    let baseURL: URL
    private let login: any Login
    private let session: URLSession

    /// 로그아웃했거나 토큰의 만료가 지났다(`Login.isKnownExpired`).
    var isLoginExpired: Bool { login.isKnownExpired }

    /// `configuration`은 테스트가 가짜 응답을 끼울 때만 바꾼다.
    init(baseURL: URL, login: any Login, configuration: URLSessionConfiguration = .ephemeral) {
        // 서명된 주소가 폰에 남지 않게 캐시를 끈다. 로그인 헤더는 세션이 아니라 요청마다 넣는다.
        // 세션에 넣으면 R2로 넘어갈 때도 따라가고, R2는 서명된 주소에 Authorization이 같이 오면 거절한다(api/README "앱이 지킬 것").
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.baseURL = baseURL
        self.login = login
        // 리다이렉트 규칙을 요청마다가 아니라 세션에 두어 JSON 요청과 다운로드가 같은 규칙을 지난다. 요청마다 두면 빠뜨린 요청이 생긴다.
        // 무엇을 빼는지와 왜 URLSession에만 맡기지 않는지는 아래 `DropLoginOnRedirect`에 적었다.
        self.session = URLSession(configuration: configuration, delegate: DropLoginOnRedirect.shared, delegateQueue: nil)
    }

    func send<Response: Decodable>(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], body: (any Encodable)? = nil,
        as _: Response.Type = Response.self
    ) async throws -> Response {
        let (status, data) = try await exchange(method, path, query: query, body: try body.map { try Self.encoder.encode($0) })
        return try Self.decode(status: status, data: data)
    }

    /// 상태 코드와 본문을 그대로 준다. 다시 보낼 변경은 처음 만든 본문 바이트를 그대로 넣는다(`ChangeSender`).
    /// 서버에 닿지 못했을 때만 던진다. `timeout`이 nil이면 세션의 기본값(60초)이다.
    func exchange(
        _ method: Method, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, timeout: Duration? = nil
    ) async throws -> (status: Int, data: Data) {
        var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method.rawValue
        if let timeout { request.timeoutInterval = Double(timeout.components.seconds) }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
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
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse(status: 0) }
        login.received(http, for: request)
        return (http.statusCode, data)
    }

    /// 2xx면 `Response`로 읽고, 아니면 서버의 오류를 `ServerError`로 옮겨 던진다.
    static func decode<Response: Decodable>(status: Int, data: Data, as _: Response.Type = Response.self) throws -> Response {
        guard (200..<300).contains(status) else { throw ServerError.decode(status: status, data: data) }
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw APIError.invalidResponse(status: status)
        }
    }

    /// 서버가 넘겨 주는 서명된 R2 주소에서 파일을 받아 `destination`에 둔다. 이미 있으면 바꾼다.
    /// 만료된 주소(403 XML)를 받으면 서버 주소부터 두 번까지 다시 요청한다. 서명된 주소는 오류에 담지 않는다.
    func download(_ path: String, to destination: URL) async throws {
        for _ in 0..<3 {
            var request = URLRequest(url: baseURL.appending(path: path))
            try await login.authorize(&request)

            let file: URL, response: URLResponse
            do {
                (file, response) = try await session.download(for: request)
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                throw APIError.unreachable(error.code)
            }
            defer { try? FileManager.default.removeItem(at: file) }
            guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse(status: 0) }
            login.received(http, for: request)
            let fromR2 = http.value(forHTTPHeaderField: "Content-Type")?.contains("xml") == true
            switch http.statusCode {
            case 200:
                // 같은 썸네일을 두 화면이 함께 받으면 먼저 끝난 쪽이 이미 두었다. 내용이 같으니 바꿔 둔다.
                do {
                    try FileManager.default.moveItem(at: file, to: destination)
                } catch CocoaError.fileWriteFileExists {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: file)
                }
                return
            case 403 where fromR2:
                continue
            case 404 where fromR2:
                throw APIError.fileMissing
            case let status:
                throw ServerError.decode(status: status, data: (try? Data(contentsOf: file)) ?? Data())
            }
        }
        throw APIError.fileLinkRefused
    }

    /// 서버가 넘겨 주는 서명된 R2 주소를 따라가지 않고 받는다. 동영상을 조각으로 받을 때 같은 주소를 몇 분 동안 다시 쓴다.
    /// 주소는 열쇠라 부르는 쪽도 로그와 오류에 담지 않는다.
    func signedLink(_ path: String) async throws -> URL {
        var request = URLRequest(url: baseURL.appending(path: path))
        try await login.authorize(&request)
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: StayOnRedirect.shared)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw APIError.unreachable(error.code)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse(status: 0) }
        login.received(http, for: request)
        guard (300..<400).contains(http.statusCode) else { throw ServerError.decode(status: http.statusCode, data: data) }
        guard let location = http.value(forHTTPHeaderField: "Location"), let url = URL(string: location, relativeTo: baseURL)
        else { throw APIError.invalidResponse(status: http.statusCode) }
        return url.absoluteURL
    }

    /// 서명된 주소에서 `range`만 받는다. 로그인 헤더는 붙이지 않는다(R2가 거절한다).
    /// 답의 머리를 받으면 돌아오고, 본문은 `RangedResponse.body`로 조각마다 흘려 준다. 다 쌓아 두지 않아 몇 GB 영상도 메모리를 쓰지 않는다.
    func ranged(_ url: URL, _ range: Range<Int64>) async throws -> RangedResponse {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let receiver = RangeReceiver()
        let task = session.dataTask(with: request)
        task.delegate = receiver
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.start(task, head: continuation)
            }
        } onCancel: {
            task.cancel()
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
        // 같은 내용이면 같은 바이트가 되게 한다. 답을 못 받은 변경을 사용자가 다시 보낼 때 남은 파일과 같은 요청인지 바이트로 본다.
        encoder.outputFormatting = .sortedKeys
        return encoder
    }()
}

/// 서명된 주소를 따라가지 않고 서버의 302를 그대로 받는다(`signedLink`).
private final class StayOnRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = StayOnRedirect()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}

/// R2가 준 조각 받기의 답. 본문은 다 받기 전부터 흘러온다.
struct RangedResponse: Sendable {
    let status: Int
    /// 파일 전체의 바이트 수. 조각이면 `Content-Range: bytes 0-99/1645`의 1645, 처음부터 다 주면(200) 본문 길이다. 모르면 nil이다.
    let total: Int64?
    /// R2의 오류(403 만료, 404 없음)는 XML로 온다. 우리 서버의 오류는 JSON이다.
    let isXML: Bool
    let body: AsyncThrowingStream<Data, any Error>

    /// `Content-Range`의 전체 크기를 읽는다. "bytes 0-99/1645" → 1645. 전체를 모르면("/*") nil이다.
    static func total(fromContentRange text: String?) -> Int64? {
        guard let text, let slash = text.lastIndex(of: "/") else { return nil }
        return Int64(text[text.index(after: slash)...])
    }
}

/// 조각 받기 하나의 머리와 본문을 넘긴다. 머리는 한 번만 넘기고, 본문은 도착하는 대로 흘린다.
/// 받는 쪽이 그만 읽으면(스트림이 끝나면) 받기를 멈춘다.
private final class RangeReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var head: CheckedContinuation<RangedResponse, any Error>?
    private var body: AsyncThrowingStream<Data, any Error>.Continuation?

    func start(_ task: URLSessionDataTask, head: CheckedContinuation<RangedResponse, any Error>) {
        lock.withLock { self.head = head }
        task.resume()
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse else {
            finish(throwing: APIError.invalidResponse(status: 0))
            return .cancel
        }
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        continuation.onTermination = { [weak dataTask] termination in
            if case .cancelled = termination { dataTask?.cancel() }
        }
        let head = lock.withLock {
            body = continuation
            defer { self.head = nil }
            return self.head
        }
        head?.resume(returning: RangedResponse(
            status: http.statusCode,
            total: RangedResponse.total(fromContentRange: http.value(forHTTPHeaderField: "Content-Range"))
                ?? (http.statusCode == 200 && http.expectedContentLength > 0 ? http.expectedContentLength : nil),
            isXML: http.value(forHTTPHeaderField: "Content-Type")?.contains("xml") == true,
            body: stream
        ))
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        _ = lock.withLock { body }?.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(throwing: error.map { error in
            guard let error = error as? URLError else { return error }
            return error.code == .cancelled ? CancellationError() : APIError.unreachable(error.code)
        })
    }

    /// 머리를 받기 전이면 머리를 기다리는 쪽에, 아니면 본문에 끝을 알린다. 주소는 담지 않는다.
    private func finish(throwing error: (any Error)?) {
        let (head, body) = lock.withLock {
            defer { self.head = nil; self.body = nil }
            return (self.head, self.body)
        }
        if let head { head.resume(throwing: error ?? APIError.invalidResponse(status: 0)) }
        if let error { body?.finish(throwing: error) } else { body?.finish() }
    }
}

/// 요청마다 넣은 로그인 헤더가 R2로 넘어갈 때 따라가지 않게 한다. R2는 서명된 주소에 `Authorization`이 함께 오면 거절한다.
/// URLSession도 `URLRequest`의 헤더는 넘길 때 뺀다(api/README "앱이 지킬 것", macOS 26.7에서 확인). 그 동작은 문서로 약속된 것이
/// 아니라서 OS가 바뀌어도 같게 여기서 한 번 더 뺀다. 가짜 응답으로 넘기는 테스트는 헤더를 그대로 옮기므로 이 코드만 본다.
private final class DropLoginOnRedirect: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = DropLoginOnRedirect()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }
}
