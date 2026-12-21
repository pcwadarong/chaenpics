import Foundation
import Testing
@testable import Chaenpics

/// 네트워크 대신 답을 돌려준다. 정적 값이라 이 스위트는 차례로 돈다.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var respond: (URLRequest) -> Result<(Int, Data), URLError> = { _ in .success((200, Data())) }
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(request.httpBodyStream.map(Self.read) ?? request.httpBody ?? Data())
        switch Self.respond(request) {
        case .success(let (status, data)):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}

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

private struct HeaderLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
    }
}

@Suite(.serialized)
struct APIClientTests {
    private let client: APIClient

    init() {
        StubProtocol.requests = []
        StubProtocol.bodies = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        client = APIClient(baseURL: URL(string: "http://localhost:8787")!, login: HeaderLogin(), configuration: configuration)
    }

    private struct Body: Encodable { let photoIds: [String]; let confirmedCount: Int }
    private struct Reply: Decodable, Equatable { let changeId: String; let changedCount: Int }

    @Test func sendsJSONWithLoginOnTheRequest() async throws {
        StubProtocol.respond = { _ in .success((200, Data(#"{"change_id":"c-1","changed_count":2}"#.utf8))) }

        let reply = try await client.send(
            .post, "/photos/trash", body: Body(photoIds: ["photo-01"], confirmedCount: 2), as: Reply.self
        )

        #expect(reply == Reply(changeId: "c-1", changedCount: 2))
        let request = try #require(StubProtocol.requests.first)
        #expect(request.url?.absoluteString == "http://localhost:8787/photos/trash")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        let sent = try JSONSerialization.jsonObject(with: try #require(StubProtocol.bodies.first)) as? [String: Any]
        #expect(sent?["photo_ids"] as? [String] == ["photo-01"])
        #expect(sent?["confirmed_count"] as? Int == 2)
    }

    @Test func serverErrorBecomesRepositoryError() async {
        StubProtocol.respond = { _ in .success((404, Data(#"{"error":"photo_not_found","photo_ids":["photo-09"]}"#.utf8))) }

        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-09")) {
            try await client.send(.get, "/photos/photo-09", as: Reply.self)
        }
    }

    /// 서명된 주소가 오류에 실려 화면이나 로그로 새지 않는다(api/README "앱이 지킬 것").
    @Test func transportErrorDropsTheURL() async throws {
        let signed = URL(string: "http://localhost:8787/originals/abc.jpg?X-Amz-Signature=secret")!
        StubProtocol.respond = { _ in
            .failure(URLError(.cannotConnectToHost, userInfo: [NSURLErrorFailingURLErrorKey: signed]))
        }

        let error = await #expect(throws: APIError.self) {
            try await client.send(.get, "/folders/inbox", as: Reply.self)
        }
        #expect(error == .unreachable(.cannotConnectToHost))
        #expect(!String(describing: error).contains("X-Amz"))
        #expect(!String(reflecting: error).contains("localhost"))
    }

    @Test func answerOfAnotherShapeIsInvalid() async {
        StubProtocol.respond = { _ in .success((200, Data(#"{"id":"folder-inbox"}"#.utf8))) }

        await #expect(throws: APIError.invalidResponse(status: 200)) {
            try await client.send(.get, "/folders/inbox", as: Reply.self)
        }
    }
}
