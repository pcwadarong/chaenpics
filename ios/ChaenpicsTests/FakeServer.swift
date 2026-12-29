import Foundation
@testable import Chaenpics

/// 네트워크 대신 답하는 가짜 서버. 테스트마다 다른 호스트를 받아서 스위트끼리 함께 돌아도 섞이지 않는다.
final class FakeServer: URLProtocol, @unchecked Sendable {
    enum Reply {
        case json(Int, String)
        /// JSON에 응답 헤더를 더한다. 세션을 새로 주는 `X-Session-Token` 같은 것.
        case jsonWithHeaders(Int, String, headers: [String: String])
        case file(Int, contentType: String, Data)
        /// 머리를 직접 정한 답. R2의 조각 받기(206, `Content-Range`)를 흉내 낸다.
        case bytes(Int, headers: [String: String], Data)
        /// 본문을 여러 번에 나눠 보낸다. 큰 파일이 조각으로 도착하는 것을 흉내 낸다.
        case chunks(Int, headers: [String: String], [Data])
        /// 서버가 서명된 R2 주소로 넘기는 302.
        case redirect(to: URL)
        /// 테스트가 정한 때까지 기다렸다가 답한다.
        case later(@Sendable () async -> Reply)
        /// 답 없이 연결이 끊긴다. 서버가 저장한 뒤에 끊겼는지는 handler가 정한다.
        case drop(URLError.Code)
    }

    typealias Handler = @Sendable (URLRequest) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handlers: [String: Handler] = [:]
    nonisolated(unsafe) private static var logs: [String: [URLRequest]] = [:]

    static func start(_ handler: @escaping Handler) -> String {
        let host = "t\(UUID().uuidString.prefix(8).lowercased()).test"
        lock.withLock { handlers[host] = handler; handlers["r2.\(host)"] = handler }
        return host
    }

