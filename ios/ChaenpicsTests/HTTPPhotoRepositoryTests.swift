import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 네트워크 대신 답하는 가짜 서버. 테스트마다 다른 호스트를 받아서 스위트끼리 함께 돌아도 섞이지 않는다.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    enum Reply {
        case json(Int, String)
        case file(Int, contentType: String, Data)
        /// 서버가 서명된 R2 주소로 넘기는 302.
        case redirect(to: URL)
        /// 테스트가 정한 때까지 기다렸다가 답한다.
        case later(@Sendable () async -> Reply)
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
        case .file(let status, let contentType, let data):
            respond(status, ["Content-Type": contentType], data)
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
        }
    }

    override func stopLoading() {}
}

private struct HeaderLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer test", forHTTPHeaderField: "Authorization")
    }
}

/// 서버의 목록 하나를 `size`개씩 나눠 준다. `cursor`는 다음 장의 시작 위치다.
private func page(_ items: [some Encodable], request: URLRequest, revision: String, size: Int = 2) -> FakeServer.Reply {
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

private struct TrashRow: Encodable {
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
private struct DismissedRow: Encodable {
    let kind: String
    let targetId: String
    let dismissedAt: Date
}

private struct SeedServer {
    var library: MockLibrary
    var trashed: [TrashRow]
    var dismissed: [DismissedRow]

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
        case "/faces": page(library.faces, request: request, revision: revision)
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
        default: .json(404, #"{"error":"not_found"}"#)
        }
    }
}

private func makeClient(host: String) -> APIClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeServer.self]
    return APIClient(baseURL: URL(string: "http://\(host)")!, login: HeaderLogin(), configuration: configuration)
}

private func makeRepository(host: String, maxAge: Duration = .seconds(30), files: PhotoFileCache? = nil) -> HTTPPhotoRepository {
    let client = makeClient(host: host)
    let directory = URL.temporaryDirectory.appending(path: "PhotoFileCacheTests-\(host)")
    return HTTPPhotoRepository(client: client, maxAge: maxAge, files: files ?? PhotoFileCache(directory: directory))
}

