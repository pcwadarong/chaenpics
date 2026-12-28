import Foundation
import Testing
@testable import Chaenpics

/// 목록 전체 대신 `GET /sync`로 바뀐 것만 받기(docs/CACHING.md 9절 "PR 7에서 정한 것").

/// 서버 시험(api/test/sync.test.ts)이 변경마다 남긴 앞뒤 목록과 `/sync`의 답(docs/fixtures/sync-cases.json).
private struct SyncCase: @unchecked Sendable {
    let name: String
    let token: String
    let before: [String: Data]
    let after: [String: Data]
    let sync: Data
    let afterFaces: [[String: Any]]

    static func all() throws -> [SyncCase] {
        let url = try #require(Bundle(for: SyncBundleToken.self).url(forResource: "sync-cases", withExtension: "json"))
        let root = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let rows = try #require(root["rows"] as? [Any])
        func lists(_ value: Any?) throws -> [String: Data] {
            let lists = try #require(value as? [String: [String: Any]])
            return try lists.mapValues { list in
                var list = list
                list["items"] = (list["items"] as? [Int] ?? []).map { rows[$0] }
                return try JSONSerialization.data(withJSONObject: list)
            }
        }
        return try (root["cases"] as? [[String: Any]] ?? []).map { item in
            let after = try #require(item["after"] as? [String: [String: Any]])
            return SyncCase(
                name: item["name"] as? String ?? "", token: item["token"] as? String ?? "",
                before: try lists(item["before"]), after: try lists(item["after"]),
                sync: try JSONSerialization.data(withJSONObject: item["sync"] as Any),
                afterFaces: (after["/faces"]?["items"] as? [Int] ?? []).compactMap { rows[$0] as? [String: Any] }
            )
        }
    }
}

/// 앞의 목록을 주다가 `advance` 뒤로는 뒤의 목록과 `/sync`의 답을 준다.
private final class FixtureServer: @unchecked Sendable {
    private let lock = NSLock()
    private let item: SyncCase
    private var isAfter = false

    init(_ item: SyncCase) { self.item = item }

    func advance() { lock.withLock { isAfter = true } }

