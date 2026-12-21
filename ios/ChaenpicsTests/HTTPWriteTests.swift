import Foundation
import Testing
@testable import Chaenpics

/// 사진 수정과 휴지통을 기억하는 가짜 서버. 끝난 `change_id`가 다시 오면 api/README "응답을 못 받았을 때"대로 답한다.
final class WriteServer: @unchecked Sendable {
    /// 쓰기 요청 하나를 어떻게 다룰지. 시험마다 정한다.
    enum Mode: Sendable {
        case normal
        /// 저장한 뒤 답을 보내지 못하고 끊긴다.
        case saveThenDrop
        /// 서버에 닿지 못한다. 아무것도 저장하지 않는다.
        case drop
        /// 저장하지 않고 이 답을 준다.
        case reply(Int, String)
    }

    private let lock = NSLock()
    private var seed: SeedServer
    private var revision = 1
    /// 끝난 요청의 본문과 바꾼 장 수.
    private var finished: [String: (body: Data, count: Int)] = [:]
    private var undone: Set<String> = []
    private(set) var writes: [URLRequest] = []
    /// 실제로 사진을 바꾼 횟수. 다시 보낸 요청이 또 바꾸면 늘어난다.
    private(set) var applied = 0
    var mode: @Sendable (_ request: URLRequest, _ write: Int) -> Mode = { _, _ in .normal }

    init() throws { seed = try SeedServer() }

    var photos: [Photo] { lock.withLock { seed.library.photos } }
    func markUndone(_ changeId: String) { lock.withLock { _ = undone.insert(changeId) } }
    func setMode(_ mode: @escaping @Sendable (_ request: URLRequest, _ write: Int) -> Mode) { lock.withLock { self.mode = mode } }
    var writeLog: [URLRequest] { lock.withLock { writes } }
    var appliedCount: Int { lock.withLock { applied } }

    func handle(_ request: URLRequest) -> FakeServer.Reply {
        lock.withLock {
            guard request.httpMethod != "GET" else { return seed.reply(request, revision: "r\(revision)") }
            writes.append(request)
            switch mode(request, writes.count) {
            case .drop: return .drop(.networkConnectionLost)
            case .reply(let status, let text): return .json(status, text)
            case .saveThenDrop:
                _ = write(request)
                return .drop(.networkConnectionLost)
            case .normal: return write(request)
            }
        }
    }