    static func requests(_ host: String) -> [URLRequest] { lock.withLock { logs[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let host = request.url!.host()!
        let handler = Self.lock.withLock {
            Self.logs[host.replacing("r2.", with: ""), default: []].append(request)
            return Self.handlers[host]!
        }
        answer(handler(request))
    }

    private func answer(_ reply: Reply) {
        let respond = { (status: Int, headers: [String: String], data: Data) in
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: data)
            self.client?.urlProtocolDidFinishLoading(self)
        }
        switch reply {
        case .json(let status, let text):
            respond(status, ["Content-Type": "application/json"], Data(text.utf8))
        case .jsonWithHeaders(let status, let text, let headers):
            respond(status, headers.merging(["Content-Type": "application/json"]) { $1 }, Data(text.utf8))
        case .file(let status, let contentType, let data):
            respond(status, ["Content-Type": contentType], data)
        case .bytes(let status, let headers, let data):
            respond(status, headers, data)
        case .chunks(let status, let headers, let chunks):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks { client?.urlProtocol(self, didLoad: chunk) }
            client?.urlProtocolDidFinishLoading(self)
        case .redirect(let url):
            let response = HTTPURLResponse(
                url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": url.absoluteString]
            )!
            // 로그인 헤더까지 그대로 옮긴 요청을 넘긴다. 빼는 것은 앱이 할 일이다.
            var next = request
            next.url = url
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        case .later(let make):
            Task { self.answer(await make()) }
        case .drop(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}

struct FakeLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
    }
}

/// 서버의 목록 하나를 `size`개씩 나눠 준다. `cursor`는 다음 장의 시작 위치다.
func page(_ items: [some Encodable], request: URLRequest, revision: String, size: Int = 2) -> FakeServer.Reply {
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let start = query.first { $0.name == "cursor" }.flatMap { Int($0.value ?? "") } ?? 0
    let end = min(start + size, items.count)
    let body: [String: Any?] = [
        "items": try! JSONSerialization.jsonObject(with: APIClient.encoder.encode(Array(items[start..<end]))),
        "next_cursor": end < items.count ? String(end) : nil,
        "revision": revision,
    ]
    return .json(200, String(decoding: try! JSONSerialization.data(withJSONObject: body.mapValues { $0 ?? NSNull() }), as: UTF8.self))
}

struct TrashRow: Encodable {
    let photo: Photo
    var purgeRequestedAt: Date?
    var purging = false
    var purgeError: String?

    private enum CodingKeys: String, CodingKey { case purgeRequestedAt, purging, purgeError }

    func encode(to encoder: any Encoder) throws {
        try photo.encode(to: encoder)
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(purgeRequestedAt, forKey: .purgeRequestedAt)
        try container.encode(purging, forKey: .purging)
        try container.encode(purgeError, forKey: .purgeError)
    }
}

/// 목데이터를 서버의 목록처럼 준다. 휴지통에는 목데이터의 첫 장을 넣는다.
struct DismissedRow: Encodable {
    let kind: String
    let targetId: String
    let dismissedAt: Date
}

struct SeedServer {
    var library: MockLibrary
    var trashed: [TrashRow]
    var dismissed: [DismissedRow]
    /// 벡터를 뺀 얼굴 목록(`embedding=0`)과 `POST /faces/embeddings`를 아는 서버인지. 기본은 둘 다 모르는 옛 서버라
    /// 얼굴 목록에 벡터를 넣어 준다. 그래야 벡터를 따로 받는 요청이 다른 시험의 요청 수에 끼지 않는다.
    var servesVectorsApart = false

    init() throws {
        library = try MockLibrary.load()
        var photo = library.photos.removeFirst()
        photo.deletedAt = Date(timeIntervalSince1970: 1_800_000_000)
        trashed = [TrashRow(photo: photo, purgeRequestedAt: photo.deletedAt, purgeError: "original_remains")]
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        dismissed = [
            DismissedRow(kind: "large_video", targetId: library.photos[0].id, dismissedAt: day),
            DismissedRow(kind: "similar_group", targetId: library.similarGroups[0].id, dismissedAt: day),
            DismissedRow(kind: "blog_waiting", targetId: photo.id, dismissedAt: day),
        ]
    }

    func reply(_ request: URLRequest, revision: String) -> FakeServer.Reply {
        switch request.url!.path() {
        case "/faces":
            page(
                servesVectorsApart && request.asksFacesWithoutVectors ? library.faces.map { $0.with(embedding: nil) } : library.faces,
                request: request, revision: revision
            )
        case "/faces/embeddings" where servesVectorsApart: FakeSync.embeddings(request, seed: self)
        case "/people/hidden": page(library.dismissedSuggestions, request: request, revision: revision)
        case "/cleanup/dismissed": page(dismissed, request: request, revision: revision)
        case "/photo-tags": page(library.photoTags, request: request, revision: revision)
        case "/memos": page(library.memos, request: request, revision: revision)
        case "/links": page(library.links, request: request, revision: revision)
        case "/similar-members": page(library.similarMembers, request: request, revision: revision)
        case "/similar-groups": page(library.similarGroups, request: request, revision: revision)
        case "/tags": page(library.tags, request: request, revision: revision)
        case "/photos": page(library.photos, request: request, revision: revision)
        case "/photos/trash": page(trashed, request: request, revision: revision)
        case "/folders": page(library.folders, request: request, revision: revision)
        default: onePhoto(request.url!.path())
        }
    }

    /// `GET /photos/:id`. 휴지통에 있는 사진도 준다. 쓰기 직전의 확인(`currentPhotos`)이 묻는다.
    private func onePhoto(_ path: String) -> FakeServer.Reply {
        let parts = path.split(separator: "/")
        guard parts.count == 2, parts[0] == "photos" else { return .json(404, #"{"error":"not_found"}"#) }
        let id = String(parts[1])
        guard let photo = library.photos.first(where: { $0.id == id }) ?? trashed.first(where: { $0.photo.id == id })?.photo else {
            return .json(404, #"{"error":"photo_not_found","photo_ids":["\#(id)"]}"#)
        }
        return .json(200, String(decoding: try! APIClient.encoder.encode(photo), as: UTF8.self))
    }
}

func makeClient(host: String) -> APIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeServer.self]
    return APIClient(baseURL: URL(string: "http://\(host)")!, login: FakeLogin(), configuration: configuration)
}

/// 답을 기다리는 변경도 호스트마다 다른 폴더에 남긴다. 다시 보내기 전에 쉬지 않는다.
/// 목록은 `cache`를 줄 때만 디스크에 둔다. 주지 않으면 앞의 테스트가 남긴 캐시를 읽지 않는다.
func makeRepository(
    host: String, syncInterval: Duration = .seconds(30 * 60), quietDelay: Duration = .seconds(120),
    files: PhotoFileCache? = nil, cache: LibraryCache? = nil,
    pending: PendingChangeStore? = nil, retryDelays: [Duration] = [.zero, .zero],
    outsideWrites: @escaping @Sendable () -> Int = { 0 }, outsideWriteGap: Duration = .seconds(30),
    contentHash: (@Sendable (Photo.ID) async -> String?)? = { testContentHash($0) },
    copyMethod: @escaping @Sendable () async -> Int = { CopyGroups.minMethod }
) -> HTTPPhotoRepository {
    let client = makeClient(host: host)
    let directory = URL.temporaryDirectory.appending(path: "PhotoFileCacheTests-\(host)")
    return HTTPPhotoRepository(
        client: client, syncInterval: syncInterval, quietDelay: quietDelay, files: files ?? PhotoFileCache(directory: directory), cache: cache,
        pending: pending ?? pendingStore(host: host), retryDelays: retryDelays, outsideWrites: outsideWrites,
        outsideWriteGap: outsideWriteGap, contentHash: contentHash, copyMethod: copyMethod
    )
}

/// 목록 없이 썸네일만 받는 테스트가 쓰는 원본 해시. 파일 이름에 들어간다(`PhotoFileCache`).
/// 받아 둔 목록에서 찾게 하려면 `makeRepository(contentHash: nil)`로 만든다.
func testContentHash(_ photoId: Photo.ID) -> String { "sha-\(photoId)" }

func pendingStore(host: String) -> PendingChangeStore {
    PendingChangeStore(directory: URL.temporaryDirectory.appending(path: "PendingChangesTests-\(host)"))
}

extension URLRequest {
    var path: String { url!.path() }

    /// 얼굴 목록의 첫 장. 목록 전체를 한 번 받을 때마다 하나다. `embedding=0`은 붙어도 `cursor`는 없다.
    var isFirstFacesPage: Bool {
        path == "/faces" && !(URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "cursor" }
    }

    /// 벡터를 뺀 얼굴 목록을 달라는 요청(`GET /faces?embedding=0`).
    var asksFacesWithoutVectors: Bool {
        (URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).contains { $0.name == "embedding" && $0.value == "0" }
    }

    /// URLProtocol에는 본문이 `httpBodyStream`으로 온다.
    var bodyData: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }

    /// 본문 JSON을 사전으로 읽는다.
    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
    }
}


final class HitCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

extension HTTPPhotoRepository {
    /// 서버에서 다시 받아 보고 읽는다. 닿지 못하면 받아 둔 값을 준다(서버와 같은지 모르는 값).
    func allPhotosAfterFetching() async throws -> [Photo] {
        try? await syncLibrary()
        return try await allPhotos()
    }
}
