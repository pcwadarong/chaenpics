import Foundation
import Testing
@testable import Chaenpics

/// 켤 때 폰에 받아 둔 목록을 먼저 보이고 뒤에서 서버와 맞추기, 받는 중의 쓰기가 받기를 기다리지 않기(docs/CACHING.md 9절 "PR 3, 4에서 정한 것").
/// 디스크의 옛 값을 본 채 한 쓰기가 다른 기기의 변경을 덮지 않는지를 막는 장치마다 하나씩 본다.

private func emptyCache() -> LibraryCache {
    LibraryCache(directory: URL.temporaryDirectory.appending(path: "SavedFirstTests-\(UUID().uuidString)", directoryHint: .isDirectory))
}

private func favoriteOn(_ id: Photo.ID) -> [Photo.ID: PhotoEdits] { [id: PhotoEdits(favorite: true)] }

/// 목록 전체 받기의 마지막 목록(`/folders` 첫 장). 받기 하나가 여기서 멈추면 앞의 11개 목록은 이미 받은 것이다.
private func isLastList(_ request: URLRequest) -> Bool {
    request.httpMethod == "GET" && request.path == "/folders" && request.url!.query() == nil
}

/// 받기 하나의 마지막 요청. 전체 받기면 `/folders` 첫 장, 바뀐 것 받기면 `GET /sync?since=`다.
private func isLastOfLoad(_ request: URLRequest) -> Bool {
    isLastList(request) || (request.path == "/sync" && request.url!.query()?.contains("since=") == true)
}

/// 디스크에 목록을 남긴 뒤 `elsewhere`(앱을 닫은 동안 다른 기기가 하는 일)를 하고, 같은 디스크로 다시 켠다.
/// 다시 켠 저장소의 받기는 `gate`가 열 때까지 마지막 목록에서 멈춘다. 답은 문을 연 때의 서버 값이다.
private struct Restarted {
    let server: WriteServer
    let host: String
    let gate: Gate
    let repository: HTTPPhotoRepository
    /// 다시 켜기 전에 받은 수.
    private let warmFetches: Int