    /// 즐겨찾기만 바꾼다. 이 시험들에는 그것으로 충분하다.
    private func write(_ request: URLRequest) -> FakeServer.Reply {
        let body = request.json
        guard request.path == "/photos", let changeId = body["change_id"] as? String,
              let items = body["photos"] as? [[String: Any]] else { return .json(404, #"{"error":"route_not_found"}"#) }
        let ids = items.compactMap { $0["id"] as? String }
        if let done = finished[changeId] {
            guard done.body == request.bodyData else { return .json(409, #"{"error":"change_id_reused","change_id":"\#(changeId)"}"#) }
            return photosReply(changeId: done.count > 0 ? changeId : nil, count: done.count, ids: ids, replayed: true, undone: undone.contains(changeId))
        }
        var count = 0
        for item in items {
            guard let id = item["id"] as? String, let set = item["set"] as? [String: Any],
                  let index = seed.library.photos.firstIndex(where: { $0.id == id }) else { continue }
            if let favorite = set["favorite"] as? Bool, seed.library.photos[index].favorite != favorite {
                seed.library.photos[index].favorite = favorite
                count += 1
            }
        }
        applied += count
        revision += 1
        finished[changeId] = (request.bodyData, count)
        return photosReply(changeId: count > 0 ? changeId : nil, count: count, ids: ids, replayed: false, undone: false)
    }

    private func photosReply(changeId: String?, count: Int, ids: [String], replayed: Bool, undone: Bool) -> FakeServer.Reply {
        let photos = seed.library.photos.filter { ids.contains($0.id) }
        var body: [String: Any] = [
            "change_id": changeId ?? NSNull(), "changed_count": count,
            "photos": try! JSONSerialization.jsonObject(with: APIClient.encoder.encode(photos)),
        ]
        if replayed { body["replayed"] = true; body["undone"] = undone }
        return .json(200, String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self))
    }
}

private func favoriteOn(_ ids: [Photo.ID]) -> [Photo.ID: PhotoEdits] {
    Dictionary(uniqueKeysWithValues: ids.map { ($0, PhotoEdits(favorite: true)) })
}

private func pendingFiles(_ host: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPWriteTests {
    /// 끝난 기준: 저장한 뒤 답이 끊기면 같은 `change_id`와 같은 본문으로 다시 보내고, 서버의 사진은 한 번만 바뀐다.
    @Test func droppedAnswerIsResentWithSameIdAndChangesOnce() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write == 1 ? .saveThenDrop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()

        let change = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: changeId)

        let writes = server.writeLog
        #expect(writes.count == 2)
        #expect(writes.map { $0.json["change_id"] as? String } == [changeId, changeId])
        #expect(writes[0].bodyData == writes[1].bodyData)
        #expect(server.appliedCount == 1)
        #expect(change.id == changeId && !change.isUndone)
        #expect(change.photos.map(\.favorite) == [true])
        // 답을 받았으니 남긴 파일은 지웠다.
        #expect(pendingFiles(host).isEmpty)
    }

    /// 끝난 기준: 다시 보낸 요청이 이미 되돌려진 것이면 되돌리기를 보이지 않는다.
    /// `replayed`만 오면 이번에 바꾼 것과 같이 되돌리기를 보인다(api/README 표).
    @Test(arguments: [true, false])
    func replayedAndUndoneHidesUndo(undone: Bool) async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = await PhotoEditor(repository: repository)
        let photos = try await repository.allPhotos().filter { ["photo-02", "photo-03"].contains($0.id) }
        let target = BatchTarget(action: .favorite(true), photos: photos)
        let changeId = PhotoChange.newId()

        // 앞의 시도가 저장된 뒤에 답이 끊겼고, 그사이에 다른 곳에서 되돌렸다.
        server.setMode { _, write in write == 1 ? .saveThenDrop : .normal }
        if undone { server.markUndone(changeId) }
        try await editor.apply(target, changeId: changeId)

        #expect(server.appliedCount == 2)
        let shown = await editor.batchChanges.map(\.id)
        #expect(shown == (undone ? [] : [changeId]))
    }

    /// 답을 못 받은 변경은 파일로 남고, 같은 사진의 다음 변경보다 먼저 같은 바이트로 다시 간다. 다른 사진의 변경은 막지 않는다.
    @Test func unansweredChangeStaysAndGoesFirstForTheSamePhoto() async throws {
        let server = try WriteServer()
        let serverDown = HitCount()
        serverDown.add()
        server.setMode { request, _ in
            let ids = (request.json["photos"] as? [[String: Any]])?.compactMap { $0["id"] as? String } ?? []
            return serverDown.value > 0 && ids.contains("photo-02") ? .drop : .normal
        }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let first = PhotoChange.newId()

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: first)
        }
        // 처음 한 번과 다시 보낸 두 번.
        #expect(server.writeLog.count == 3)
        #expect(pendingFiles(host) == ["\(first).json"])

        // 다른 사진은 남은 변경을 기다리지 않는다.
        _ = try await repository.editPhotos(favoriteOn(["photo-03"]), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.writeLog.count == 4)
        #expect(pendingFiles(host) == ["\(first).json"])