private extension URLRequest {
    var path: String { url!.path() }
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPPhotoRepositoryTests {
    @Test func readsEveryListOfTheSeedAcrossPages() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { seed.reply($0, revision: "r1") }
        let repository = makeRepository(host: host)

        #expect(try await repository.folders() == seed.library.folders)
        #expect(try await repository.allPhotos() == seed.library.photos)
        #expect(try await repository.tags() == seed.library.tags)
        // 휴지통에 있는 사진의 태그와 메모도 준다.
        #expect(try await repository.photoTags() == seed.library.photoTags)
        #expect(try await repository.memos() == seed.library.memos)
        #expect(try await repository.links() == seed.library.links)
        #expect(try await repository.faces() == seed.library.faces)
        #expect(try await repository.similarGroups() == seed.library.similarGroups)
        #expect(try await repository.similarMembers() == seed.library.similarMembers)
        #expect(try await repository.dismissedSuggestions() == seed.library.dismissedSuggestions)
        // 휴지통에 있는 사진의 것도 준다. 빼면 복구한 사진이 다시 추천된다.
        #expect(try await repository.dismissedCleanupItems().map(\.id) == seed.dismissed.map {
            DismissedCleanupItem.ID(kind: CleanupKind(rawValue: $0.kind)!, targetId: $0.targetId)
        })

        let folder = try #require(seed.library.photos.first?.folderId)
        #expect(try await repository.photos(in: folder) == seed.library.photos.filter { $0.folderId == folder })
        await #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) {
            try await repository.photos(in: "folder-none")
        }

        // 여러 목록을 읽어도 받기는 한 번이다. 목록마다 두 개씩 나눠 받았다.
        let requests = FakeServer.requests(host)
        #expect(requests.filter { $0.path == "/photos" }.count == (seed.library.photos.count + 1) / 2)
        #expect(requests.filter { $0.path == "/folders" }.count == (seed.library.folders.count + 1) / 2)
        // 가리키는 목록을 먼저, 폴더를 마지막에 받는다.
        let order = requests.map(\.path).reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
        #expect(order == [
            "/faces", "/people/hidden", "/cleanup/dismissed", "/photo-tags", "/memos", "/links", "/similar-members",
            "/similar-groups", "/tags", "/photos", "/photos/trash", "/folders",
        ])
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test" })
    }

    @Test func trashKeepsPurgeState() async throws {
        let seed = try SeedServer()
        let repository = makeRepository(host: FakeServer.start { seed.reply($0, revision: "r1") })

        let trashed = try #require(try await repository.trashedPhotos().first)

        #expect(trashed.photo == seed.trashed[0].photo)
        #expect(trashed.deletedAt == seed.trashed[0].photo.deletedAt)
        #expect(trashed.purgeRequestedAt == seed.trashed[0].purgeRequestedAt)
        #expect(trashed.purgeError == .originalRemains)
        #expect(!trashed.isPurging)
    }

    /// 다른 목록과 시점이 다르면 받은 것을 버리고 처음부터 다시 받는다. 다시 받을 때는 모두 같은 시점이다.
    @Test func restartsWhenListsDisagree() async throws {
        let seed = try SeedServer()
        let rounds = HitCount()
        let host = FakeServer.start { request in
            if request.path == "/faces", request.url!.query() == nil { rounds.add() }
            let stale = rounds.value == 1 && request.path == "/folders"
            return seed.reply(request, revision: stale ? "r0" : "r\(rounds.value)")
        }

        #expect(try await makeRepository(host: host).folders() == seed.library.folders)
        #expect(rounds.value == 2)
    }

    /// 409 `list_changed`가 이어지면 정해진 횟수만 다시 받고, 전에 받은 것을 그대로 준다.
    @Test func keepsPreviousLibraryWhenListKeepsChanging() async throws {
        let seed = try SeedServer()
        let changing = HitCount()
        let host = FakeServer.start { request in
            if changing.value > 0, request.path == "/photos", request.url!.query() != nil {
                changing.add()
                return .json(409, #"{"error":"list_changed"}"#)
            }
            return seed.reply(request, revision: "r1")
        }
        let repository = makeRepository(host: host, maxAge: .zero)
        let before = try await repository.allPhotos()

        changing.add()
        #expect(try await repository.allPhotos() == before)
        #expect(changing.value == 1 + HTTPLibrarySync.maxAttempts)
    }

    /// 받는 중에 두 화면이 함께 읽어도 받기는 한 벌만 나가고, 횟수를 넘기면 둘 다 전에 받은 것을 받는다.
    /// 같이 기다리던 쪽이 대체값 대신 `ListChanged`를 받던 버그를 다시 만들면 실패한다.
    @Test func concurrentReadsShareOneLoadAndBothKeepPrevious() async throws {
        let seed = try SeedServer()
        let changing = HitCount()
        let gate = Gate()
        let host = FakeServer.start { request in
            guard changing.value > 0, request.path == "/folders", request.url!.query() == nil else {
                return seed.reply(request, revision: "r1")
            }
            return .later {
                _ = await gate.enter()
                return .json(409, #"{"error":"list_changed"}"#)
            }
        }
        let library = HTTPLibrarySync(client: makeClient(host: host), maxAge: .zero)
        let before = try await library.current()
        let firstPages = { FakeServer.requests(host).filter { $0.path == "/faces" && $0.url!.query() == nil }.count }
        #expect(firstPages() == 1)

        changing.add()
        async let first = library.current()
        await gate.waitForCalls(1)
        async let second = library.current()
        // 첫 번째 시도가 문 앞에서 멈춘 사이에 두 번째 읽기가 받는 중인 것에 들어올 때까지 기다린다.
        while await library.joined < 1 { try await Task.sleep(for: .milliseconds(1)) }
        for call in 1...HTTPLibrarySync.maxAttempts {
            await gate.waitForCalls(call)
            await gate.open(call)
        }

        #expect(try await first.photos == before.photos)
        #expect(try await second.photos == before.photos)
        #expect(await gate.calls == HTTPLibrarySync.maxAttempts)
        #expect(firstPages() == 1 + HTTPLibrarySync.maxAttempts)
    }

    /// 서버가 같은 `next_cursor`를 다시 주면 그 자리에서 멈춘다. 계속 받으면 끝나지 않는다.
    @Test func listStopsWhenCursorRepeats() async throws {
        let host = FakeServer.start { _ in .json(200, #"{"items":[],"next_cursor":"same","revision":"r1"}"#) }

        await #expect(throws: APIError.listNeverEnds) { _ = try await makeClient(host: host).fetchList("/tags", as: Chaenpics.Tag.self) }
        #expect(FakeServer.requests(host).count == 2)
    }

    /// 매번 다른 `next_cursor`가 와도 장 수가 상한에 닿으면 멈춘다.
    @Test func listStopsAtPageLimit() async throws {
        let pages = HitCount()
        let host = FakeServer.start { _ in
            pages.add()
            return .json(200, #"{"items":[],"next_cursor":"c\#(pages.value)","revision":"r1"}"#)
        }

        await #expect(throws: APIError.listNeverEnds) {
            _ = try await makeClient(host: host).fetchList("/tags", as: Chaenpics.Tag.self, maxPages: 5)
        }
        #expect(pages.value == 5)
    }

    /// 끝나지 않는 목록을 만나면 읽기는 실패하고, 전에 받은 것은 바뀌지 않고 남는다.
    @Test func endlessListKeepsPreviousLibrary() async throws {
        let seed = try SeedServer()
        let endless = HitCount()
        let host = FakeServer.start { request in
            if endless.value > 0, request.path == "/photos" {
                return .json(200, #"{"items":[],"next_cursor":"same","revision":"r1"}"#)
            }
            return seed.reply(request, revision: "r1")
        }
        let library = HTTPLibrarySync(client: makeClient(host: host))
        let before = try await library.current()

        endless.add()
        await #expect(throws: APIError.listNeverEnds) { _ = try await library.refresh() }
        #expect(try await library.current().photos == before.photos)
    }

    @Test func firstLoadFailsWhenListKeepsChanging() async throws {
        let host = FakeServer.start { _ in .json(409, #"{"error":"list_changed"}"#) }

        await #expect(throws: ListChanged.self) { try await makeRepository(host: host).folders() }
    }

    /// 다음에 받으면 이어지도록, 모르는 사진이나 태그를 가리키는 항목은 지우지 않고 화면에서만 뺀다.
    @Test func hidesWhatPointsAtUnknownPhotos() async throws {
        var seed = try SeedServer()
        let late = seed.library.photos.removeLast()
        seed.library.photoTags.append(PhotoTag(photoId: late.id, tagId: seed.library.tags[0].id))
        seed.library.photoTags.append(PhotoTag(photoId: seed.library.photos[0].id, tagId: "tag-late"))
        seed.library.links.append(PhotoLink(id: "link-late", photoId: late.id, url: URL(string: "https://a.example")!, label: nil, app: nil))
        seed.library.faces.append(Face(id: "face-late", photoId: late.id, tagId: nil, embedding: nil))
        seed.dismissed.append(DismissedRow(kind: "screenshot", targetId: late.id, dismissedAt: .now))
        seed.dismissed.append(DismissedRow(kind: "similar_group", targetId: "group-late", dismissedAt: .now))
        var lostFolder = seed.library.photos[1]
        lostFolder.folderId = "folder-late"
        seed.library.photos[1] = lostFolder
        let covered = seed.library.folders[0]
        seed.library.folders[0] = Folder(
            id: covered.id, parentId: covered.parentId, name: covered.name, sortOrder: covered.sortOrder,
            coverPhotoId: late.id, offlinePinned: covered.offlinePinned, updatedAt: covered.updatedAt
        )
        let server = seed
        let repository = makeRepository(host: FakeServer.start { server.reply($0, revision: "r1") })

        #expect(try await !repository.photoTags().contains { $0.photoId == late.id || $0.tagId == "tag-late" })
        #expect(try await !repository.links().contains { $0.id == "link-late" })
        #expect(try await !repository.faces().contains { $0.id == "face-late" })
        #expect(try await repository.dismissedCleanupItems().count == seed.dismissed.count - 2)
        #expect(try await !repository.allPhotos().contains { $0.id == lostFolder.id })
        #expect(try await repository.folders().first { $0.id == covered.id }?.coverPhotoId == nil)
    }

    @Test func libraryKeepsHiddenRowsForTheNextLoad() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { seed.reply($0, revision: "r1") }
        var library = try await HTTPLibrarySync(client: makeClient(host: host)).refresh()
        library.photoTags.append(PhotoTag(photoId: "photo-late", tagId: library.tags[0].id))

        #expect(!library.visible.photoTags.contains { $0.photoId == "photo-late" })
        #expect(library.photoTags.contains { $0.photoId == "photo-late" })
        var late = library.photos[0]
        late = Photo(
            id: "photo-late", folderId: late.folderId, sha256: late.sha256, r2Key: late.r2Key, thumbSmKey: late.thumbSmKey,
            thumbLgKey: late.thumbLgKey, mime: late.mime, bytes: late.bytes, width: late.width, height: late.height,
            durationMs: late.durationMs, kind: late.kind, favorite: late.favorite, filmStock: late.filmStock, rollNo: late.rollNo,
            takenAtOriginal: late.takenAtOriginal, takenAtOverride: late.takenAtOverride, tzOffset: late.tzOffset,
            lat: late.lat, lng: late.lng, locationOverride: late.locationOverride, placeName: late.placeName,
            source: late.source, sourceAssetId: late.sourceAssetId, fileName: late.fileName, importedAt: late.importedAt,
            exifJson: nil, deletedAt: nil
        )
        library.photos.append(late)
        #expect(library.visible.photoTags.contains { $0.photoId == "photo-late" })
    }

    /// 서버는 벡터를 읽지 못한 얼굴의 `embedding`을 null로 준다(서버 PR 57). 얼굴은 남고, 다른 얼굴과 묶이지 않는다.
    @Test func faceWithoutVectorStaysApart() async throws {
        let face = try APIClient.decoder.decode(
            Face.self, from: Data(#"{"id":"f1","photo_id":"p1","tag_id":null,"bbox":[0,0,1,1],"embedding":null}"#.utf8)
        )
        #expect(face.embedding == nil)

        var library = try MockLibrary.load()
        let photos = Array(library.photos.prefix(2))
        library.faces = photos.enumerated().map { Face(id: "face-\($0)", photoId: $1.id, tagId: nil, embedding: nil) }
        let people = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: [], faces: library.faces, dismissed: []
        )
        #expect(people.unknownFaces.count == 2)
    }

    @Test func photoReadsOneWithExif() async throws {
        let seed = try SeedServer()
        let photo = seed.library.photos[0]
        let host = FakeServer.start { request in
            request.path == "/photos/\(photo.id)"
                ? .json(200, String(decoding: try! APIClient.encoder.encode(photo), as: UTF8.self))
                : .json(404, #"{"error":"photo_not_found","photo_ids":["\#(photo.id)"]}"#)
        }
        let repository = makeRepository(host: host)

        #expect(try await repository.photo(id: photo.id) == photo)
        await #expect(throws: PhotoRepositoryError.photoNotFound(photo.id)) { try await repository.photo(id: "photo-none") }
    }

    @Test func exportSkipsPhotosGoneOrTrashed() async throws {
        let seed = try SeedServer()
        let kept = seed.library.photos[0]
        let trashed = seed.trashed[0].photo
        let host = FakeServer.start { request in
            switch request.path {
            case "/photos/\(kept.id)": .json(200, String(decoding: try! APIClient.encoder.encode(kept), as: UTF8.self))
            case "/photos/\(trashed.id)": .json(200, String(decoding: try! APIClient.encoder.encode(trashed), as: UTF8.self))
            default: .json(404, #"{"error":"photo_not_found","photo_ids":["gone"]}"#)
            }
        }

        let photos = try await makeRepository(host: host).photosToExport([kept.id, trashed.id, "gone"])

        #expect(photos == [kept])
    }
}

/// 서명된 주소로 파일을 받는 길(api/README "파일 내려받기").
@Suite(.timeLimit(.minutes(1)))
struct HTTPPhotoFileTests {
    private static let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).jpegData(withCompressionQuality: 0.8) { context in
        UIColor.red.setFill()
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    private static func r2(_ host: String, _ name: String) -> URL {
        URL(string: "http://r2.\(host)/bucket/\(name)?X-Amz-Signature=secret")!
    }

    @Test func thumbnailFollowsSignedLinkWithoutLoginAndIsCached() async throws {
        let host = FakeServer.start { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .file(200, contentType: "image/jpeg", Self.jpeg)
                : .redirect(to: Self.r2(request.url!.host()!, "thumb.jpg"))
        }
        let repository = makeRepository(host: host)

        let image = try await repository.thumbnail(for: "photo-01", size: .small)
        _ = try await repository.thumbnail(for: "photo-01", size: .small)

        #expect(image.size.width > 0)
        let requests = FakeServer.requests(host)
        #expect(requests.map(\.path) == ["/photos/photo-01/thumb_sm", "/bucket/thumb.jpg"])
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer test")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// JSON 요청도 다른 곳으로 넘어가면 로그인 헤더를 빼고 따라간다. 다운로드와 같은 규칙이다.
    @Test func jsonRedirectDropsLogin() async throws {
        let host = FakeServer.start { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .json(200, #"{"id":"folder-inbox"}"#)
                : .redirect(to: Self.r2(request.url!.host()!, "inbox"))
        }

        #expect(try await makeRepository(host: host).inboxFolderId() == "folder-inbox")
        let requests = FakeServer.requests(host)
        #expect(requests.map(\.path) == ["/folders/inbox", "/bucket/inbox"])
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer test")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// 만료된 주소(403 XML)면 R2에 다시 가지 않고 서버 주소부터 다시 요청한다.
    @Test func expiredLinkAsksTheServerAgain() async throws {
        let expired = HitCount()
        let host = FakeServer.start { request in
            guard request.url!.host()!.hasPrefix("r2.") else {
                return .redirect(to: Self.r2(request.url!.host()!, expired.value == 0 ? "old" : "new"))
            }
            if request.url!.path().hasSuffix("old") {
                expired.add()
                return .file(403, contentType: "application/xml", Data("<Error><Code>ExpiredRequest</Code></Error>".utf8))
            }
            return .file(200, contentType: "application/octet-stream", Data("original".utf8))
        }
        let destination = URL.temporaryDirectory.appending(path: "original-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: destination) }

        try await makeRepository(host: host).copyOriginal(of: try MockLibrary.load().photos[0], to: destination)

        #expect(try Data(contentsOf: destination) == Data("original".utf8))
        let paths = FakeServer.requests(host).map(\.path)
        #expect(paths.filter { $0.hasSuffix("/original") }.count == 2)
        #expect(paths.filter { $0.hasPrefix("/bucket/") } == ["/bucket/old", "/bucket/new"])
    }

    @Test func linkThatKeepsFailingStopsAfterRetries() async throws {
        let host = FakeServer.start { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .file(403, contentType: "application/xml", Data("<Error/>".utf8))
                : .redirect(to: Self.r2(request.url!.host()!, "old"))
        }

        await #expect(throws: APIError.fileLinkRefused) {
            try await makeRepository(host: host).thumbnail(for: "photo-01", size: .large)
        }
        #expect(FakeServer.requests(host).filter { $0.path.hasSuffix("/thumb_lg") }.count == 3)
    }

    /// 404는 누가 답했는지로 구분한다. 서버의 JSON이면 사진이 없고, R2의 XML이면 파일만 없다.
    @Test func missingPhotoAndMissingFileDiffer() async throws {
        let host = FakeServer.start { request in
            if request.url!.host()!.hasPrefix("r2.") {
                return .file(404, contentType: "application/xml", Data("<Error><Code>NoSuchKey</Code></Error>".utf8))
            }
            return request.path.hasPrefix("/photos/gone/")
                ? .json(404, #"{"error":"photo_not_found","photo_ids":["gone"]}"#)
                : .redirect(to: Self.r2(request.url!.host()!, "missing"))
        }
        let repository = makeRepository(host: host)

        await #expect(throws: PhotoRepositoryError.photoNotFound("gone")) {
            try await repository.thumbnail(for: "gone", size: .small)
        }
        await #expect(throws: APIError.fileMissing) {
            try await repository.thumbnail(for: "photo-01", size: .small)
        }
    }

    @Test func cacheFileNameDoesNotCarryTheId() {
        let cache = PhotoFileCache(directory: URL(filePath: "/cache"))

        let url = cache.url(of: "../../escape", .thumbSm)

        #expect(url.deletingLastPathComponent().path() == "/cache/thumb_sm/")
        #expect(!url.lastPathComponent.contains("escape"))
    }
}

private final class HitCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