    /// `syncs`면 서버가 `/sync`를 받는다. 다시 켠 저장소는 디스크의 토큰으로 바뀐 것만 받는다.
    init(
        syncs: Bool = false,
        prepare: @Sendable (HTTPPhotoRepository, WriteServer) async throws -> Void = { _, _ in },
        elsewhere: @Sendable (String, WriteServer) async throws -> Void = { _, _ in }
    ) async throws {
        let server = try WriteServer()
        if syncs { server.serveSync() }
        let gate = Gate()
        let isGated = HitCount()
        let host = FakeServer.start { request in
            guard isGated.value > 0, isLastOfLoad(request) else { return server.handle(request) }
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let cache = emptyCache()
        let first = makeRepository(host: host, cache: cache)
        _ = try await first.allPhotos()
        try await prepare(first, server)
        try await elsewhere(host, server)
        isGated.add()
        warmFetches = FakeServer.requests(host).filter(isLastOfLoad).count
        self.server = server
        self.host = host
        self.gate = gate
        repository = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
    }

    /// 다시 켠 뒤 받은 수. 전체 받기와 바뀐 것 받기를 같이 센다.
    var fullFetches: Int { FakeServer.requests(host).filter(isLastOfLoad).count - warmFetches }
}

/// 캐시를 두지 않는 다른 기기의 쓰기.
private func otherDevice(_ host: String, _ edits: [Photo.ID: PhotoEdits]) async throws {
    _ = try await makeRepository(host: host).editPhotos(edits, confirmedCount: nil, changeId: PhotoChange.newId())
}

@Suite(.timeLimit(.minutes(1)))
struct SavedFirstTests {
    @Test("켤 때 서버의 답을 기다리지 않고 디스크의 목록을 보이고, 뒤에서 받은 값이 다르면 떠 있는 화면이 알림 없이 다시 읽어야 한다", arguments: [false, true])
    @MainActor
    func savedListShowsFirstAndScreensRereadQuietly(syncs: Bool) async throws {
        let restarted = try await Restarted(syncs: syncs, elsewhere: { host, _ in try await otherDevice(host, favoriteOn("photo-03")) })
        let repository = restarted.repository
        let model = ServerStatusModel(connection: repository)

        // 받기가 마지막 목록에서 멈춰 있는 동안에도 디스크의 값이 온다.
        #expect(try await repository.allPhotos().first { $0.id == "photo-03" }?.favorite == false)
        await restarted.gate.waitForCalls(1)
        #expect(try await repository.folders().isEmpty == false)
        #expect(await repository.library.backgroundSyncs == 0)

        await restarted.gate.open(1)
        await repository.library.untilSavedSynced()
        #expect(await repository.library.backgroundSyncs == 1)
        #expect(try await repository.allPhotos().first { $0.id == "photo-03" }?.favorite == true)
        // 디스크의 값과 서버가 달라 쓰기를 막아 두었지만, 화면 아래 알림 없이 바로 모두 다시 읽고 연다.
        #expect(await repository.state().mustReread)
        await model.refresh()
        #expect(model.state.mustReread == false)
        #expect(model.reloads == 1)
        #expect(await repository.state().mustReread == false)
        _ = try await repository.editPhotos(favoriteOn("photo-04"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(restarted.server.photos.first { $0.id == "photo-04" }?.favorite == true)
        #expect(restarted.fullFetches == 1)
    }

    @Test("뒤에서 받은 값이 디스크와 같으면 화면이 다시 읽지 않고 쓰기도 막지 않아야 한다", arguments: [false, true])
    @MainActor
    func sameValueNeedsNoReread(syncs: Bool) async throws {
        let restarted = try await Restarted(syncs: syncs)
        let repository = restarted.repository
        let model = ServerStatusModel(connection: repository)
        _ = try await repository.allPhotos()
        await restarted.gate.open(1)
        await repository.library.untilSavedSynced()

        await model.refresh()
        #expect(await repository.library.backgroundSyncs == 0)
        #expect(model.reloads == 0)
        #expect(await repository.state().mustReread == false)
    }

    @Test("이 앱의 쓰기만 끼었으면 켠 뒤 받은 값의 revision이 달라도 쓰기를 막지 않아야 한다", arguments: [false, true])
    func ownWriteOnlyDoesNotBlock(syncs: Bool) async throws {
        let restarted = try await Restarted(syncs: syncs, prepare: { first, _ in
            _ = try await first.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        })
        let repository = restarted.repository
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == true)
        await restarted.gate.open(1)
        await repository.library.untilSavedSynced()

        #expect(await repository.state().mustReread == false)
        _ = try await repository.editPhotos(favoriteOn("photo-04"), confirmedCount: nil, changeId: PhotoChange.newId())
    }

    /// `confirmCurrent`: 디스크의 값을 본 채 누른 쓰기는 뒤의 받기를 기다렸다가, 그사이 다른 기기가 바꿨으면 보내지 않는다.
    /// 그 받기가 끝나자마자 화면이 조용히 다시 읽어 막기를 풀어도(`rereadsQuietly`), 기다리던 쓰기는 막힌다.
    @Test("디스크의 값을 본 채 누른 쓰기는 뒤의 받기를 기다리고, 그사이 서버가 바뀌었으면 보내지 않아야 한다", arguments: [false, true])
    func writeOnSavedValueWaitsAndIsBlocked(syncs: Bool) async throws {
        let restarted = try await Restarted(syncs: syncs, elsewhere: { host, _ in try await otherDevice(host, favoriteOn("photo-03")) })
        let repository = restarted.repository
        _ = try await repository.allPhotos()
        await restarted.gate.waitForCalls(1)
        let writes = restarted.server.writeLog.count

        let write = Task {
            _ = try await repository.editPhotos(favoriteOn("photo-04"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(restarted.server.writeLog.count == writes, "받기가 끝나기 전에 보냈다")

        await restarted.gate.open(1)
        await repository.library.untilSavedSynced()
        await repository.acknowledgeReread()
        await #expect(throws: LibraryOutdated(rereadsQuietly: true)) { try await write.value }
        #expect(restarted.server.writeLog.count == writes)
        #expect(restarted.server.photos.first { $0.id == "photo-04" }?.favorite == false)
    }

    /// `PhotoEditor.check`: 다른 기기가 다른 폴더로 옮긴 사진을 디스크의 옛 폴더 화면에서 골라 지우거나 옮기면 보내지 않는다.
    @Test("다른 기기가 다른 폴더로 옮긴 사진을 디스크의 옛 화면에서 골라 지우거나 옮기면 막아야 한다", arguments: [true, false], [false, true])
    @MainActor
    func photoMovedElsewhereIsNotTrashedOrMoved(isTrash: Bool, syncs: Bool) async throws {
        let seed = try SeedServer()
        let photo = try #require(seed.library.photos.first { $0.id == "photo-05" })
        let others = seed.library.folders.filter { $0.id != photo.folderId }
        let (elsewhere, target) = (others[0], others[1])
        let restarted = try await Restarted(syncs: syncs, elsewhere: { _, server in
            server.changeElsewhere { seed in
                let index = seed.library.photos.firstIndex { $0.id == photo.id }!
                seed.library.photos[index].folderId = elsewhere.id
            }
        })
        let repository = restarted.repository
        let editor = PhotoEditor(repository: repository)
        let shown = try #require(try await repository.allPhotos().first { $0.id == photo.id })
        #expect(shown.folderId == photo.folderId, "디스크의 값은 옮기기 전이다")

        let batch = BatchTarget(action: isTrash ? .trash : .move(to: target), photos: [shown])
        await #expect(throws: BatchTargetChangedError.self) { try await editor.check(batch) }
        await restarted.gate.open(1)
    }

    /// BatchSender(PR 229): 켠 직후 디스크의 화면에서 누른 옮기기는 차례가 오면 서버에 다시 물어 다르면 보내지 않고,
    /// 고른 사진은 그대로여도 그사이 서버가 바뀌었으면 `confirmCurrent`가 막아 알림의 실패로 남는다.
    @Test("켠 직후 디스크의 화면에서 누른 옮기기는, 그 사진이나 서버가 바뀌었으면 보내지 않고 실패로 알려야 한다", arguments: [false, true])
    @MainActor
    func queuedMoveFromSavedScreenIsNotSent(syncs: Bool) async throws {
        let seed = try SeedServer()
        let moved = try #require(seed.library.photos.first { $0.id == "photo-05" })
        let kept = try #require(seed.library.photos.first { $0.id == "photo-04" })
        let target = try #require(seed.library.folders.first { $0.id != moved.folderId && $0.id != kept.folderId })
        let elsewhere = try #require(seed.library.folders.first { ![moved.folderId, kept.folderId, target.id].contains($0.id) })
        let restarted = try await Restarted(syncs: syncs, elsewhere: { _, server in
            server.changeElsewhere { seed in
                let index = seed.library.photos.firstIndex { $0.id == moved.id }!
                seed.library.photos[index].folderId = elsewhere.id
            }
        })
        let repository = restarted.repository
        let editor = PhotoEditor(repository: repository)
        let photos = try await repository.allPhotos()
        let writes = restarted.server.writeLog.count

        // 하나는 그 사진이 옮겨졌고(check), 하나는 그 사진은 그대로지만 다른 사진이 바뀌었다(confirmCurrent).
        for photo in [moved, kept] {
            let shown = try #require(photos.first { $0.id == photo.id })
            editor.batchSender.send(BatchForm(target: BatchTarget(action: .move(to: target), photos: [shown]), editor: editor))
        }
        await restarted.gate.waitForCalls(1)
        // 두 번째 옮기기가 `confirmCurrent`에서 맞추는 받기를 기다릴 때 연다. `/sync`는 켜자마자 문에 닿아,
        // 기다리지 않고 열면 그 옮기기가 오기 전에 받기가 끝나 조용히 다시 읽는 틈(`rereadsQuietly`)에 들어간다.
        while await repository.library.joined < 1 { try await Task.sleep(for: .milliseconds(1)) }
        await restarted.gate.open(1)
        await editor.batchSender.untilIdle()

        #expect(editor.batchSender.failures.count == 2)
        #expect(restarted.server.writeLog.count == writes)
        #expect(restarted.server.photos.first { $0.id == moved.id }?.folderId == elsewhere.id)
        #expect(restarted.server.photos.first { $0.id == kept.id }?.folderId == kept.folderId)
    }

    /// 남은 변경 다시 보내기: 답을 못 받은 변경이 서버에 들어갔는지는 디스크가 아니라 서버의 값으로 정한다.
    /// 디스크는 답을 못 받아 바뀌기 전 값이라, 디스크로 정하면 들어간 변경을 남겨 두고 사용자에게 또 보내라고 한다.
    @Test("켠 직후 남은 변경이 들어갔는지는 디스크가 아니라 서버의 값으로 정하고, 다시 보내도 두 번 바꾸지 않아야 한다", arguments: [false, true])
    func pendingChangeIsSettledByTheServer(syncs: Bool) async throws {
        let changeId = PhotoChange.newId()
        let restarted = try await Restarted(syncs: syncs, prepare: { first, server in
            server.setMode { _, _ in .saveThenDrop }
            await #expect(throws: APIError.self) {
                try await first.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: changeId)
            }
        }, elsewhere: { _, server in server.setMode { _, _ in .normal } })
        let repository = restarted.repository
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == false, "디스크에는 답을 못 받은 변경이 없다")
        #expect(await repository.state().unsent.map(\.changeId) == [changeId.lowercased()])

        async let dropped: Void = repository.dropApplied()
        await restarted.gate.waitForCalls(1)
        await restarted.gate.open(1)
        try await dropped
        #expect(await repository.state().unsent.isEmpty)
        #expect(restarted.server.appliedCount == 1)
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == true)
    }