    func handle(_ request: URLRequest) -> FakeServer.Reply {
        lock.withLock {
            let text = { (data: Data) in String(decoding: data, as: UTF8.self) }
            switch request.path {
            case "/sync":
                let since = request.url!.query()?.contains("since=") == true
                if !since { return .json(200, #"{"token":"\#(item.token)"}"#) }
                return .json(200, text(item.sync))
            case "/faces/embeddings":
                let ids = Set(request.json["ids"] as? [String] ?? [])
                let items = item.afterFaces.filter { ids.contains($0["id"] as? String ?? "") }.map {
                    ["id": $0["id"] as Any, "embedding": $0["embedding"] ?? NSNull()]
                }
                return .json(200, text(try! JSONSerialization.data(withJSONObject: ["items": items, "missing": [String]()])))
            default:
                guard let list = (isAfter ? item.after : item.before)[request.path] else {
                    return .json(404, #"{"error":"route_not_found"}"#)
                }
                return .json(200, text(list))
            }
        }
    }
}

/// 순서와 `revision`을 빼고 견준다. 앱은 id로 읽는다. 휴지통의 비우기 상태는 `/sync`에 없어 사진만 견주고(5-2),
/// 벡터는 nil과 빈 배열을 같게 본다. 둘 다 "벡터 없음"이다.
private func normalized(_ library: HTTPLibrary) -> [String: [String]] {
    func sorted(_ list: [some Any]) -> [String] { list.map { String(describing: $0) }.sorted() }
    let faces = library.faces.map { Face(id: $0.id, photoId: $0.photoId, tagId: $0.tagId, embedding: $0.embedding ?? [], bbox: $0.bbox) }
    return [
        "faces": sorted(faces), "hidden": sorted(library.hidden), "dismissed": sorted(library.dismissed),
        "photoTags": sorted(library.photoTags), "memos": sorted(library.memos), "links": sorted(library.links),
        "similarMembers": sorted(library.similarMembers), "similarGroups": sorted(library.similarGroups),
        "tags": sorted(library.tags), "photos": sorted(library.photos), "trashed": sorted(library.trashed.map(\.photo)),
        "folders": sorted(library.folders),
    ]
}

/// 마지막 전체 받기의 때를 시험이 앞으로 돌린다.
private final class WallClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    var value: Date { lock.withLock { now } }
    func advance(_ seconds: TimeInterval) { lock.withLock { now += seconds } }
}

private func fullFetches(_ host: String) -> Int {
    FakeServer.requests(host).filter { $0.isFirstFacesPage }.count
}

private func changeFetches(_ host: String) -> Int {
    FakeServer.requests(host).filter { $0.path == "/sync" && $0.url!.query()?.contains("since=") == true }.count
}

/// 정한 요청에 정한 횟수만큼 정한 답(기본은 500)을 준다. 키는 "GET /sync"(토큰), "GET /sync?since", "POST /faces/embeddings" 같은 것.
private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var left: [String: (count: Int, reply: FakeServer.Reply)] = [:]
    func fail(_ key: String, times: Int, with reply: FakeServer.Reply = .json(500, #"{"error":"internal"}"#)) {
        lock.withLock { left[key] = (times, reply) }
    }
    func reply(_ request: URLRequest) -> FakeServer.Reply? {
        let since = request.url?.query()?.contains("since=") == true ? "?since" : ""
        let key = "\(request.httpMethod ?? "") \(request.path)\(since)"
        return lock.withLock {
            guard let (count, reply) = left[key], count > 0 else { return nil }
            left[key] = (count - 1, reply)
            return reply
        }
    }
}

private func emptyCache() -> LibraryCache {
    LibraryCache(directory: URL.temporaryDirectory.appending(path: "SyncTests-\(UUID().uuidString)", directoryHint: .isDirectory))
}

@Suite(.timeLimit(.minutes(1)))
struct SyncTests {
    /// 빠지는 변경이 없다: 서버 시험의 변경 종류마다 앱의 코드로 답을 넣은 목록이 다시 전체를 받은 목록과 같다.
    @Test("서버 시험의 변경마다 /sync의 답을 넣은 목록이 전체를 다시 받은 목록과 같아야 한다")
    func everyServerCaseMatchesFullFetch() async throws {
        let cases = try SyncCase.all()
        #expect(cases.count >= 30)
        for item in cases {
            let server = FixtureServer(item)
            let host = FakeServer.start(server.handle)
            let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
            _ = try await library.refresh()
            server.advance()
            let synced = try await library.refresh()
            #expect(fullFetches(host) == 1, "\(item.name): 전체를 다시 받았다")
            #expect(changeFetches(host) == 1, "\(item.name)")

            let fresh = try await HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 }).refresh()
            let (got, want) = (normalized(synced), normalized(fresh))
            for key in want.keys.sorted() where got[key] != want[key] {
                Issue.record("\(item.name): \(key)가 다르다\n받은 것: \(got[key] ?? [])\n전체: \(want[key] ?? [])")
            }
        }
    }

