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
    /// 켜면 목록마다 다른 `revision`을 준다. 앱은 끝까지 같은 시점의 목록을 받지 못한다.
    var listsKeepChanging = false

    /// nil이면 `/sync`가 없는 옛 서버처럼 404를 준다(`serveSync`).
    private var sync: FakeSync?

    init() throws { seed = try SeedServer() }

    /// `GET /sync`와 `POST /faces/embeddings`를 받는다. `fullRequired`를 주면 이으지 않고 전체 받기로 돌린다.
    func serveSync(fullRequired: String? = nil) {
        lock.withLock {
            if sync == nil { sync = FakeSync() }
            sync?.fullRequired = fullRequired
        }
    }
    /// 벡터를 뺀 얼굴 목록(`embedding=0`)과 `POST /faces/embeddings`를 아는 새 서버로 바꾼다.
    func serveVectorsApart() { lock.withLock { seed.servesVectorsApart = true } }
    /// 앱이 받은 `/sync` 요청. `since`가 있으면 바뀐 것만 물은 것이다.
    var syncRequests: [URLRequest] { lock.withLock { syncs } }
    private var syncs: [URLRequest] = []

    var photos: [Photo] { lock.withLock { seed.library.photos } }
    func markUndone(_ changeId: String) { lock.withLock { _ = undone.insert(changeId) } }
    func keepChangingLists() { lock.withLock { listsKeepChanging = true } }
    func setMode(_ mode: @escaping @Sendable (_ request: URLRequest, _ write: Int) -> Mode) { lock.withLock { self.mode = mode } }
    var writeLog: [URLRequest] { lock.withLock { writes } }
    /// 다른 기기가 바꾼 것처럼 목록을 바꾼다. `revision`도 바뀐다.
    func changeElsewhere(_ edit: (inout SeedServer) -> Void) {
        lock.withLock {
            edit(&seed)
            revision += 1
        }
    }
    var appliedCount: Int { lock.withLock { applied } }

    func handle(_ request: URLRequest) -> FakeServer.Reply {
        lock.withLock {
            if sync != nil, request.path == "/sync" {
                syncs.append(request)
                return sync!.reply(request, seed: seed)
            }
            if sync != nil || seed.servesVectorsApart, request.path == "/faces/embeddings" { return FakeSync.embeddings(request, seed: seed) }
            guard request.httpMethod != "GET" else {
                return seed.reply(request, revision: listsKeepChanging ? UUID().uuidString : "r\(revision)")
            }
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

    /// 즐겨찾기만 바꾼다. 이 시험들에는 그것으로 충분하다. 되돌리기는 끝난 변경인지만 본다.
    private func write(_ request: URLRequest) -> FakeServer.Reply {
        if request.path.hasPrefix("/changes/") {
            let changeId = String(request.path.split(separator: "/")[1])
            guard finished[changeId] != nil else { return .json(404, #"{"error":"change_not_found"}"#) }
            return .json(200, #"{"change_id":"\#(changeId)","photos":[]}"#)
        }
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
            if let folderId = set["folder_id"] as? String, seed.library.photos[index].folderId != folderId {
                seed.library.photos[index].folderId = folderId
                count += 1
            }
            if let favorite = set["favorite"] as? Bool, seed.library.photos[index].favorite != favorite {
                seed.library.photos[index].favorite = favorite
                count += 1
            }
            if let value = set["place_detail"] {
                let name = value as? String
                if seed.library.photos[index].placeDetail != name {
                    seed.library.photos[index].placeDetail = name
                    count += 1
                }
            }
            if let value = set["location_override"] {
                let point = value as? [String: Double]
                let location = point.flatMap { point in point["lat"].flatMap { lat in point["lng"].map { Coordinate(lat: lat, lng: $0) } } }
                if seed.library.photos[index].locationOverride != location {
                    seed.library.photos[index].locationOverride = location
                    count += 1
                }
            }
            if let value = set["place_name"] {
                let name = value as? String
                if seed.library.photos[index].placeName != name {
                    seed.library.photos[index].placeName = name
                    count += 1
                }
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

    /// 답을 못 받아 실패로 알린 변경은 파일로 남는다. 같은 사진의 다른 값을 바꾸려 할 때 서버에 들어가지 않았으면
    /// 그 변경도 이번 변경도 보내지 않고 알린다. 다른 사진은 막지 않고, 사용자가 같은 변경을 다시 시도하면 그대로 다시 보낸다.
    @Test func unsentChangeBlocksTheSamePhotoUntilTheUserRetries() async throws {
        let server = try WriteServer()
        let serverDown = HitCount()
        serverDown.add()
        server.setMode { _, _ in serverDown.value == 1 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let first = PhotoChange.newId()

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: first)
        }
        // 처음 한 번과 다시 보낸 두 번.
        #expect(server.writeLog.count == 3)
        #expect(pendingFiles(host) == ["\(first).json"])
        serverDown.add()

        // 다른 사진은 남은 변경을 기다리지 않는다.
        _ = try await repository.editPhotos(favoriteOn(["photo-03"]), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.writeLog.count == 4)

        // 같은 사진의 다른 값을 바꾸는 변경은 보내지 않는다. 앞의 것도 몰래 보내지 않는다.
        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.editPhotos(["photo-02": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.count == 4)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
        #expect(pendingFiles(host) == ["\(first).json"])

        // 사용자가 같은 변경을 다시 시도하면 같은 id와 같은 바이트로 보낸다.
        let change = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: first)
        #expect(server.writeLog.count == 5)
        #expect(server.writeLog[4].bodyData == server.writeLog[0].bodyData)
        #expect(change.id == first)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 실패로 알렸지만 실은 서버에 들어간 변경은 다시 보내지 않는다. 다음 변경을 그 id로 보내면 서버가 `change_id_reused`로
    /// 알려 주고, 목록을 다시 받은 뒤 새 id로 보낸다.
    @Test func unsentChangeThatReachedTheServerIsDroppedNotResent() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .saveThenDrop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let first = PhotoChange.newId()
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: first)
        }
        #expect(pendingFiles(host) == ["\(first).json"])

        _ = try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: PhotoChange.newId())

        let later = Array(server.writeLog.dropFirst(3))
        #expect(later.map { $0.json["change_id"] as? String }.first == first)
        #expect(later.count == 2 && later[1].json["change_id"] as? String != first)
        #expect(!later.contains { $0.bodyData == server.writeLog[0].bodyData })
        #expect(server.appliedCount == 2)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 장소 이름을 쓰거나 지운 변경이 답 없이 서버에 들어갔으면, 같은 사진의 다른 값 저장을 막지 않는다.
    /// 다른 값을 고르면 남은 변경을 덮지 않고 서버의 지금 값과 비교하는 길로 간다. photo-02는 이름이 없고, photo-29는 있다.
    /// photo-02는 장소 이름 채우기가 보내는 모양(빈 두 칸을 함께 채움)이다.
    @Test(arguments: [
        ("photo-02", PhotoEdits.Override<String>.set("한림읍 · 제주"), PhotoEdits.Override<String>?.some(.set("한림"))),
        ("photo-29", PhotoEdits.Override<String>.clear, nil),
    ])
    func unsentPlaceNameThatReachedTheServerIsDropped(
        photoId: String, name: PhotoEdits.Override<String>, shortName: PhotoEdits.Override<String>?
    ) async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .saveThenDrop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(
                [photoId: PhotoEdits(placeDetail: name, placeName: shortName)], confirmedCount: nil, changeId: PhotoChange.newId()
            )
        }

        _ = try await repository.editPhotos(favoriteOn([photoId]), confirmedCount: nil, changeId: PhotoChange.newId())

        let saved = try #require(server.photos.first { $0.id == photoId })
        let expected: String? = if case .set(let text) = name { text } else { nil }
        #expect(saved.favorite && saved.placeDetail == expected)
        if case .set(let text) = shortName { #expect(saved.placeName == text) }
        #expect(pendingFiles(host).isEmpty)
    }

    /// 장소 이름 채우기가 서버에 닿지 못한 변경은 사용자의 수정을 막지 않고 밀려난다.
    /// 늦게 닿아도 빈 칸을 같은 파생 값으로 채울 뿐이라, 사용자가 하지 않은 변경으로 사용자를 막을 이유가 없다.
    @Test func undeliveredPlaceFillYieldsToUserEdit() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        await #expect(throws: (any Error).self) {
            try await PlaceFillWrite.$isOn.withValue(true) {
                try await repository.editPhotos(
                    ["photo-02": PhotoEdits(placeDetail: .set("태평로1가 · 서울"), placeName: .set("태평로1가"))],
                    confirmedCount: nil, changeId: PhotoChange.newId()
                )
            }
        }
        #expect(pendingFiles(host).count == 1)
        // 사용자가 고른 변경이 아니라 "보내지 못한 변경" 목록에 보이지 않는다.
        #expect(await repository.state().unsent.isEmpty)

        _ = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())

        let saved = try #require(server.photos.first { $0.id == "photo-02" })
        #expect(saved.favorite && saved.placeDetail == nil)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 사용자가 장소 이름을 고친 변경은 채우기와 본문 모양이 같아도 밀려나지 않는다. 채우기 표시가 없으면 사용자 변경으로 본다.
    @Test func undeliveredUserPlaceEditStillBlocks() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        await #expect(throws: (any Error).self) {
            try await repository.editPhotos(
                ["photo-02": PhotoEdits(placeDetail: .set("태평로1가 · 서울"))], confirmedCount: nil, changeId: PhotoChange.newId()
            )
        }

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(pendingFiles(host).count == 1)

        try await repository.resendUnsentPlaceFills()
        #expect(server.writeLog.count == 3)
        #expect(pendingFiles(host).count == 1)
    }

    /// 채우기를 다시 시작할 때 남은 채우기 변경을 정리한다. photo-02는 서버에서 이름이 비어 있어 같은 id와 바이트로 다시 보내고,
    /// photo-29는 이미 이름이 있어 덮지 않고 파일만 지운다.
    @Test(arguments: [("photo-02", true), ("photo-29", false)])
    func unsentPlaceFillIsResentOnlyWhileEmpty(photoId: String, resends: Bool) async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let before = try #require(server.photos.first { $0.id == photoId })
        await #expect(throws: (any Error).self) {
            try await PlaceFillWrite.$isOn.withValue(true) {
                try await repository.editPhotos(
                    [photoId: PhotoEdits(placeDetail: .set("한림읍 · 제주"))], confirmedCount: nil, changeId: PhotoChange.newId()
                )
            }
        }

        try await repository.resendUnsentPlaceFills()

        let saved = try #require(server.photos.first { $0.id == photoId })
        #expect(saved.placeDetail == (resends ? "한림읍 · 제주" : before.placeDetail))
        #expect(server.writeLog.count == (resends ? 4 : 3))
        if resends { #expect(server.writeLog[3].bodyData == server.writeLog[0].bodyData) }
        #expect(pendingFiles(host).isEmpty)
    }

    /// 목록이 계속 바뀌어 서버의 지금 값을 받지 못하면, 전에 받아 둔 값으로 남은 변경이 들어갔다고 여기지 않는다.
    /// 받아 둔 값에서는 photo-02가 아직 즐겨찾기가 아니라, 그것으로 보면 "아니게 바꾸기"가 들어간 것처럼 보인다.
    @Test func unsentChangeIsNotSettledWithAnOldLibrary() async throws {
        let server = try WriteServer()
        server.setMode { _, write in (2...4).contains(write) ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        _ = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        let unsent = PhotoChange.newId()
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: unsent)
        }
        server.keepChangingLists()

        await #expect(throws: ListChanged.self) {
            try await repository.editPhotos(["photo-02": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.count == 4)
        #expect(pendingFiles(host) == ["\(unsent).json"])
    }

    /// 되돌리기는 그 변경의 사진에 남은 변경만 확인한다. 다른 사진 한 장의 남은 변경이 앱 전체의 되돌리기를 막지 않는다.
    @Test func undoChecksOnlyItsOwnPhotos() async throws {
        let server = try WriteServer()
        server.setMode { _, write in (3...5).contains(write) ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let other = try await repository.editPhotos(favoriteOn(["photo-03"]), confirmedCount: nil, changeId: PhotoChange.newId())
        let same = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editPhotos(["photo-02": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil, changeId: PhotoChange.newId())
        }

        _ = try await repository.undoChange(id: try #require(other.id), confirmedCount: nil)
        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.undoChange(id: try #require(same.id), confirmedCount: nil)
        }
        #expect(server.writeLog.filter { $0.path.hasPrefix("/changes/") }.count == 1)
    }

    /// 401과 429는 서버가 받지 않은 것이라 파일을 남기고 실패로 알린다. 지우면 알린 변경의 기록이 없어진다.
    @Test(arguments: [401, 429])
    func refusedWithoutReadingKeepsThePendingFile(status: Int) async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .reply(status, #"{"error":"x"}"#) }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()

        await #expect(throws: (any Error).self) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: changeId)
        }
        #expect(server.writeLog.count == 1)
        #expect(pendingFiles(host) == ["\(changeId).json"])
    }

    /// 서버가 `change_id`를 `null`로 답하면 바뀐 것이 없다. 보낸 id로 채우지 않고 되돌리기를 보이지 않는다.
    @Test func nothingChangedShowsNoUndo() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let editor = await PhotoEditor(repository: repository)
        // 이미 즐겨찾기가 아닌 사진을 아니라고 바꾼다.
        let photos = try await repository.allPhotos().filter { $0.id == "photo-02" }
        #expect(photos.map(\.favorite) == [false])

        let change = try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: PhotoChange.newId())
        try await editor.apply(BatchTarget(action: .favorite(false), photos: photos), changeId: PhotoChange.newId())

        #expect(change.id == nil)
        #expect(await editor.batchChanges.isEmpty)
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

    /// 같은 id로 다른 내용을 보냈으면 전체를 다시 받은 뒤 새 id로 보낸다. 서버가 `null`로 답하면 원래 id를 채우지 않는다.
    /// 그 id의 앞 변경은 서버에 들어갔으므로 다시 보내지 않고 파일만 지운다.
    @Test func reusedIdFetchesAllThenSendsWithNewId() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .saveThenDrop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()
        await #expect(throws: APIError.self) {
            try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: changeId)
        }

        // photo-03은 이미 즐겨찾기가 아니라 새 id로 보내도 바뀌는 것이 없다.
        let change = try await repository.editPhotos(["photo-03": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: changeId)

        let writes = Array(server.writeLog.dropFirst(3))
        #expect(writes.count == 2)
        #expect(writes[0].json["change_id"] as? String == changeId)
        let newId = try #require(writes[1].json["change_id"] as? String)
        #expect(newId != changeId)
        #expect(change.id == nil)
        // 새 id로 보내기 전에 전체를 다시 받았다.
        let requests = FakeServer.requests(host)
        let reused = try #require(requests.firstIndex { $0.httpMethod == "PATCH" && $0.bodyData == writes[0].bodyData })
        let resent = try #require(requests.firstIndex { $0.httpMethod == "PATCH" && $0.json["change_id"] as? String == newId })
        #expect(requests[reused..<resent].contains { $0.path == "/folders" })
        #expect(pendingFiles(host).isEmpty)
    }

    /// 답을 못 받아 다시 보내기 전에 쉬는 동안에는 화면이 목록을 받을 수 있다. 요청을 보내는 동안만 막는다.
    @Test func retryWaitDoesNotHoldBackFetches() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .drop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, retryDelays: [.seconds(3), .seconds(3)])

        let write = Task { try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId()) }
        while server.writeLog.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        _ = try await repository.allPhotos()
        #expect(server.writeLog.count == 1)

        await #expect(throws: APIError.self) { try await write.value }
        #expect(server.writeLog.count == 3)
        #expect(server.writeLog.allSatisfy { $0.timeoutInterval == 15 })
    }

    /// 다시 시도해도 같다고 알린다. 고르는 값을 바꿔도 남은 변경은 그대로다.
    @Test @MainActor func confirmedSaveTellsAboutTheUnsentChange() async {
        let save = ConfirmedSave(failureMessage: "실패", purgingMessage: "지우는 중")
        let saved = await save.save({ throw PhotoRepositoryError.pendingChangeNotSent(["photo-02"]) }, changedMessage: { _ in nil })
        #expect(!saved)
        #expect(save.errorMessage == ConfirmedSave.pendingMessage)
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
        (#"{"error":"live_video_erased","photo_ids":["photo-02"]}"#, .liveVideoErased(["photo-02"])),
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

    /// 수정 본문의 모양. 정하지 않은 값은 넣지 않고, 바꾼 시각, 위치, 장소 이름을 지우는 것은 `null`이다. 한 장이면 장 수를 넣지 않는다.
    @Test func editBodyMatchesTheServer() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let taken = Date(timeIntervalSince1970: 1_800_000_000)

        _ = try await repository.editPhotos(
            [
                "photo-03": PhotoEdits(takenAtOverride: .clear, locationOverride: .clear, placeDetail: .clear, placeName: .clear),
                "photo-02": PhotoEdits(
                    folderId: "folder-keep", takenAtOverride: .set(taken), locationOverride: .set(Coordinate(lat: 33.463, lng: 126.309)),
                    placeDetail: .set("애월읍 · 제주"), placeName: .set("애월")
                ),
            ],
            confirmedCount: 2, changeId: PhotoChange.newId()
        )
        _ = try await repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())

        let bodies = server.writeLog.map(\.json)
        let items = try #require(bodies[0]["photos"] as? [[String: Any]])
        #expect(items.map { $0["id"] as? String } == ["photo-02", "photo-03"])
        var set = try #require(items[0]["set"] as? [String: Any])
        // 서버는 `{lat, lng}` 말고 다른 키가 있으면 거절한다(api/src/photo.ts의 `coordinate`).
        #expect(set.removeValue(forKey: "location_override") as? [String: Double] == ["lat": 33.463, "lng": 126.309])
        #expect(set as? [String: String] == [
            "folder_id": "folder-keep", "taken_at_override": "2027-01-15T08:00:00Z", "place_detail": "애월읍 · 제주",
            "place_name": "애월",
        ])
        let cleared = try #require(items[1]["set"] as? [String: Any])
        #expect(cleared.keys.sorted() == ["location_override", "place_detail", "place_name", "taken_at_override"])
        #expect(cleared.values.allSatisfy { $0 is NSNull })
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

    /// 쓰는 중이면 전체 받기는 그 답을 받은 뒤에 시작한다. 받는 중에 온 쓰기는 받기를 버리고 먼저 간다(`WriteDuringFetchTests`).
    @Test func fullFetchWaitsForTheWriteInFlight() async throws {
        let server = try WriteServer()
        let gate = Gate()
        let host = FakeServer.start { request in
            guard request.httpMethod == "PATCH" else { return server.handle(request) }
            return .later {
                _ = await gate.enter()
                return server.handle(request)
            }
        }
        let repository = makeRepository(host: host)
        let fullFetches = { FakeServer.requests(host).filter { $0.isFirstFacesPage }.count }
        _ = try await repository.allPhotos()

        async let write = repository.editPhotos(favoriteOn(["photo-02"]), confirmedCount: nil, changeId: PhotoChange.newId())
        await gate.waitForCalls(1)
        // 쓰는 중에 다시 받아야 하는 읽기를 시작한다.
        await repository.library.needsFetch()
        async let again = repository.allPhotos()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fullFetches() == 1)
        await gate.open(1)
        _ = try await write
        #expect(try await again.first { $0.id == "photo-02" }?.favorite == true)
        #expect(fullFetches() == 2)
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

    /// 같은 사진의 휴지통 변경이 실패로 남아 있으면, 그 사진이 서버에서 휴지통에 없을 때 비우지 않는다.
    /// 휴지통에 있으면 앞의 변경은 들어간 것이라 파일만 지우고 비운다. 어느 쪽이든 앞의 것을 다시 보내지 않는다.
    @Test func purgeStopsWhileAnUnsentTrashOfThePhotoRemains() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { request in
            switch (request.httpMethod, request.path) {
            case ("POST", "/photos/trash"): .drop(.notConnectedToInternet)
            case (_, "/photos/purge"): .json(200, #"{"purged_photo_ids":["photo-01"],"failed":[],"not_attempted_count":0}"#)
            default: seed.reply(request, revision: "r1")
            }
        }
        let repository = makeRepository(host: host)
        for id in ["photo-02", "photo-01"] {
            await #expect(throws: APIError.unreachable(.notConnectedToInternet)) {
                try await repository.trashPhotos([id], confirmedCount: nil, changeId: PhotoChange.newId())
            }
        }
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let purges = { FakeServer.requests(host).filter { $0.path == "/photos/purge" }.count }

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.purgePhotos(["photo-02": day], confirmedCount: 1)
        }
        #expect(purges() == 0)

        // photo-01은 서버에서 이미 휴지통에 있다.
        let result = try await repository.purgePhotos(["photo-01": day], confirmedCount: 1)
        #expect(result == PurgeResult(purgedIds: ["photo-01"], failed: [:]))
        #expect(purges() == 1)
        #expect(FakeServer.requests(host).filter { $0.path == "/photos/trash" && $0.httpMethod == "POST" }.count == 6)
        #expect(pendingFiles(host).count == 1)
    }

    /// 되돌리기는 답을 못 받으면 그대로 다시 보낸다. 다시 보낸 끝에 이미 되돌려졌으면 그렇게 알린다.
    @Test func undoRetriesAndReportsAlreadyUndone() async throws {
        let undoCalls = HitCount()
        let host = FakeServer.start { _ in
            undoCalls.add()
            return undoCalls.value == 1 ? .drop(.networkConnectionLost) : .json(409, #"{"error":"already_undone"}"#)
        }
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()

        await #expect(throws: PhotoRepositoryError.alreadyUndone) {
            try await repository.undoChange(id: changeId, confirmedCount: nil)
        }
        #expect(FakeServer.requests(host).map(\.path) == ["/changes/\(changeId)/undo", "/changes/\(changeId)/undo"])
        #expect(FakeServer.requests(host).last?.bodyData == Data("{}".utf8))
    }

    /// 이번에 켠 뒤 보낸 변경이 아니라 사진을 모르는 되돌리기는, 서버에 들어가지 않은 변경이 하나라도 남아 있으면 보내지 않는다.
    @Test func undoStopsWhileAnUnsentChangeRemains() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { request in
            request.httpMethod == "GET" ? seed.reply(request, revision: "r1") : .drop(.networkConnectionLost)
        }
        let repository = makeRepository(host: host)
        let trashId = PhotoChange.newId()
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.trashPhotos(["photo-02"], confirmedCount: nil, changeId: trashId)
        }

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.undoChange(id: PhotoChange.newId(), confirmedCount: nil)
        }
        #expect(!FakeServer.requests(host).contains { $0.path.hasPrefix("/changes/") })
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

    /// 이름 바꾸기는 `PATCH /folders/:id`에 이름만 보내고, 답의 폴더를 받아 둔 목록에 넣는다. 거절은 만들기와 같은 오류로 바꾼다.
    @Test func renameFolderSendsNameAndKeepsTheAnswer() async throws {
        let seed = try SeedServer()
        let renames = HitCount()
        let host = FakeServer.start { [seed] request in
            guard request.httpMethod == "PATCH" else { return seed.reply(request, revision: "r1") }
            renames.add()
            if renames.value == 2 { return .json(409, #"{"error":"folder_name_taken"}"#) }
            return .json(200, #"{"id":"folder-keep","parent_id":null,"name":"오래 간직","sort_order":4,"cover_photo_id":null,"offline_pinned":false,"updated_at":"2026-12-29T00:00:00Z"}"#)
        }
        let repository = makeRepository(host: host)
        _ = try await repository.folders()

        let folder = try await repository.renameFolder("folder-keep", to: " 오래 간직 ")
        #expect(folder.name == "오래 간직")
        let request = try #require(FakeServer.requests(host).first { $0.httpMethod == "PATCH" })
        #expect(request.url?.path == "/folders/folder-keep")
        #expect(request.json.keys.sorted() == ["name"])
        #expect(try await repository.folders().first { $0.id == "folder-keep" }?.name == "오래 간직")

        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await repository.renameFolder("folder-keep", to: "아카이브")
        }
    }

    /// 폴더 지우기는 `POST /folders/:id/remove|trash`에 change_id와 확인한 두 수를 보내고, 서버 답(api/src/routes/folders.ts
    /// `removal`, `trashing`)의 모양을 그대로 읽는다. 다시 보낸 요청의 답은 `undone`으로 되돌린 것인지 알린다. 수가 다르면 409다.
    @Test func deleteFolderReadsServerReply() async throws {
        let seed = try SeedServer()
        let posts = HitCount()
        let host = FakeServer.start { [seed] request in
            guard request.httpMethod == "POST" else { return seed.reply(request, revision: "r1") }
            posts.add()
            switch posts.value {
            case 1:
                return .json(200, #"{"change_id":"c1","folder_id":"folder-jeju","photo_count":4,"folder_count":2,"parent_id":"folder-travel","photo_folder_id":"folder-travel","undone":false}"#)
            case 2:
                return .json(200, #"{"change_id":"c2","folder_id":"folder-keep","photo_count":6,"folder_count":1,"undone":true}"#)
            default:
                return .json(409, #"{"error":"confirmation_required","photo_count":7,"folder_count":1}"#)
            }
        }
        let repository = makeRepository(host: host)
        _ = try await repository.folders()

        let removed = try await repository.deleteFolder(
            "folder-jeju", mode: .remove, confirmed: FolderCounts(photoCount: 4, folderCount: 2), changeId: "c1"
        )
        #expect(removed == FolderDeletion(id: "c1", folderId: "folder-jeju", mode: .remove, photoCount: 4))
        let request = try #require(FakeServer.requests(host).first { $0.httpMethod == "POST" })
        #expect(request.url?.path == "/folders/folder-jeju/remove")
        #expect(request.json["change_id"] as? String == "c1")
        #expect(request.json["confirmed_photo_count"] as? Int == 4)
        #expect(request.json["confirmed_folder_count"] as? Int == 2)

        let replayed = try await repository.deleteFolder(
            "folder-keep", mode: .trash, confirmed: FolderCounts(photoCount: 6, folderCount: 1), changeId: "c2"
        )
        #expect(replayed.isUndone)
        #expect(FakeServer.requests(host).last { $0.httpMethod == "POST" }?.url?.path == "/folders/folder-keep/trash")

        await #expect(throws: PhotoRepositoryError.folderCountsChanged(FolderCounts(photoCount: 7, folderCount: 1))) {
            try await repository.deleteFolder("folder-keep", mode: .trash, confirmed: FolderCounts(photoCount: 6, folderCount: 1), changeId: "c3")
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

/// 화면이 지나는 길. 한 장씩 저장하는 화면은 다시 시도할 때 `change_id`를 직접 넘기지 않는다.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct HTTPWriteScreenTests {
    /// 별을 저장하지 못한 뒤 서버가 살아나 다시 시도하면 앞의 변경을 같은 id와 같은 바이트로 보낸다.
    @Test func favoriteRetryAfterTheServerComesBackIsSent() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let editor = PhotoEditor(repository: makeRepository(host: host))

        editor.setFavorite(true, for: "photo-02")
        try await waitUntil { editor.failedFavoriteIds == ["photo-02"] }
        editor.retryFavorites()
        try await waitUntil { editor.unsavedFavorites.isEmpty || !editor.failedFavoriteIds.isEmpty }

        #expect(editor.unsavedFavorites.isEmpty && editor.failedFavoriteIds.isEmpty)
        #expect(server.writeLog.count == 4)
        #expect(server.writeLog.last?.bodyData == server.writeLog.first?.bodyData)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 저장하지 못한 별을 다시 끄면 새로 고른 값이 앞의 변경을 대신한다. 앞의 값은 보내지 않고 앞의 id로 보내서,
    /// 앞의 요청이 늦게 도착해도 서버가 `change_id_reused`로 거절한다.
    @Test func newChoiceReplacesTheUnsentFavorite() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let editor = PhotoEditor(repository: makeRepository(host: host))

        editor.setFavorite(true, for: "photo-02")
        try await waitUntil { editor.failedFavoriteIds == ["photo-02"] }
        editor.setFavorite(false, for: "photo-02")
        try await waitUntil { editor.unsavedFavorites.isEmpty || !editor.failedFavoriteIds.isEmpty }

        #expect(editor.unsavedFavorites.isEmpty && editor.failedFavoriteIds.isEmpty)
        let first = try #require(server.writeLog.first)
        let sent = Array(server.writeLog.dropFirst(3))
        #expect(sent.count == 1)
        #expect(sent.first?.json["change_id"] as? String == first.json["change_id"] as? String)
        #expect(!sent.contains { $0.bodyData == first.bodyData })
        #expect(pendingFiles(host).isEmpty)

        // 앞의 요청이 이제야 서버에 닿는다.
        guard case .json(let status, _) = server.handle(first) else { Issue.record("답이 JSON이 아니다"); return }
        #expect(status == 409)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
    }
}