    @Test("로그인이 풀린 것을 이미 알면 디스크의 목록을 보이지 않고 서버의 답을 기다려야 한다")
    func knownExpiredLoginDoesNotShowSavedList() async throws {
        let server = try WriteServer()
        let refusing = HitCount()
        let host = FakeServer.start { request in
            refusing.value > 0 ? .json(401, #"{"error":"unauthorized"}"#) : server.handle(request)
        }
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()
        refusing.add()

        let expired = HTTPLibrarySync(
            client: makeClient(host: host), cache: LibraryCache(directory: cache.directory), outsideWrites: { 0 },
            showsSavedFirst: { false }
        )
        await #expect(throws: APIError.server(status: 401, code: "unauthorized")) { try await expired.current() }
        #expect(await expired.lastReceived() == nil)
    }

    @Test("로그아웃하거나 로그인이 풀리면 메모리의 목록을 버리고, 다시 로그인하면 디스크의 값을 먼저 보이고 맞춰야 한다")
    func endSessionDropsTheListInMemory() async throws {
        let restarted = try await Restarted()
        let repository = restarted.repository
        _ = try await repository.allPhotos()
        await restarted.gate.open(1)
        await repository.library.untilSavedSynced()
        #expect(await repository.library.lastReceived() != nil)

        await repository.endSession()
        #expect(await repository.library.lastReceived() == nil)
        _ = try await repository.allPhotos()
        await restarted.gate.waitForCalls(2)
        #expect(await repository.library.lastReceived() != nil, "다시 로그인하면 디스크의 값을 먼저 보인다")
        await restarted.gate.open(2)
        await repository.library.untilSavedSynced()
        #expect(restarted.fullFetches == 2)
    }

    @Test("다른 서버 주소로 켜면 앞 서버의 목록을 보이지 않아야 한다")
    func anotherServerDoesNotShowSavedList() async throws {
        let server = try WriteServer()
        let cache = emptyCache()
        _ = try await makeRepository(host: FakeServer.start(server.handle), cache: cache).allPhotos()

        let down = FakeServer.start { _ in .drop(.cannotConnectToHost) }
        let other = makeRepository(host: down, cache: LibraryCache(directory: cache.directory))
        await #expect(throws: APIError.unreachable(.cannotConnectToHost)) { try await other.allPhotos() }
    }

    @Test("받아 둔 받은 편지함 id가 있으면 서버의 답을 기다리지 않고 주고, 서버에는 뒤에서 물어 새 id를 적어 둬야 한다")
    func savedInboxIdDoesNotWait() async throws {
        let server = try WriteServer()
        let gate = Gate()
        let isGated = HitCount()
        let host = FakeServer.start { request in
            guard request.path == "/folders/inbox" else { return server.handle(request) }
            let id = isGated.value > 0 ? "folder-inbox-new" : "folder-inbox"
            return .later {
                if isGated.value > 0 { _ = await gate.enter() }
                return .json(200, #"{"id":"\#(id)"}"#)
            }
        }
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).inboxFolderId()
        isGated.add()
        let repository = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))