    @Test("앱이 앞으로 오면 /sync 요청 하나로 다른 기기의 변경을 받고, 떠 있는 화면이 다시 읽어야 한다")
    func foregroundIsOneRequest() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(client: makeClient(host: host), foregroundGap: .zero, outsideWrites: { 0 })
        let photo = try #require(try await library.refresh().photos.first)
        let before = FakeServer.requests(host).count

        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        await library.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while await library.backgroundSyncs == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)

        #expect(FakeServer.requests(host).count - before == 1)
        #expect(changeFetches(host) == 1)
        #expect(try await library.current().photos.first { $0.id == photo.id }?.favorite == !photo.favorite)
    }

    @Test("바뀐 것이 없으면 뒤에서 받아도 떠 있는 화면이 다시 읽지 않아야 한다")
    func unchangedSyncDoesNotReread() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(
            client: makeClient(host: host), changesInterval: .milliseconds(20), quietDelay: .zero, foregroundGap: .zero,
            outsideWrites: { 0 }
        )
        _ = try await library.refresh()
        await library.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while changeFetches(host) < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)
        #expect(changeFetches(host) >= 3)
        #expect(await library.backgroundSyncs == 0)
    }

    @Test("되돌린 뒤 다음 읽기는 목록 전체가 아니라 /sync로 받아야 한다")
    func readAfterUndoUsesSync() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let photo = try #require(try await repository.allPhotos().first)
        let change = try await repository.editPhotos(
            [photo.id: PhotoEdits(favorite: !photo.favorite)], confirmedCount: nil, changeId: PhotoChange.newId()
        )
        _ = try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        _ = try await repository.allPhotos()

        #expect(fullFetches(host) == 1)
        #expect(changeFetches(host) == 1)
    }

    @Test("서버가 full_required로 답하면 같이 온 토큰을 들고 목록 전체를 받아야 한다")
    func fullRequiredFallsBackToFullFetch() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
        _ = try await library.refresh()
        server.serveSync(fullRequired: "history_replaced")
        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        let library2 = try await library.refresh()

        #expect(fullFetches(host) == 2)
        #expect(library2.photos.first?.favorite == server.photos.first?.favorite)
        // 다음 받기는 같이 온 토큰으로 바뀐 것만 묻는다. 토큰을 따로 다시 받지 않는다.
        server.serveSync()
        _ = try await library.refresh()
        #expect(fullFetches(host) == 2)
        #expect(server.syncRequests.filter { $0.url!.query() == nil }.count == 1)
    }

    @Test("too_many_changes로 전체를 받은 뒤의 다음 자동 받기는 syncInterval 뒤이고, 바뀐 것을 받으면 5분 주기로 돌아와야 한다")
    func tooManyChangesBacksOff() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(
            client: makeClient(host: host), syncInterval: .seconds(3600), changesInterval: .milliseconds(20),
            quietDelay: .zero, foregroundGap: .zero, outsideWrites: { 0 }
        )
        _ = try await library.refresh()
        // 컴퓨터로 계속 많이 올리는 중이다. 묻을 때마다 넘친다.
        server.serveSync(fullRequired: "too_many_changes")
        // 앞으로 온 때는 그대로 바로 받는다.
        await library.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while fullFetches(host) < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(fullFetches(host) == 2)
        #expect(changeFetches(host) == 1)

        // 당겨서 새로 고치기도 그대로 바로 받는다. 넘치지 않으면 바뀐 것을 받고 5분 주기로 돌아온다.
        server.serveSync()
        _ = try await library.refresh()
        let resumed = ContinuousClock.now + .seconds(5)
        while changeFetches(host) < 4, ContinuousClock.now < resumed { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)
        #expect(changeFetches(host) >= 4)
    }

    @Test("30분 쉬기 뒤 자동 받기가 바뀐 것을 넣으면 떠 있는 화면이 다시 읽어야 한다")
    func backOffEndNotifiesScreens() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(
            client: makeClient(host: host), syncInterval: .milliseconds(800), changesInterval: .seconds(3600),
            quietDelay: .zero, foregroundGap: .zero, outsideWrites: { 0 }
        )
        _ = try await library.refresh()
        server.serveSync(fullRequired: "too_many_changes")
        await library.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while fullFetches(host) < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        // 앞으로 온 때의 전체 받기가 다 들어가 쉬기 시작할 때까지 둔다.
        try await Task.sleep(for: .milliseconds(200))
        #expect(changeFetches(host) == 1)
        let before = await library.backgroundSyncs
        // 넘침이 끝났고 다른 기기가 바꿨다. 30분(여기서는 800ms) 뒤 자동 받기가 그것을 받는다.
        server.serveSync()
        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        while await library.backgroundSyncs == before, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)
        #expect(changeFetches(host) >= 2)
        #expect(await library.backgroundSyncs > before)
    }

    @Test("디스크의 토큰을 서버가 모르면(400 invalid_token) 세 번을 기다리지 않고 바로 전체를 받아야 한다")
    func invalidTokenFallsBackToFull() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = try await HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 }).refresh()
        let cache = emptyCache()
        #expect(await cache.save(library, syncPoint: SyncPoint(token: "unknown", fullAt: .now)))

        let restarted = HTTPLibrarySync(client: makeClient(host: host), cache: LibraryCache(directory: cache.directory), outsideWrites: { 0 })
        _ = try await restarted.current()
        await restarted.untilSavedSynced()

        #expect(server.syncRequests.contains { $0.url?.query()?.contains("since=unknown") == true })
        #expect(changeFetches(host) == 1)
        #expect(fullFetches(host) == 2)
        // 전체를 받으며 새 토큰을 받아 디스크에 같이 남긴다. 다음은 바뀐 것만 묻는다.
        let saved = try #require(await LibraryCache(directory: cache.directory).syncPoint())
        #expect(saved.token != "unknown")
        _ = try await restarted.refresh()
        #expect(fullFetches(host) == 2)
        #expect(changeFetches(host) == 2)
    }

    @Test("/sync가 없는 옛 서버(404)면 한 번만 묻고 지금처럼 목록 전체를 받아야 한다")
    func oldServerKeepsFullFetch() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
        _ = try await library.refresh()
        _ = try await library.refresh()
        _ = try await library.refresh()
        #expect(fullFetches(host) == 3)
        #expect(FakeServer.requests(host).filter { $0.path == "/sync" }.count == 1)
    }

    @Test("토큰의 답을 읽지 못해도 /sync를 끄지 않고 다음 전체 받기에서 토큰을 다시 물어야 한다")
    func unreadableTokenKeepsSync() async throws {
        let server = try WriteServer()
        server.serveSync()
        let failures = Failures()
        failures.fail("GET /sync", times: 1, with: .json(200, "{}"))
        let host = FakeServer.start { failures.reply($0) ?? server.handle($0) }
        let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
        _ = try await library.refresh()
        _ = try await library.refresh()
        _ = try await library.refresh()
        #expect(fullFetches(host) == 2)
        #expect(changeFetches(host) == 1)
    }

    @Test("새 얼굴의 벡터를 받지 못해도 목록은 바뀐 것만 넣고, 다음 받기가 벡터를 이어 받아야 한다")
    func embeddingFailuresKeepChanges() async throws {
        for failure in [FakeServer.Reply.json(200, "not json"), .json(500, #"{"error":"internal"}"#), .drop(.notConnectedToInternet)] {
            let server = try WriteServer()
            server.serveSync()
            let failures = Failures()
            let host = FakeServer.start { failures.reply($0) ?? server.handle($0) }
            let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
            _ = try await library.refresh()
            let photoId = try #require(server.photos.first?.id)
            server.changeElsewhere { seed in
                seed.library.faces.append(Face(id: "face-sync-new", photoId: photoId, tagId: nil, embedding: [0.1, 0.2]))
            }
            failures.fail("POST /faces/embeddings", times: 10, with: failure)
            for _ in 0..<4 {
                _ = try await library.refresh()
                await library.untilVectorsFilled()
            }
            let waiting = try #require(try await library.comparableFaces().first { $0.id == "face-sync-new" })
            #expect(waiting.hasEmbedding && waiting.embedding == nil)
            #expect(fullFetches(host) == 1, "벡터 때문에 목록 전체를 다시 받았다")

            failures.fail("POST /faces/embeddings", times: 0)
            _ = try await library.refresh()
            await library.untilVectorsFilled()
            #expect(try await library.comparableFaces().first { $0.id == "face-sync-new" }?.embedding == [0.1, 0.2])
            #expect(fullFetches(host) == 1)
        }
    }

    @Test("벡터 라우트가 없는 서버(404)면 지금처럼 벡터가 든 목록 전체를 받아야 한다")
    func missingEmbeddingRouteFallsBackToFull() async throws {
        let server = try WriteServer()
        server.serveSync()
        let failures = Failures()
        failures.fail("POST /faces/embeddings", times: 100, with: .json(404, #"{"error":"route_not_found"}"#))
        let host = FakeServer.start { failures.reply($0) ?? server.handle($0) }
        let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
        _ = try await library.refresh()
        let photoId = try #require(server.photos.first?.id)
        server.changeElsewhere { seed in
            seed.library.faces.append(Face(id: "face-sync-new", photoId: photoId, tagId: nil, embedding: [0.1, 0.2]))
        }
        _ = try await library.refresh()
        await library.untilVectorsFilled()
        #expect(fullFetches(host) == 2)
        #expect(try await library.comparableFaces().first { $0.id == "face-sync-new" }?.embedding == [0.1, 0.2])

        // 이번에 켠 동안은 라우트를 다시 묻지 않고, 새 얼굴이 오면 바로 목록 전체를 받는다.
        server.changeElsewhere { seed in
            seed.library.faces.append(Face(id: "face-sync-new-2", photoId: photoId, tagId: nil, embedding: [0.3, 0.4]))
        }
        _ = try await library.refresh()
        #expect(fullFetches(host) == 3)
        #expect(FakeServer.requests(host).filter { $0.path == "/faces/embeddings" }.count == 1)
    }

    @Test("토큰이 없어 30분을 기다리던 중에 첫 토큰이 생기면 5분 주기로 다시 잡아야 한다")
    func firstTokenReschedules() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = HTTPLibrarySync(
            client: makeClient(host: host), syncInterval: .seconds(3600), changesInterval: .milliseconds(50),
            quietDelay: .zero, foregroundGap: .zero, outsideWrites: { 0 }
        )
        // 켜자마자 앞으로 온 때다. 아직 받은 것이 없어 옛 주기로 잠든다.
        await library.setActive(true)
        _ = try await library.refresh()
        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await library.backgroundSyncs == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)
        #expect(await library.backgroundSyncs >= 1)
        #expect(changeFetches(host) >= 1)
    }

    @Test("하루가 지나면 Wi-Fi에서 한 번 전체를 받고, 데이터 요금이 드는 망이면 미뤄야 한다", arguments: [false, true])
    func dailyFullFetch(isExpensive: Bool) async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let clock = WallClock()
        let library = HTTPLibrarySync(
            client: makeClient(host: host), changesInterval: .milliseconds(20), quietDelay: .zero, foregroundGap: .zero,
            outsideWrites: { 0 }, isExpensiveNetwork: { isExpensive }, wallClock: { clock.value }
        )
        _ = try await library.refresh()
        clock.advance(25 * 60 * 60)
        await library.setActive(true)
        let deadline = ContinuousClock.now + .seconds(5)
        while changeFetches(host) < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        await library.setActive(false)
        #expect(fullFetches(host) == (isExpensive ? 1 : 2))
    }

    @Test("목록과 토큰은 같이 남고, 목록이 그대로면 토큰만 바뀌고, 토큰 없이 두면 지워져야 한다")
    func cacheKeepsTokenWithList() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let library = try await HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 }).refresh()
        let cache = emptyCache()
        let first = SyncPoint(token: "t1", fullAt: Date(timeIntervalSince1970: 1_800_000_000))
        let second = SyncPoint(token: "t2", fullAt: first.fullAt)

        #expect(await cache.save(library, syncPoint: first))
        #expect(await cache.syncPoint() == first)
        #expect(await cache.load() == library)
        #expect(await cache.save(library, syncPoint: second) == false)
        #expect(await cache.syncPoint() == second)

        var changed = library
        changed.photos[0].favorite.toggle()
        #expect(await cache.save(changed, syncPoint: nil))
        #expect(await cache.syncPoint() == nil)
        #expect(await LibraryCache(directory: cache.directory).load() == changed)
    }

    @Test("다시 켜면 디스크의 토큰으로 바뀐 것만 받고, 받은 뒤 목록과 토큰을 같이 남겨야 한다")
    func restartUsesSavedToken() async throws {
        let server = try WriteServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let first = HTTPLibrarySync(client: makeClient(host: host), cache: cache, outsideWrites: { 0 })
        _ = try await first.refresh()
        let saved = try #require(await LibraryCache(directory: cache.directory).syncPoint())

        server.changeElsewhere { seed in seed.library.photos[0].favorite.toggle() }
        let restarted = HTTPLibrarySync(client: makeClient(host: host), cache: LibraryCache(directory: cache.directory), outsideWrites: { 0 })
        _ = try await restarted.current()
        await restarted.untilSavedSynced()

        #expect(fullFetches(host) == 1)
        #expect(server.syncRequests.last?.url?.query()?.contains("since=\(saved.token)") == true)
        let reopened = LibraryCache(directory: cache.directory)
        let after = try #require(await reopened.syncPoint())
        #expect(after.token != saved.token)
        #expect(after.fullAt == saved.fullAt)
        #expect(await reopened.load()?.photos.first?.favorite == server.photos.first?.favorite)
    }
}

