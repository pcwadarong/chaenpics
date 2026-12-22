import Foundation
import Testing
@testable import Chaenpics

/// 네트워크 대신 답을 돌려준다. 정적 값이라 이 스위트는 차례로 돈다.
private final class UploadStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var respond: (URLRequest) -> (Int, Data) = { _ in (200, Data()) }
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var bodies: [Data] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.append(request)
        Self.bodies.append(request.httpBody ?? request.httpBodyStream.map(Self.read) ?? Data())
        let (status, data) = Self.respond(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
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

private struct BearerLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
    }
}

@Suite(.serialized)
struct UploadServerTests {
    private let server: HTTPUploadServer

    init() {
        UploadStub.requests = []
        UploadStub.bodies = []
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UploadStub.self]
        let client = APIClient(baseURL: URL(string: "http://localhost:8787")!, login: BearerLogin(), configuration: configuration)
        server = HTTPUploadServer(client: client, configuration: configuration)
    }

    @Test("R2로 가는 PUT은 받은 메서드, 주소, 헤더를 그대로 쓰고 로그인 헤더를 붙이지 않아야 한다")
    func putUsesSignedRequestAsGiven() async throws {
        UploadStub.respond = { _ in (412, Data()) }
        let file = URL.temporaryDirectory.appending(path: "put-\(UUID().uuidString)")
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let signed = SignedPut(
            method: "PUT", url: URL(string: "http://localhost:8787/cdn-cgi/r2/originals/abc.jpg?X-Amz-Signature=secret")!,
            headers: ["if-none-match": "*", "x-amz-checksum-sha256": "q83vEjRWeJA="]
        )

        #expect(try await server.put(signed, file: file) == 412)

        let request = try #require(UploadStub.requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url == signed.url)
        #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
        #expect(request.value(forHTTPHeaderField: "x-amz-checksum-sha256") == "q83vEjRWeJA=")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test("POST /uploads의 답에서 있는 사진과, 이미 올라간 파일(null)을 구분해야 한다")
    func decodesUploadsAnswer() async throws {
        UploadStub.respond = { _ in (200, Data(#"{"status":"exists","photo":{"id":"p","deleted_at":null}}"#.utf8)) }
        #expect(try await server.requestUploads(sha256: "ab", fileName: "IMG_1.HEIC", liveVideoSha256: nil) == .exists)
        let sent = try JSONSerialization.jsonObject(with: try #require(UploadStub.bodies.first)) as? [String: String]
        #expect(sent == ["sha256": "ab", "file_name": "IMG_1.HEIC"])

        UploadStub.respond = { _ in
            (200, Data(#"{"status":"upload","uploads":{"original":{"method":"PUT","url":"http://r2/o","headers":{"if-none-match":"*"}},"thumb_sm":null,"thumb_lg":null}}"#.utf8))
        }
        let answer = try await server.requestUploads(sha256: "ab", fileName: "IMG_1.HEIC", liveVideoSha256: "cd")
        #expect(answer == .upload(
            original: SignedPut(method: "PUT", url: URL(string: "http://r2/o")!, headers: ["if-none-match": "*"]),
            thumbSmall: nil, thumbLarge: nil, liveVideo: nil
        ))
        let second = try JSONSerialization.jsonObject(with: UploadStub.bodies[1]) as? [String: String]
        #expect(second == ["sha256": "ab", "file_name": "IMG_1.HEIC", "live_video_sha256": "cd"])
    }

    @Test("POST /photos는 값이 없는 칸도 null로 보내고, 받은 편지함 id와 사진 앱 id를 넣어야 한다")
    func recordSendsEveryField() async throws {
        UploadStub.respond = { _ in (201, Data(#"{"id":"photo-9","sha256":"ab","deleted_at":null}"#.utf8)) }
        let photo = NewPhoto(
            sha256: "ab", md5: "cd", fileName: "IMG_1.HEIC", mime: "image/heic", bytes: 10, width: 4032, height: 3024,
            durationMs: nil, kind: .photo, takenAtOriginal: Date(timeIntervalSince1970: 1_797_563_400), tzOffset: 540,
            lat: nil, lng: nil, sourceAssetId: "asset-1"
        )

        let recorded = try await server.record(photo, in: "folder-inbox")

        #expect(recorded == RecordedPhoto(id: "photo-9", sha256: "ab", deletedAt: nil))
        let request = try #require(UploadStub.requests.first)
        #expect(request.url?.path() == "/photos")
        let body = try #require(UploadStub.bodies.first)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(Set(sent.keys) == [
            "sha256", "md5", "file_name", "folder_id", "mime", "bytes", "width", "height", "duration_ms", "kind", "favorite",
            "film_stock", "roll_no", "taken_at_original", "taken_at_override", "tz_offset", "lat", "lng", "location_override",
            "place_name", "source", "source_asset_id", "exif_json",
        ])
        #expect(sent["folder_id"] as? String == "folder-inbox")
        #expect(sent["taken_at_original"] as? String == "2026-12-18T03:10:00Z")
        #expect(sent["kind"] as? String == "photo")
        #expect(sent["source"] as? String == "photo_library")
        #expect(sent["source_asset_id"] as? String == "asset-1")
        #expect(sent["lat"] is NSNull)
        #expect(sent["duration_ms"] is NSNull)
        #expect(sent["exif_json"] is NSNull)
    }

    @Test("라이브 포토는 영상의 해시, 크기, md5를 live_video로 보내야 한다")
    func recordSendsLiveVideo() async throws {
        UploadStub.respond = { _ in (201, Data(#"{"id":"photo-9","sha256":"ab","deleted_at":null}"#.utf8)) }
        let photo = NewPhoto(
            sha256: "ab", md5: "cd", fileName: "IMG_1.HEIC", mime: "image/heic", bytes: 10, width: 4032, height: 3024,
            durationMs: nil, kind: .live, takenAtOriginal: Date(timeIntervalSince1970: 1_797_563_400), tzOffset: 540,
            lat: nil, lng: nil, sourceAssetId: "asset-1", liveVideo: NewPhoto.StoredFile(sha256: "ef", bytes: 3, md5: "01")
        )

        _ = try await server.record(photo, in: "folder-inbox")

        let body = try #require(UploadStub.bodies.first)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["kind"] as? String == "live")
        let video = try #require(sent["live_video"] as? [String: Any])
        #expect(video["sha256"] as? String == "ef")
        #expect(video["bytes"] as? Int == 3)
        #expect(video["md5"] as? String == "01")
    }

    @Test("묶음이면 bundle_id를 보내고, 답의 bundle_id를 읽어야 한다. 혼자인 사진은 키를 보내지 않는다")
    func recordSendsBundle() async throws {
        UploadStub.respond = { _ in (201, Data(#"{"id":"photo-9","sha256":"ab","deleted_at":null,"bundle_id":"older"}"#.utf8)) }
        var photo = NewPhoto(
            sha256: "ab", md5: "cd", fileName: "DSC_1.DNG", mime: "image/x-adobe-dng", bytes: 10, width: 6000, height: 4000,
            durationMs: nil, kind: .photo, takenAtOriginal: Date(timeIntervalSince1970: 1_797_563_400), tzOffset: 540,
            lat: nil, lng: nil, sourceAssetId: "asset-1"
        )
        photo.bundleId = "bundle-1"

        let recorded = try await server.record(photo, in: "folder-inbox")

        #expect(recorded.bundleId == "older", "이미 기록된 사진이면 서버가 준 번호를 그대로 믿는다")
        let body = try #require(UploadStub.bodies.first)
        let sent = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(sent["bundle_id"] as? String == "bundle-1")
    }

    @Test("실패를 큐의 이유로 옮기고, 원본이 다르다는 답은 다시 꺼낼 실패로 봐야 한다")
    func failureMapping() {
        #expect(UploadQueue.failure(APIError.unreachable(.timedOut)) == .unreachable)
        #expect(UploadQueue.failure(APIError.server(status: 409, code: "original_mismatch")) == .fileChanged)
        #expect(UploadQueue.failure(APIError.server(status: 409, code: "upload_incomplete")) == .rejected(status: 409, code: "upload_incomplete"))
        #expect(UploadQueue.failure(PhotoRepositoryError.photoPurging(["p"])) == .purging)
        #expect(UploadQueue.failure(APIError.server(status: 409, code: "live_video_purging")) == .purging)
        #expect(UploadQueue.failure(APIError.server(status: 409, code: "live_video_mismatch")) == .fileChanged)
    }
}