        // 서버가 살아난 뒤 같은 사진을 바꾸면 남은 것을 먼저 다시 보낸다.
        let firstBody = server.writeLog[0].bodyData
        let next = PhotoChange.newId()
        server.setMode { _, _ in .normal }
        _ = try await repository.editPhotos(
            [("photo-02"): PhotoEdits(favorite: false)], confirmedCount: nil, changeId: next
        )
        let last = Array(server.writeLog.suffix(2))
        #expect(last.map { $0.json["change_id"] as? String } == [first, next])
        #expect(last[0].bodyData == firstBody)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 남긴 파일을 읽을 수 없으면 그 파일을 그대로 두고 어떤 변경도 보내지 않는다.
    @Test func unreadablePendingFileStopsEveryWrite() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let broken = store.directory.appending(path: "\(PhotoChange.newId()).json")
        try Data("{\"change_id\":".utf8).write(to: broken)
        let repository = makeRepository(host: host)

        await #expect(throws: PendingChangesUnreadable(fileName: broken.lastPathComponent)) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        await #expect(throws: PendingChangesUnreadable.self) {
            try await repository.undoChange(id: PhotoChange.newId(), confirmedCount: nil)
        }
        await #expect(throws: PendingChangesUnreadable.self) {
            try await repository.purgePhotos(["photo-01": .now], confirmedCount: 1)
        }
        #expect(server.writeLog.isEmpty)
        #expect(FileManager.default.fileExists(atPath: broken.path()))
    }

    /// 같은 id로 다른 내용을 보냈으면 전체를 다시 받은 뒤 새 id로 보낸다.
    /// 그 id의 앞 변경이 답을 못 받고 남아 있으면 사진이 달라도 그것부터 다시 보낸다. 같은 파일 이름이라 덮어쓰면 사라진다.
    @Test func reusedIdFetchesAllThenSendsWithNewId() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()
        await #expect(throws: APIError.self) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: changeId)
        }
        let firstBody = server.writeLog[0].bodyData

        let change = try await repository.editPhotos(favoriteOn(["photo-03"]), confirmedCount: nil, changeId: changeId)

        let writes = Array(server.writeLog.dropFirst(3))
        #expect(writes.count == 3)
        #expect(writes[0].bodyData == firstBody)
        #expect(writes[1].json["change_id"] as? String == changeId)
        #expect(change.id != changeId && writes[2].json["change_id"] as? String == change.id)
        // 새 id로 보내기 전에 전체를 다시 받았다.
        let paths = FakeServer.requests(host).map(\.path)
        let reused = try #require(paths.indices.filter { paths[$0] == "/photos" }.dropFirst(4).first)
        #expect(paths[reused...].contains("/folders"))
        #expect(server.photos.filter { ["photo-02", "photo-03"].contains($0.id) }.map(\.favorite) == [true, true])
        #expect(pendingFiles(host).isEmpty)
    }

    /// 쓰고 나면 받아 둔 목록을 버린다. 30초 안이어도 다음 읽기가 서버의 값을 본다. 거절된 쓰기도 같다.
    @Test(arguments: [
        WriteServer.Mode.normal,
        .reply(404, #"{"error":"photo_not_found","photo_ids":["photo-02"]}"#),
    ])
    func writeMakesNextReadFetchAgain(mode: WriteServer.Mode) async throws {
        let server = try WriteServer()
        server.setMode { _, _ in mode }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        let photoPages = { FakeServer.requests(host).filter { $0.path == "/photos" }.count }
        let before = photoPages()

        _ = try? await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        let photos = try await repository.allPhotos()

        #expect(photoPages() > before)
        if case .normal = mode { #expect(photos.first { $0.id == "photo-02" }?.favorite == true) }
    }

    /// 서버의 거절은 화면이 아는 오류로 온다. 다시 보내지 않는다.
    @Test(arguments: [
        (#"{"error":"changed_later","photo_ids":["photo-02"]}"#, PhotoRepositoryError.changedLater(["photo-02"])),
        (#"{"error":"photo_purging","photo_ids":["photo-02"]}"#, .photoPurging(["photo-02"])),
        (#"{"error":"confirmation_required","target_count":3}"#, .confirmationRequired(targetCount: 3)),
        (#"{"error":"photo_not_found","photo_ids":["photo-02"]}"#, .photoNotFound("photo-02")),
    ])
    func rejectionsBecomeRepositoryErrors(body: String, error: PhotoRepositoryError) async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .reply(body.contains("not_found") ? 404 : 409, body) }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)

        await #expect(throws: error) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        await #expect(throws: error) {
            try await repository.undoChange(id: PhotoChange.newId(), confirmedCount: 3)
        }
        #expect(server.writeLog.count == 2)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 수정 본문의 모양. 정하지 않은 값은 넣지 않고, 바꾼 시각을 지우는 것은 `null`이다. 한 장이면 장 수를 넣지 않는다.
    @Test func editBodyMatchesTheServer() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let taken = Date(timeIntervalSince1970: 1_800_000_000)

        _ = try await repository.editPhotos(
            ["photo-03": PhotoEdits(takenAtOverride: .clear), "photo-02": PhotoEdits(folderId: "folder-keep", takenAtOverride: .set(taken))],
            confirmedCount: 2, changeId: PhotoChange.newId()
        )
        _ = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())

        let bodies = server.writeLog.map(\.json)
        let items = try #require(bodies[0]["photos"] as? [[String: Any]])
        #expect(items.map { $0["id"] as? String } == ["photo-02", "photo-03"])
        #expect(items[0]["set"] as? [String: String] == ["folder_id": "folder-keep", "taken_at_override": "2027-01-15T08:00:00Z"])
        let cleared = try #require(items[1]["set"] as? [String: Any])
        #expect(cleared.keys.sorted() == ["taken_at_override"] && cleared["taken_at_override"] is NSNull)
        #expect(bodies[0]["confirmed_count"] as? Int == 2)
        #expect(bodies[1]["confirmed_count"] == nil)
        #expect(server.writeLog.allSatisfy { $0.httpMethod == "PATCH" && $0.path == "/photos" })
    }

    /// 휴지통과 복구는 사진 id를 정렬해 보내고, 다시 보낸 요청이 되돌려진 것이면 그렇게 알린다.
    @Test func trashAndRestoreSendIdsAndCount() async throws {
        let host = FakeServer.start { request in
            guard request.httpMethod == "POST" else { return .json(404, "{}") }
            let replayed = request.path == "/photos/restore"
            return .json(200, #"{"change_id":"\#(request.json["change_id"]!)","changed_count":2,"photos":[],"replayed":\#(replayed),"undone":\#(replayed)}"#)
        }
        let repository = makeRepository(host: host)
        let trashId = PhotoChange.newId()

        let trashed = try await repository.trashPhotos(["photo-03", "photo-02"], confirmedCount: 2, changeId: trashId)
        let restored = try await repository.restorePhotos(["photo-02", "photo-03"], confirmedCount: 2, changeId: PhotoChange.newId())

        let requests = FakeServer.requests(host)
        #expect(requests.map(\.path) == ["/photos/trash", "/photos/restore"])
        #expect(requests[0].json["photo_ids"] as? [String] == ["photo-02", "photo-03"])
        #expect(requests[0].json["confirmed_count"] as? Int == 2)
        #expect(trashed.id == trashId && trashed.changedCount == 2 && !trashed.isUndone)
        #expect(restored.isUndone)
    }

    /// 쓰는 중이면 전체 받기는 그 답을 받은 뒤에 시작하고, 받는 중이면 쓰기는 받기가 끝난 뒤에 보낸다.
    @Test func writesAndFullFetchDoNotOverlap() async throws {
        let server = try WriteServer()
        let gate = Gate()
        let host = FakeServer.start { request in
            guard request.httpMethod == "PATCH" || (request.path == "/faces" && request.url!.query() == nil) else {
                return server.handle(request)
            }
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let repository = makeRepository(host: host, maxAge: .zero)
        let fullFetches = { FakeServer.requests(host).filter { $0.path == "/faces" && $0.url!.query() == nil }.count }

        // 받는 중에 쓰기를 시작한다.
        async let read = repository.allPhotos()
        await gate.waitForCalls(1)
        async let write = repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        try await Task.sleep(for: .milliseconds(50))
        #expect(server.writeLog.isEmpty)
        await gate.open(1)
        _ = try await read
        await gate.waitForCalls(2)
        // 쓰는 중에 읽기를 시작한다.
        async let again = repository.allPhotos()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fullFetches() == 1)
        await gate.open(2)
        _ = try await write
        await gate.waitForCalls(3)
        await gate.open(3)
        #expect(try await again.first { $0.id == "photo-02" }?.favorite == true)
    }
}

/// 휴지통 비우기와 되돌리기, 폴더 만들기처럼 `change_id`가 없는 요청.
@Suite(.timeLimit(.minutes(1)))
struct HTTPWriteWithoutChangeIdTests {
    /// 확인한 장 수가 보낼 장 수와 다르면 서버에 묻지 않는다(AGENTS.md 0-6).
    @Test func purgeNeedsTheConfirmedCount() async throws {
        let host = FakeServer.start { _ in .json(200, "{}") }
        let repository = makeRepository(host: host)
        let day = Date(timeIntervalSince1970: 1_800_000_000)

        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 2)) {
            try await repository.purgePhotos(["photo-01": day, "photo-02": day], confirmedCount: 1)
        }
        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 0)) {
            try await repository.purgePhotos([:], confirmedCount: 0)
        }
        #expect(FakeServer.requests(host).isEmpty)
    }

    /// 끝난 기준: 비우기의 답을 못 받으면 다시 보내지 않고, 화면은 휴지통을 다시 읽어 남은 사진만 알린다.
    @Test func unansweredPurgeIsNotResentAndTrashIsReadFirst() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { request in
            request.path == "/photos/purge" ? .drop(.timedOut) : seed.reply(request, revision: "r1")
        }
        let repository = makeRepository(host: host)
        let editor = await PhotoEditor(repository: repository)
        let target = PurgeTarget(photos: try await repository.trashedPhotos())
        #expect(target.photos.count == 1)

        await #expect(throws: PurgeUnansweredError.self) { try await editor.purge(target) }

        let paths = FakeServer.requests(host).map(\.path).filter { $0.hasPrefix("/photos/") }
        // 확인 직전에 한 번, 보낸 뒤 답을 못 받아 한 번 휴지통을 읽는다. 비우기는 한 번만 갔다.
        #expect(paths == ["/photos/trash", "/photos/trash", "/photos/purge", "/photos/trash"])
        let body = try #require(FakeServer.requests(host).first { $0.path == "/photos/purge" }?.json)
        #expect(body["confirmed_count"] as? Int == 1)
        #expect((body["photos"] as? [[String: String]]) == [["id": "photo-01", "deleted_at": "2027-01-15T08:00:00Z"]])
    }

    /// 같은 사진의 휴지통 변경이 답을 못 받고 남아 있으면, 그것부터 다시 보낸 뒤에 비운다.
    @Test func purgeSendsPendingChangeOfTheSamePhotoFirst() async throws {
        let down = HitCount()
        let host = FakeServer.start { request in
            switch request.path {
            case "/photos/trash" where request.httpMethod == "POST":
                down.value == 0 ? .drop(.notConnectedToInternet)
                    : .json(200, #"{"change_id":"\#(request.json["change_id"]!)","changed_count":1,"photos":[]}"#)
            case "/photos/purge":
                .json(200, #"{"purged_photo_ids":["photo-02"],"failed":[{"photo_id":"photo-03","reason":"original_remains"}],"not_attempted_count":0}"#)
            default: .json(404, "{}")
            }
        }
        let repository = makeRepository(host: host)
        await #expect(throws: APIError.unreachable(.notConnectedToInternet)) {
            try await repository.trashPhotos(["photo-02"], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        down.add()
        let day = Date(timeIntervalSince1970: 1_800_000_000)

        let result = try await repository.purgePhotos(["photo-02": day, "photo-03": day], confirmedCount: 2)

        #expect(FakeServer.requests(host).map(\.path).suffix(2) == ["/photos/trash", "/photos/purge"])
        #expect(result == PurgeResult(purgedIds: ["photo-02"], failed: ["photo-03": .originalRemains]))
    }

    /// 되돌리기는 남은 변경을 먼저 보내고, 답을 못 받으면 그대로 다시 보낸다. 다시 보낸 끝에 이미 되돌려졌으면 그렇게 알린다.
    @Test func undoSendsPendingFirstAndRetries() async throws {
        let up = HitCount()
        let undoCalls = HitCount()
        let host = FakeServer.start { request in
            if request.path == "/photos/trash" {
                return up.value == 0 ? .drop(.networkConnectionLost)
                    : .json(200, #"{"change_id":"\#(request.json["change_id"]!)","changed_count":1,"photos":[]}"#)
            }
            undoCalls.add()
            return undoCalls.value == 1 ? .drop(.networkConnectionLost) : .json(409, #"{"error":"already_undone"}"#)
        }
        let repository = makeRepository(host: host)
        let trashId = PhotoChange.newId()
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.trashPhotos(["photo-02"], confirmedCount: nil, changeId: trashId)
        }
        up.add()

        await #expect(throws: PhotoRepositoryError.alreadyUndone) {
            try await repository.undoChange(id: trashId, confirmedCount: nil)
        }
        let paths = FakeServer.requests(host).map(\.path)
        #expect(paths.suffix(3) == ["/photos/trash", "/changes/\(trashId)/undo", "/changes/\(trashId)/undo"])
        #expect(FakeServer.requests(host).last?.bodyData == Data("{}".utf8))
    }

    /// 폴더 만들기의 답을 못 받고 다시 보냈더니 이름이 있다고 하면, 앞의 시도가 만든 폴더를 목록에서 찾는다.
    /// 처음부터 있다고 하면 원래 있던 폴더라 그대로 알린다.
    @Test func createFolderFindsTheOneItMadeBeforeTheAnswerWasLost() async throws {
        var seed = try SeedServer()
        let made = Folder(id: "folder-new", parentId: "folder-travel", name: "2026.12 부산", sortOrder: 9, coverPhotoId: nil, offlinePinned: false, updatedAt: .now)
        seed.library.folders.append(made)
        let folderPosts = HitCount()
        let host = FakeServer.start { [seed] request in
            guard request.httpMethod == "POST" else { return seed.reply(request, revision: "r1") }
            folderPosts.add()
            return folderPosts.value == 1 ? .drop(.networkConnectionLost) : .json(409, #"{"error":"folder_name_taken"}"#)
        }
        let repository = makeRepository(host: host)

        let folder = try await repository.createFolder(name: " 2026.12 부산 ", parentId: "folder-travel")
        #expect(folder.id == "folder-new")
        let body = try #require(FakeServer.requests(host).first { $0.httpMethod == "POST" }?.json)
        #expect(body["parent_id"] as? String == "folder-travel")

        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await repository.createFolder(name: "2026.12 부산", parentId: "folder-travel")
        }
    }

    /// 맨 위 폴더도 `parent_id`를 `null`로 보낸다. 빼면 서버가 400으로 거절한다.
    @Test func topFolderSendsNullParent() async throws {
        let host = FakeServer.start { _ in
            .json(201, #"{"id":"f1","parent_id":null,"name":"새 폴더","sort_order":0,"cover_photo_id":null,"offline_pinned":false,"updated_at":"2026-12-22T00:00:00Z"}"#)
        }
        let repository = makeRepository(host: host)

        let folder = try await repository.createFolder(name: "새 폴더", parentId: nil)

        #expect(folder.id == "f1")
        #expect(String(decoding: FakeServer.requests(host)[0].bodyData, as: UTF8.self).contains(#""parent_id":null"#))
    }
}