/// 메모를 고치는 동안 답을 못 받은 채 앱이 꺼진 뒤, 남은 변경을 다시 보낼 때 서버의 지금 메모와 견준다.
@Suite(.timeLimit(.minutes(1)))
struct PendingAttachmentResendTests {
    private func unsentMemoEdit(_ server: AttachmentServer, host: String) async throws -> (Memo, PhotoChange.ID) {
        let memo = try #require(try SeedServer().library.memos.first { $0.targetKind == .photo })
        let repository = makeRepository(host: host)
        _ = try await repository.memos()
        server.on("PATCH", "/memos/\(memo.id)", .drop(.networkConnectionLost), .drop(.networkConnectionLost), .drop(.networkConnectionLost))
        let changeId = PhotoChange.newId()
        await #expect(throws: (any Error).self) {
            _ = try await repository.editMemo(.update(memo.id, "내가 쓴 글"), unchangedFrom: memo, changeId: changeId)
        }
        #expect(await repository.state().unsent.map(\.changeId) == [changeId.lowercased()])
        return (memo, changeId)
    }

    @Test("다른 기기가 그 메모를 고쳤으면 다시 보내지 않고, 폰에서 쓴 글은 버릴 때까지 남겨야 한다")
    func changedElsewhereIsNotResent() async throws {
        let server = try AttachmentServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let (memo, changeId) = try await unsentMemoEdit(server, host: host)
        server.change { library in
            let index = library.memos.firstIndex { $0.id == memo.id }!
            library.memos[index] = Memo(
                id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "다른 기기의 글",
                updatedAt: memo.updatedAt.addingTimeInterval(3600)
            )
        }
        let writes = server.writeLog.count

        let reopened = makeRepository(host: host)
        try await reopened.dropApplied()
        #expect(await reopened.state().unsent.map(\.changeId) == [changeId.lowercased()])
        await #expect(throws: AttachmentChangedElsewhere.self) { try await reopened.resend(changeId.lowercased()) }
        #expect(server.writeLog.count == writes)
        let kept = await reopened.state().unsent
        #expect(kept.map(\.changeId) == [changeId.lowercased()])
        #expect(kept.first?.writtenText == "내가 쓴 글")
        let message = await MainActor.run { PendingChangesForm.resendFailure(AttachmentChangedElsewhere()) }
        #expect(message == "다른 곳에서 먼저 고쳐서 보내지 않았어요. 쓴 글은 목록에 남겨 뒀어요")

        // 다시 눌러도 덮지 않는다. 지우는 것은 버리기뿐이다.
        await #expect(throws: AttachmentChangedElsewhere.self) { try await reopened.resend(changeId.lowercased()) }
        #expect(server.writeLog.count == writes)

        // 남은 글은 저절로 나가지 않으니 같은 사진의 별을 막지 않는다. 다시 켜도 표시가 남는다.
        let again = makeRepository(host: host)
        #expect(await again.state().unsent.first?.heldBack == true)
        try await favorite(memo.targetId, in: again, server: server)
        #expect(server.writeLog.count == writes + 1)
        #expect(await again.state().unsent.map(\.changeId) == [changeId.lowercased()])
        _ = try await reopened.discard(changeId.lowercased())
        #expect(await reopened.state().unsent.isEmpty)
        #expect(server.writeLog.count == writes + 1)
    }

    @Test("다른 기기가 그 메모를 지웠어도 폰에서 쓴 글은 남기고, 다시 보내도 되살리지 않아야 한다")
    func removedElsewhereKeepsText() async throws {
        let server = try AttachmentServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let (memo, changeId) = try await unsentMemoEdit(server, host: host)
        server.change { library in library.memos.removeAll { $0.id == memo.id } }
        let writes = server.writeLog.count

        let reopened = makeRepository(host: host)
        try await reopened.dropApplied()
        let kept = await reopened.state().unsent
        #expect(kept.map(\.changeId) == [changeId.lowercased()])
        #expect(kept.first?.writtenText == "내가 쓴 글")
        #expect(kept.first?.heldBack == true)
        await #expect(throws: AttachmentRemovedElsewhere.self) { try await reopened.resend(changeId.lowercased()) }
        #expect(server.writeLog.count == writes)
        let message = await MainActor.run { PendingChangesForm.resendFailure(AttachmentRemovedElsewhere()) }
        #expect(message == "다른 곳에서 지워서 보내지 않았어요. 쓴 글은 목록에 남겨 뒀어요")

        // 같은 사진의 다른 쓰기는 막지 않는다. 남은 글은 나가지 않아 지운 메모가 되살아나지 않는다.
        try await favorite(memo.targetId, in: reopened, server: server)
        #expect(server.writeLog.count == writes + 1)
        #expect(server.writeLog.allSatisfy { !$0.path.hasPrefix("/memos") || $0.httpMethod == "PATCH" })
        #expect(await reopened.state().unsent.map(\.changeId) == [changeId.lowercased()])
    }

    /// 지운 메모 고치기에 글이 없으면(지우기 변경과 같은 모양) 전처럼 들어간 것으로 본다.
    @Test("지운 메모를 고치는 변경도 글이 없으면 들어간 것으로 본다")
    func removedWithoutTextIsApplied() async throws {
        let server = try AttachmentServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let library = try await makeRepository(host: host).library.refresh()
        let gone = PendingChange(
            changeId: "c", method: .post, path: "/memos/memo-gone/remove", body: Data(#"{"change_id":"c"}"#.utf8),
            photoIds: ["p"], savedAt: .now
        )
        #expect(gone.isApplied(in: library))
        let written = PendingChange(
            changeId: "d", method: .patch, path: "/memos/memo-gone", body: Data(#"{"change_id":"d","body":"글"}"#.utf8),
            photoIds: ["p"], savedAt: .now
        )
        #expect(!written.isApplied(in: library))
        #expect(written.lostTarget(in: library))
    }

    private func favorite(_ photoId: Photo.ID, in repository: HTTPPhotoRepository, server: AttachmentServer) async throws {
        server.on("PATCH", "/photos", .json(200, #"{"change_id":"\#(PhotoChange.newId())","changed_count":1,"photos":[]}"#))
        _ = try await repository.editPhotos([photoId: PhotoEdits(favorite: true)], confirmedCount: nil, changeId: PhotoChange.newId())
    }

    @Test("change_id가 겹쳐 새 id로 바꿔 남길 때도 본 메모를 같이 남겨야 한다")
    func renamedKeepsSeenValue() throws {
        let memo = Memo(id: "memo-1", targetKind: .photo, targetId: "photo-02", body: "처음 글", updatedAt: .init(timeIntervalSince1970: 1_800_000_000))
        let change = PendingChange(
            changeId: "change-1", method: .patch, path: "/memos/memo-1", body: Data(#"{"change_id":"change-1","body":"새 글"}"#.utf8),
            photoIds: ["photo-02"], savedAt: .now, unchangedFrom: .memo(memo)
        )
        #expect(try change.renamed("change-2").unchangedFrom == .memo(memo))
    }

    @Test("그 메모가 그대로면 같은 id로 다시 보내야 한다")
    func unchangedIsResent() async throws {
        let server = try AttachmentServer()
        server.serveSync()
        let host = FakeServer.start(server.handle)
        let (memo, changeId) = try await unsentMemoEdit(server, host: host)
        let mine = Memo(id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "내가 쓴 글", updatedAt: .now)
        server.on("PATCH", "/memos/\(memo.id)", .json(200, String(decoding: try JSONSerialization.data(withJSONObject: [
            "change_id": changeId.lowercased(), "changed_count": 1,
            "memos": try JSONSerialization.jsonObject(with: APIClient.encoder.encode([mine])),
        ] as [String: Any]), as: UTF8.self)))
        let writes = server.writeLog.count

        let reopened = makeRepository(host: host)
        try await reopened.resend(changeId.lowercased())
        #expect(server.writeLog.count == writes + 1)
        #expect(server.writeLog.last?.json["change_id"] as? String == changeId.lowercased())
        #expect(await reopened.state().unsent.isEmpty)
    }
}
private final class SyncBundleToken {}