        #expect(try await repository.inboxFolderId() == "folder-inbox")
        await gate.waitForCalls(1)
        await gate.open(1)
        while await cache.inboxFolderId() != "folder-inbox-new" { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("토큰에 적힌 만료가 지났거나 토큰이 없으면 로그인이 풀린 것으로 알아야 한다")
    func tokenExpiryIsRead() {
        func token(exp: TimeInterval) -> String {
            let json = Data(#"{"c":"app","exp":\#(Int(exp))}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "\(json).signature"
        }
        let now = Date.now.timeIntervalSince1970
        #expect(SessionLogin(store: MemoryTokenStore(token(exp: now - 60))).isKnownExpired)
        #expect(SessionLogin(store: MemoryTokenStore(token(exp: now + 3600))).isKnownExpired == false)
        #expect(SessionLogin(store: MemoryTokenStore()).isKnownExpired)
        // 모양을 모르는 토큰은 서버가 정한다.
        #expect(SessionLogin(store: MemoryTokenStore("not-a-token")).isKnownExpired == false)
    }
}

/// 받는 중의 쓰기(docs/CACHING.md 5-1 원칙 6).
@Suite(.timeLimit(.minutes(1)))
struct WriteDuringFetchTests {
    @Test("받는 중에 쓰면 그 받기를 버리고 쓰기를 먼저 보내고, 버린 받기의 값은 넣지 않고 다시 받아야 한다")
    func writeAbandonsTheFetch() async throws {
        let server = try WriteServer()
        let gate = Gate()
        // 문을 연 때가 아니라 요청이 온 때의 값으로 답한다. 버린 받기의 답은 쓰기 전의 값이다.
        let host = FakeServer.start { request in
            guard isLastList(request) else { return server.handle(request) }
            let reply = server.handle(request)
            return .later {
                _ = await gate.enter()
                return reply
            }
        }
        let repository = makeRepository(host: host)

        async let read = repository.allPhotos()
        await gate.waitForCalls(1)
        _ = try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true, "받기가 끝나기 전에 쓰기가 들어갔다")
        #expect(await repository.library.abandonedLoads == 1)

        await gate.open(1)
        await gate.waitForCalls(2)
        await gate.open(2)
        #expect(try await read.first { $0.id == "photo-02" }?.favorite == true)
        #expect(try await repository.allPhotos().first { $0.id == "photo-02" }?.favorite == true)
    }

    @Test("쓰기가 잇달아 와도 받기를 두 번까지만 버리고, 세 번째 쓰기는 받기가 끝나기를 기다려야 한다")
    func writesInARowDoNotStarveTheFetch() async throws {
        let server = try WriteServer()
        let gate = Gate()
        let host = FakeServer.start { request in
            guard isLastList(request) else { return server.handle(request) }
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let library = HTTPLibrarySync(client: makeClient(host: host), outsideWrites: { 0 })
        let written = HitCount()

        async let read = library.refresh()
        for call in 1...HTTPLibrarySync.maxAbandons {
            await gate.waitForCalls(call)
            _ = try await library.whileWriting { written.add() }
        }
        let last = HTTPLibrarySync.maxAbandons + 1
        await gate.waitForCalls(last)
        async let write: Void = library.whileWriting { written.add() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(written.value == HTTPLibrarySync.maxAbandons, "받기를 또 버렸다")
        #expect(await library.abandonedLoads == HTTPLibrarySync.maxAbandons)

        await gate.open(last)
        _ = try await read
        try await write
        #expect(written.value == last)
        for call in 1..<last { await gate.open(call) }
    }
}

private func memoReply(_ memo: Memo) -> FakeServer.Reply {
    let memos = try! JSONSerialization.jsonObject(with: APIClient.encoder.encode([memo]))
    let body: [String: Any] = ["change_id": PhotoChange.newId(), "changed_count": 1, "memos": memos]
    return .json(200, String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self))
}

/// 디스크에 목록을 남기고, 다른 기기가 `elsewhere`를 한 뒤 다시 켠다. 다시 켠 받기는 `gate`가 열 때까지 마지막 목록에서 멈춘다.
@MainActor
private struct RestartedSheets {
    let server: AttachmentServer
    let host: String
    let gate = Gate()
    let repository: HTTPPhotoRepository
    let editor: PhotoEditor

    init(syncs: Bool = false, elsewhere: (AttachmentServer) -> Void) async throws {
        let server = try AttachmentServer()
        if syncs { server.serveSync() }
        let gate = self.gate
        let isGated = HitCount()
        let host = FakeServer.start { request in
            guard isGated.value > 0, isLastOfLoad(request) else { return server.handle(request) }
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let cache = emptyCache()
        _ = try await makeRepository(host: host, cache: cache).allPhotos()
        elsewhere(server)
        isGated.add()
        self.server = server
        self.host = host
        repository = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        editor = PhotoEditor(repository: repository)
    }

    /// 다시 켠 받기를 끝내고, 화면이 알림 없이 다시 읽은 것처럼 한다(`ServerStatusModel.refresh`).
    func finishSync() async {
        await gate.waitForCalls(1)
        await gate.open(1)
        await repository.library.untilSavedSynced()
        await repository.acknowledgeReread()
    }

    /// 받아 둔 목록으로 연 시트. 켠 뒤 첫 읽기라 디스크의 값이고, 맞추는 받기를 뒤에서 시작한다.
    func memoForm(_ memo: Memo) async throws -> AttachmentForm<MemoDraft> {
        let memos = try await repository.memos().filter { $0.owner == memo.owner }
        let shown = try #require(memos.first { $0.id == memo.id })
        return AttachmentForm(shown, of: memo.owner, among: memos)
    }

    /// `beforeSending`은 시트가 저장을 누른 뒤, 편집기에 넘기기 전에 한다.
    func saveMemo(
        _ form: AttachmentForm<MemoDraft>, of owner: AttachmentOwner, beforeSending: @escaping () async -> Void = {}
    ) async -> Bool {
        await form.save { [editor] edit, seen, changeId in
            await beforeSending()
            return try await editor.saveMemo(edit, of: owner, unchangedFrom: seen, changeId: changeId)
        }
    }

    /// 다른 기기의 글로 바꾼다.
    static func rewrite(_ memo: Memo, in server: AttachmentServer) {
        server.change { library in
            let index = library.memos.firstIndex { $0.id == memo.id }!
            library.memos[index] = Memo(
                id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "다른 기기의 글",
                updatedAt: memo.updatedAt.addingTimeInterval(3600)
            )
        }
    }
}

/// 켤 때 받아 둔 목록으로 연 메모와 링크 시트. 화면이 알림 없이 다시 읽어도, 시트를 연 뒤 대상이 바뀌었으면 덮지 않는다.
@Suite(.timeLimit(.minutes(1)))
@MainActor
struct SavedSheetTests {
    private let seed: MockLibrary
    private let memo: Memo
    private let link: PhotoLink

    init() throws {
        seed = try SeedServer().library
        memo = try #require(seed.memos.first { $0.targetKind == .photo })
        link = try #require(seed.links.first)
    }

    private func other(than photoId: Photo.ID) throws -> Photo.ID {
        try #require(seed.photos.first { $0.id != photoId && !$0.favorite }?.id)
    }

    @Test("받아 둔 목록으로 연 메모를 다른 기기가 고쳤으면, 조용히 다시 읽은 뒤에도 저장하지 않고 쓴 글을 남겨야 한다", arguments: [false, true])
    func changedMemoIsNotOverwritten(syncs: Bool) async throws {
        let memo = self.memo
        let restarted = try await RestartedSheets(syncs: syncs) { RestartedSheets.rewrite(memo, in: $0) }
        let form = try await restarted.memoForm(memo)
        #expect(form.draft.text == memo.body, "시트는 받아 둔 글로 열린다")
        form.draft.text = "내가 쓴 글"
        await restarted.finishSync()

        #expect(await restarted.saveMemo(form, of: memo.owner) == false)
        #expect(form.draft.text == "내가 쓴 글")
        #expect(form.errorMessage == "다른 곳에서 고친 메모예요. 다시 저장하면 쓴 글로 바꿔요")
        #expect(restarted.server.writeLog.isEmpty)

        // 알린 뒤 다시 누르면 쓴 글로 바꾼다.
        let mine = Memo(id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "내가 쓴 글", updatedAt: .now)
        restarted.server.on("PATCH", "/memos/\(memo.id)", memoReply(mine))
        #expect(await restarted.saveMemo(form, of: memo.owner))
        #expect(restarted.server.writeLog.map(\.path) == ["/memos/\(memo.id)"])
    }

    @Test("받아 둔 목록으로 연 링크를 다른 기기가 고쳤으면, 조용히 다시 읽은 뒤에도 저장하지 않고 쓴 주소를 남겨야 한다", arguments: [false, true])
    func changedLinkIsNotOverwritten(syncs: Bool) async throws {
        let link = self.link
        let restarted = try await RestartedSheets(syncs: syncs) { server in
            server.change { library in
                let index = library.links.firstIndex { $0.id == link.id }!
                library.links[index] = PhotoLink(id: link.id, photoId: link.photoId, url: link.url, label: "다른 기기의 라벨", app: link.app)
            }
        }
        let links = try await restarted.repository.links().filter { $0.owner == link.owner }
        let shown = try #require(links.first { $0.id == link.id })
        #expect(shown.label == link.label, "시트는 받아 둔 링크로 열린다")
        let form = AttachmentForm<LinkDraft>(shown, of: link.owner, among: links)
        form.draft.label = "내 라벨"
        await restarted.finishSync()

        let saved = await form.save { [editor = restarted.editor] in try await editor.saveLink($0, of: link.owner, unchangedFrom: $1, changeId: $2) }
        #expect(saved == false)
        #expect(form.draft.label == "내 라벨")
        #expect(form.errorMessage == "다른 곳에서 고친 링크예요. 다시 저장하면 쓴 글로 바꿔요")
        #expect(restarted.server.writeLog.isEmpty)
    }

    @Test("앞 쓰기가 첫 받기를 기다리는 동안 저장한 메모는, 받기가 끝나 그 메모가 바뀌었으면 줄 안에서 막혀야 한다")
    func memoQueuedBehindAWriteIsCheckedInTheQueue() async throws {
        let memo = self.memo
        let otherId = try other(than: memo.targetId)
        let restarted = try await RestartedSheets { RestartedSheets.rewrite(memo, in: $0) }
        let form = try await restarted.memoForm(memo)
        form.draft.text = "내가 쓴 글"

        // 앞 쓰기는 디스크의 값을 본 쓰기라 첫 받기를 기다린다(`confirmCurrent`). 메모는 그 뒤에 줄을 선다.
        let earlier = Task { [repository = restarted.repository] in
            try await repository.editPhotos(favoriteOn(otherId), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        try await Task.sleep(for: .milliseconds(100))
        let saving = Task { await restarted.saveMemo(form, of: memo.owner) }
        try await Task.sleep(for: .milliseconds(100))
        await restarted.gate.waitForCalls(1)
        await restarted.gate.open(1)

        await #expect(throws: LibraryOutdated(rereadsQuietly: true)) { try await earlier.value }
        #expect(await saving.value == false)
        #expect(form.draft.text == "내가 쓴 글")
        #expect(form.errorMessage == "다른 곳에서 고친 메모예요. 다시 저장하면 쓴 글로 바꿔요")
        #expect(restarted.server.writeLog.isEmpty)
        #expect(try pendingStore(host: restarted.host).all().isEmpty, "보내지 않은 변경을 남기지 않는다")
    }

    @Test("저장을 누른 직후, 보내기 전에 첫 받기가 끝나 메모가 바뀌었으면 보내기 직전에 막혀야 한다")
    func memoChangedRightBeforeSendingIsBlocked() async throws {
        let memo = self.memo
        let restarted = try await RestartedSheets { RestartedSheets.rewrite(memo, in: $0) }
        let form = try await restarted.memoForm(memo)
        form.draft.text = "내가 쓴 글"

        let saved = await restarted.saveMemo(form, of: memo.owner) {
            await restarted.gate.waitForCalls(1)
            await restarted.gate.open(1)
            await restarted.repository.library.untilSavedSynced()
        }
        #expect(saved == false)
        #expect(form.errorMessage == "다른 곳에서 고친 메모예요. 다시 저장하면 쓴 글로 바꿔요")
        #expect(restarted.server.writeLog.isEmpty)
    }

    @Test("켠 직후 받는 중에 저장해 한 번 더 보내는 메모도, 받은 값에서 그 메모가 바뀌었으면 막혀야 한다")
    func memoResentAfterTheFirstFetchIsChecked() async throws {
        let memo = self.memo
        let restarted = try await RestartedSheets { RestartedSheets.rewrite(memo, in: $0) }
        let form = try await restarted.memoForm(memo)
        form.draft.text = "내가 쓴 글"

        // 저장이 첫 받기를 기다리게 한 뒤 연다. 받기가 다른 값을 받아 `LibraryOutdated`로 멈추고, 폼이 한 번 더 보낸다.
        let saving = Task { await restarted.saveMemo(form, of: memo.owner) }
        try await Task.sleep(for: .milliseconds(100))
        await restarted.gate.waitForCalls(1)
        await restarted.gate.open(1)
        #expect(await saving.value == false)
        #expect(form.errorMessage == "다른 곳에서 고친 메모예요. 다시 저장하면 쓴 글로 바꿔요")
        #expect(restarted.server.writeLog.isEmpty)
    }

    @Test("조용히 다시 읽은 뒤 막힌 쓰기는 뜨지 않는 '새로 불러오기'를 누르라고 하지 않아야 한다")
    func quietOutdatedDoesNotPointAtAMissingButton() {
        #expect(ConfirmedSave.reason(for: LibraryOutdated(rereadsQuietly: true)) == ConfirmedSave.quietlyOutdatedMessage)
        #expect(!ConfirmedSave.quietlyOutdatedMessage.contains("새로 불러오기"))
        #expect(ConfirmedSave.reason(for: LibraryOutdated()) == ConfirmedSave.outdatedMessage)
    }

    @Test("다른 사진만 바뀌었으면, 조용히 다시 읽은 뒤 받아 둔 목록으로 연 메모를 그대로 저장해야 한다")
    func memoIsSavedWhenOnlyAnotherPhotoChanged() async throws {
        let memo = self.memo
        let otherId = try other(than: memo.targetId)
        let restarted = try await RestartedSheets { server in
            server.change { library in
                let index = library.photos.firstIndex { $0.id == otherId }!
                library.photos[index].favorite = true
            }
        }
        let form = try await restarted.memoForm(memo)
        form.draft.text = "내가 쓴 글"
        await restarted.finishSync()
        #expect(try await restarted.repository.allPhotos().first { $0.id == otherId }?.favorite == true, "다시 읽어 다른 사진은 새 값이다")

        let mine = Memo(id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "내가 쓴 글", updatedAt: .now)
        restarted.server.on("PATCH", "/memos/\(memo.id)", memoReply(mine))
        #expect(await restarted.saveMemo(form, of: memo.owner))
        #expect(restarted.server.writeLog.map(\.path) == ["/memos/\(memo.id)"])
    }

    @Test("켠 직후 받는 중에 저장한 메모는, 받은 값에서 그 메모가 그대로면 막지 않고 저장해야 한다")
    func unchangedMemoSavedDuringTheFirstFetchIsSent() async throws {
        let memo = self.memo
        let otherId = try other(than: memo.targetId)
        let restarted = try await RestartedSheets { server in
            server.change { library in
                let index = library.photos.firstIndex { $0.id == otherId }!
                library.photos[index].favorite = true
            }
        }
        let form = try await restarted.memoForm(memo)
        form.draft.text = "내가 쓴 글"
        let mine = Memo(id: memo.id, targetKind: memo.targetKind, targetId: memo.targetId, body: "내가 쓴 글", updatedAt: .now)
        restarted.server.on("PATCH", "/memos/\(memo.id)", memoReply(mine))

        let saving = Task { await restarted.saveMemo(form, of: memo.owner) }
        await restarted.gate.waitForCalls(1)
        await restarted.gate.open(1)
        #expect(await saving.value)
        #expect(form.errorMessage == nil)
        #expect(restarted.server.writeLog.map(\.path) == ["/memos/\(memo.id)"])
    }
}
