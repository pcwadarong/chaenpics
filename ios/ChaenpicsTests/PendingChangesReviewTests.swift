import Foundation
import Testing
@testable import Chaenpics

private func favoriteOn(_ id: Photo.ID) -> [Photo.ID: PhotoEdits] { [id: PhotoEdits(favorite: true)] }

/// 서버가 꺼져 있는 동안 즐겨찾기를 누른 것처럼, 답을 못 받아 파일로 남은 변경을 하나 만든다.
private func leaveUnsentFavorite(
    _ repository: HTTPPhotoRepository, photoId: Photo.ID = "photo-02"
) async throws -> PhotoChange.ID {
    let changeId = PhotoChange.newId()
    await #expect(throws: APIError.self) {
        try await repository.editPhotos(favoriteOn(photoId), confirmedCount: nil, changeId: changeId)
    }
    return changeId
}

private func patch(_ photoId: Photo.ID, favorite: Bool, savedAt: Date) throws -> PendingChange {
    let changeId = PhotoChange.newId()
    let body = try JSONSerialization.data(withJSONObject: [
        "change_id": changeId, "photos": [["id": photoId, "set": ["favorite": favorite]]],
    ])
    return PendingChange(changeId: changeId, method: .patch, path: "/photos", body: body, photoIds: [photoId], savedAt: savedAt)
}

/// 보내지 못한 변경을 사용자가 보고 다시 보내거나 버리는 길(`ServerConnection`). 몰래 보내지 않는 규칙은 `HTTPWriteTests`가 본다.
@Suite(.timeLimit(.minutes(1)))
struct PendingChangesReviewTests {
    /// 끝난 기준: 실패로 알린 변경이 목록에 보이고, 다시 보내면 같은 id와 같은 바이트로 한 번만 저장된다.
    @Test func unsentChangeIsListedAndResentOnce() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)

        let state = await repository.state()
        #expect(state.unsent.map(\.changeId) == [changeId])
        #expect(state.unsent.first?.summary == "즐겨찾기 바꾸기")
        #expect(state.unsent.first?.photoCount == 1)

        down.add()
        try await repository.resend(changeId)

        #expect(server.writeLog.last?.bodyData == server.writeLog.first?.bodyData)
        #expect(server.appliedCount == 1)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == true)
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 고른 사진 장소 넣기가 답 없이 남았다. "다시 보내기"는 사진이 아직 모두 위치가 없을 때만 같은 id와 바이트로 보낸다.
    /// 그사이 다른 곳에서 한 장에 위치가 생겼으면 보내지 않고 목록에 남긴다. 같은 id라 그 사진만 빼고 보낼 수 없다.
    /// 첫 요청이 실은 저장됐으면 보내지 않고 목록에서만 뺀다. 사진이 서버에서 없어졌으면 그렇다고 따로 말하고 남긴다.
    /// `flagged`가 거짓이면 표시(`fillsEmptyLocation`)가 생기기 전 빌드가 남긴 파일이다. 본문 모양으로 같이 본다.
    @Test(arguments: [("empty", true), ("elsewhere", true), ("saved", true), ("gone", true), ("elsewhere", false), ("empty", false)])
    func unsentPlaceIsResentOnlyWhileLocationsAreEmpty(state: String, flagged: Bool) async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? (state == "saved" ? .saveThenDrop : .drop) : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let spot = Coordinate(lat: 33.4631, lng: 126.3092)
        let other = Coordinate(lat: 33.2541, lng: 126.5601)
        let place = PhotoEdits(locationOverride: .set(spot), placeDetail: .set("애월읍 · 제주"), placeName: .set("애월"))
        let changeId = PhotoChange.newId()
        await #expect(throws: APIError.self) {
            try await EmptyLocationWrite.$isOn.withValue(flagged) {
                try await repository.editPhotos(["photo-42": place, "photo-43": place], confirmedCount: 2, changeId: changeId)
            }
        }
        if state == "gone" {
            server.changeElsewhere { seed in seed.library.photos.removeAll { $0.id == "photo-43" } }
        }
        if state == "elsewhere" {
            server.changeElsewhere { seed in
                for i in seed.library.photos.indices where seed.library.photos[i].id == "photo-43" {
                    seed.library.photos[i].locationOverride = other
                }
            }
        }
        down.add()
        let writes = server.writeLog.count
        let location = { (id: Photo.ID) in server.photos.first { $0.id == id }?.locationOverride }

        switch state {
        case "elsewhere":
            await #expect(throws: LocationAddedElsewhere()) { try await repository.resend(changeId) }
            #expect(server.writeLog.count == writes)
            #expect(location("photo-42") == nil && location("photo-43") == other)
            #expect(await repository.state().unsent.map(\.changeId) == [changeId], "버리기 전까지 목록에 남는다")
        case "gone":
            await #expect(throws: PhotoGoneElsewhere()) { try await repository.resend(changeId) }
            #expect(server.writeLog.count == writes)
            #expect(location("photo-42") == nil)
            #expect(await repository.state().unsent.map(\.changeId) == [changeId])
        case "saved":
            try await repository.resend(changeId)
            #expect(server.writeLog.count == writes)
            #expect(location("photo-42") == spot && location("photo-43") == spot)
            #expect(await repository.state().unsent.isEmpty)
        default:
            try await repository.resend(changeId)
            #expect(server.writeLog.count == writes + 1)
            #expect(server.writeLog.last?.bodyData == server.writeLog.first?.bodyData)
            #expect(location("photo-42") == spot && location("photo-43") == spot)
            #expect(await repository.state().unsent.isEmpty)
        }
    }

    /// 표시가 없어도 모든 사진의 `location_override`에 좌표를 쓰는 본문만 빈 칸 채우기로 본다. 비우는 본문(되돌리기 모양)과
    /// 좌표 없는 사진이 섞인 본문은 전처럼 그대로 다시 보낸다.
    @Test func placeFillShapeNeedsCoordinatesForEveryPhoto() throws {
        func change(_ sets: [[String: Any]]) throws -> PendingChange {
            let items = sets.enumerated().map { ["id": "photo-\($0.offset)", "set": $0.element] as [String: Any] }
            let body = try JSONSerialization.data(withJSONObject: ["change_id": "c", "photos": items])
            return PendingChange(
                changeId: "c", method: .patch, path: "/photos", body: body, photoIds: Set(items.map { $0["id"] as! String }), savedAt: .now
            )
        }
        let point: [String: Any] = ["location_override": ["lat": 33.46, "lng": 126.3], "place_name": "애월"]
        #expect(try change([point, point]).fillsEmptyLocationByShape)
        #expect(try !change([["location_override": NSNull(), "place_name": NSNull()]]).fillsEmptyLocationByShape)
        #expect(try !change([point, ["favorite": true]]).fillsEmptyLocationByShape)
        #expect(try !change([["place_name": "애월"]]).fillsEmptyLocationByShape)
    }

    /// 답만 끊겼고 실은 저장된 변경을 다시 보내도 서버에서 두 번 바뀌지 않는다.
    @Test func resendingAChangeThatReachedTheServerChangesNothingMore() async throws {
        let server = try WriteServer()
        server.setMode { _, write in write <= 3 ? .saveThenDrop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)

        try await repository.resend(changeId)

        #expect(server.appliedCount == 1)
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 켜기(A)가 답 없이 저장된 뒤 끄기(B)를 골라 B가 A의 id로 남았다. 다시 보내면 서버가 `change_id_reused`로 답한다.
    /// 그때 B를 지우면 사용자의 마지막 선택이 사라지고 서버에는 A가 남는다. 새 id로 B를 한 번 더 보낸다.
    @Test func resendOfAChoiceLeftUnderAnEarlierIdSendsItWithANewId() async throws {
        let server = try WriteServer()
        server.setMode { _, write in
            switch write {
            case 1...3: .saveThenDrop
            case 4...6: .drop
            default: .normal
            }
        }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let first = try await leaveUnsentFavorite(repository)
        await #expect(throws: APIError.self) {
            try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(await repository.state().unsent.map(\.changeId) == [first])

        try await repository.resend(first)

        let resent = Array(server.writeLog.dropFirst(6))
        #expect(resent.count == 2)
        #expect(resent.first?.json["change_id"] as? String == first)
        #expect(resent.last?.json["change_id"] as? String != first)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 다시 보내도 닿지 못하면 파일을 그대로 두고 알린다. 서버가 거절하면 파일을 지우고 그 오류를 알린다.
    @Test func failedResendKeepsTheFileButRejectionRemovesIt() async throws {
        let server = try WriteServer()
        let phase = HitCount()
        server.setMode { _, _ in
            switch phase.value {
            case 0: .drop
            case 1: .reply(409, #"{"error":"photo_purging","photo_ids":["photo-02"]}"#)
            default: .normal
            }
        }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) { try await repository.resend(changeId) }
        #expect(await repository.state().unsent.map(\.changeId) == [changeId])

        phase.add()
        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-02"])) { try await repository.resend(changeId) }
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 끝난 기준: 버리면 보내지 않고, 그 사진의 다음 쓰기가 다시 열린다. 버린 것은 되살릴 수 있다.
    @Test func discardReopensThePhotoAndCanBeKeptAgain() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)
        down.add()
        let writes = server.writeLog.count

        // 버리기 전에는 같은 사진의 다른 변경을 막는다.
        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.editPhotos(["photo-02": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        let discarded = try #require(try await repository.discard(changeId))
        #expect(server.writeLog.count == writes)
        #expect(await repository.state().unsent.isEmpty)

        try await repository.keep(discarded)
        #expect(await repository.state().unsent.map(\.changeId) == [changeId])

        _ = try await repository.discard(changeId)
        _ = try await repository.editPhotos(["photo-02": PhotoEdits(placeDetail: .set("한림읍"))], confirmedCount: nil, changeId: PhotoChange.newId())
        // 버린 즐겨찾기는 보내지 않았고, 다음 쓰기는 막히지 않고 저장됐다.
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
        #expect(server.photos.first { $0.id == "photo-02" }?.placeDetail == "한림읍")
    }

    /// 버린 뒤에 서버가 다른 변경을 받았으면 되살리지 않는다. 되살린 옛 변경을 보내면 그 뒤의 변경을 덮는다.
    @Test func discardedChangeIsNotKeptAfterAnotherChangeWasSaved() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)
        down.add()
        let discarded = try #require(try await repository.discard(changeId))

        _ = try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil, changeId: PhotoChange.newId())

        await #expect(throws: DiscardedChangeOutdated()) { try await repository.keep(discarded) }
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 서버에 닿았는데 답만 잃은 쓰기도 저장됐을 수 있다. 그 뒤에는 버린 변경을 되살리지 않는다.
    @Test func discardedChangeIsNotKeptAfterAWriteWhoseAnswerWasLost() async throws {
        let server = try WriteServer()
        let phase = HitCount()
        server.setMode { _, _ in phase.value == 0 ? .drop : .saveThenDrop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)
        phase.add()
        let discarded = try #require(try await repository.discard(changeId))

        await #expect(throws: APIError.self) {
            try await repository.editPhotos(favoriteOn("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
        }

        #expect(server.photos.first { $0.id == "photo-03" }?.favorite == true)
        await #expect(throws: DiscardedChangeOutdated()) { try await repository.keep(discarded) }
    }

    /// 변경 id가 없는 쓰기(되돌리기)도 서버의 값을 바꾼다. 그 뒤에는 버린 변경을 되살리지 않는다.
    @Test func discardedChangeIsNotKeptAfterAnUndo() async throws {
        let server = try WriteServer()
        server.setMode { _, write in (2...4).contains(write) ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let saved = try await repository.editPhotos(favoriteOn("photo-03"), confirmedCount: nil, changeId: PhotoChange.newId())
        let changeId = try await leaveUnsentFavorite(repository)
        let discarded = try #require(try await repository.discard(changeId))

        _ = try await repository.undoChange(id: try #require(saved.id), confirmedCount: nil)

        await #expect(throws: DiscardedChangeOutdated()) { try await repository.keep(discarded) }
    }

    /// 같은 사진에 먼저 남은 변경이 있으면 나중 것을 먼저 보내지 않는다. 순서가 바뀌면 앞의 값이 나중 값을 덮는다.
    @Test func resendWaitsForTheEarlierChangeOfTheSamePhoto() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let earlier = try patch("photo-02", favorite: true, savedAt: Date(timeIntervalSince1970: 1))
        let later = try patch("photo-02", favorite: false, savedAt: Date(timeIntervalSince1970: 2))
        try store.save(earlier)
        try store.save(later)
        let repository = makeRepository(host: host)

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) { try await repository.resend(later.changeId) }
        #expect(server.writeLog.isEmpty)

        try await repository.resend(earlier.changeId)
        try await repository.resend(later.changeId)
        #expect(server.photos.first { $0.id == "photo-02" }?.favorite == false)
    }

    /// 보내는 중인 변경은 아직 실패하지 않아 목록에 보이지 않는다.
    @Test func changeBeingSentIsNotListed() async throws {
        let server = try WriteServer()
        let gate = Gate()
        let host = FakeServer.start { request in
            guard request.httpMethod == "PATCH" else { return server.handle(request) }
            return .later { _ = await gate.enter(); return server.handle(request) }
        }
        let repository = makeRepository(host: host)
        let sending = Task { try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId()) }
        await gate.waitForCalls(1)

        #expect(await repository.state().unsent.isEmpty)
        #expect(!pendingFiles(host).isEmpty)

        await gate.open(1)
        _ = try await sending.value
        #expect(await repository.state().unsent.isEmpty)
    }

    /// 목록을 열 때 이미 들어간 변경은 뺀다. 사진이 없는 변경(아무 사진에도 붙지 않은 임시 태그 지우기)도 빠진다.
    /// 사진으로 줄을 세우는 정리(`settle`)는 이 변경을 만나지 못해서, 이 길이 없으면 목록에 계속 남는다.
    @Test func appliedChangesAreDroppedBeforeListing() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let tagRemoval = PendingChange(
            changeId: PhotoChange.newId(), method: .post, path: "/temporary-tags/remove",
            body: try JSONSerialization.data(withJSONObject: ["tags": [["id": "tag-already-gone", "photo_ids": []]]]),
            photoIds: [], savedAt: Date(timeIntervalSince1970: 1)
        )
        let notApplied = try patch("photo-02", favorite: true, savedAt: Date(timeIntervalSince1970: 2))
        let applied = try patch("photo-03", favorite: false, savedAt: Date(timeIntervalSince1970: 3))
        // 같은 글의 메모가 이미 있어도 새 메모를 더하는 변경은 값으로 짐작하지 않고 남긴다.
        let memo = try #require(server.seedMemo)
        let memoAdd = PendingChange(
            changeId: PhotoChange.newId(), method: .post, path: "/memos",
            body: try JSONSerialization.data(withJSONObject: ["photo_id": memo.targetId, "body": memo.body]),
            photoIds: [memo.targetId], savedAt: Date(timeIntervalSince1970: 4)
        )
        for change in [tagRemoval, notApplied, applied, memoAdd] { try store.save(change) }
        let repository = makeRepository(host: host)

        try await repository.dropApplied()

        #expect(await repository.state().unsent.map(\.changeId) == [notApplied.changeId, memoAdd.changeId])
        #expect(server.writeLog.isEmpty)
    }

    /// 읽지 못한 파일은 모든 쓰기를 막는다. 치우면 다시 쓸 수 있고, 파일은 지우지 않고 남는다.
    @Test func unreadableFileIsSetAsideNotDeleted() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let name = "\(PhotoChange.newId()).json"
        try Data("{".utf8).write(to: store.directory.appending(path: name))
        let repository = makeRepository(host: host)
        #expect(await repository.state().unreadableFile == name)

        try await repository.setAsideUnreadable(fileName: name)

        #expect(await repository.state().unreadableFile == nil)
        #expect(pendingFiles(host).contains { $0.hasPrefix("\(name).unreadable-") })
        _ = try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
    }

    /// 서버 주소가 바뀌면 남은 변경을 새 서버로 보내지 않는다. 사진 id가 같아도 다른 사진이다. 파일은 지우지 않고 치운다.
    @Test func changesLeftForAnotherServerAreSetAsideNotSent() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let left = try patch("photo-02", favorite: true, savedAt: .now)
        try store.save(left)
        #expect(await makeRepository(host: host).state().unsent.map(\.changeId) == [left.changeId])

        let other = try WriteServer()
        let otherHost = FakeServer.start(other.handle)
        let moved = makeRepository(host: otherHost, pending: store)

        #expect(await moved.state().unsent.isEmpty)
        #expect(pendingFiles(host).contains { $0.hasPrefix("\(left.changeId).json.other-server-") })
        _ = try await moved.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(other.writeLog.count == 1)
    }

    /// 옛 서버의 파일을 치우지 못하면 그 파일을 보이지도 보내지도 않고, 어떤 쓰기도 막는다.
    /// 그대로 두면 새 서버의 같은 id 사진으로 다시 보내거나, 새 서버에 없는 사진이라 들어간 것으로 보고 지운다.
    @Test func changesThatCannotBeSetAsideBlockEveryWrite() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let left = try patch("photo-02", favorite: true, savedAt: .now)
        try store.save(left)
        _ = await makeRepository(host: host).state()
        let path = store.directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }

        let other = try WriteServer()
        let moved = makeRepository(host: FakeServer.start(other.handle), pending: store)

        let state = await moved.state()
        #expect(state.unreadableFile == "\(left.changeId.lowercased()).json")
        #expect(state.unsent.isEmpty)
        await #expect(throws: PendingChangesUnreadable.self) { try await moved.resend(left.changeId) }
        await #expect(throws: PendingChangesUnreadable.self) { try await moved.dropApplied() }
        await #expect(throws: PendingChangesUnreadable.self) {
            try await moved.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(other.writeLog.isEmpty)
        #expect(pendingFiles(host) == ["\(left.changeId.lowercased()).json"])
    }

    /// 적어 둔 서버 주소를 읽지 못하면 없는 것으로 보지 않는다. 없는 것으로 보면 옛 서버의 파일을 그대로 둔 채
    /// 새 주소를 적어, 옛 변경이 새 서버의 같은 id 사진으로 간다.
    @Test func unreadableServerMarkerBlocksEveryWrite() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let left = try patch("photo-02", favorite: true, savedAt: .now)
        try store.save(left)
        _ = await makeRepository(host: host).state()
        let marker = store.directory.deletingLastPathComponent().appending(path: "\(store.directory.lastPathComponent).server")
        let path = marker.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }

        let other = try WriteServer()
        let moved = makeRepository(host: FakeServer.start(other.handle), pending: store)

        let state = await moved.state()
        #expect(state.unsent.isEmpty)
        #expect(state.isServerUnconfirmed)
        await #expect(throws: PendingChangesServerUnconfirmed()) { try await moved.resend(left.changeId) }
        await #expect(throws: PendingChangesServerUnconfirmed()) {
            try await moved.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }
        #expect(other.writeLog.isEmpty)
        #expect(pendingFiles(host) == ["\(left.changeId.lowercased()).json"])
    }

    /// HTML로 온 401은 읽지 못한 답이어도 서버가 내용을 보지 않은 것이라 파일을 남긴다.
    @Test func htmlRefusalKeepsTheFile() async throws {
        let server = try WriteServer()
        let phase = HitCount()
        server.setMode { _, _ in phase.value == 0 ? .drop : .reply(401, "<html>Unauthorized</html>") }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)

        phase.add()
        await #expect(throws: APIError.invalidResponse(status: 401)) { try await repository.resend(changeId) }
        #expect(await repository.state().unsent.map(\.changeId) == [changeId])
    }

    /// 적어 둔 서버 주소가 깨져(UTF-8이 아님) 다시 읽어도 안 풀리면, 사용자가 치울 수 있다.
    /// 어느 서버의 변경인지 모르니 남은 변경도 보내지 않고 함께 옆에 둔다. 파일은 지우지 않는다.
    @Test func brokenServerMarkerCanBeSetAsideWithoutSendingTheChanges() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let store = pendingStore(host: host)
        let left = try patch("photo-02", favorite: true, savedAt: .now)
        try store.save(left)
        _ = await makeRepository(host: host).state()
        let marker = store.directory.deletingLastPathComponent().appending(path: "\(store.directory.lastPathComponent).server")
        try Data([0xFF, 0xFE, 0x00]).write(to: marker)
        let repository = makeRepository(host: host)

        let state = await repository.state()
        #expect(state.brokenServerMarker == 1)
        #expect(state.isBlocked && state.unsent.isEmpty)
        await #expect(throws: PendingChangesServerMarkerBroken(pendingCount: 1)) {
            try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        }

        try await repository.setAsideBrokenServerMarker()

        let after = await repository.state()
        #expect(after.brokenServerMarker == nil && !after.isBlocked && after.unsent.isEmpty)
        #expect(pendingFiles(host).contains { $0.hasPrefix("\(left.changeId).json.unknown-server-") })
        #expect(try String(contentsOf: marker, encoding: .utf8) == "http://\(host)")
        #expect(server.writeLog.isEmpty)
        _ = try await repository.editPhotos(favoriteOn("photo-02"), confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(server.writeLog.count == 1)
    }

    /// 읽을 수 있는 주소 표시는 치우지 않는다. 남은 변경이 보내지 못한 채 옆으로 가면 안 된다.
    @Test func readableServerMarkerIsNotSetAside() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .drop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)

        try await repository.setAsideBrokenServerMarker()

        #expect(await repository.state().unsent.map(\.changeId) == [changeId])
    }

    /// 서버에 닿지 못해 받아 둔 목록을 보이면 알리고, 다시 연결하면 알림이 사라진다.
    @Test func savedLibraryIsReportedUntilReconnected() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap(server.handle))
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()
        #expect(await repository.state().isShowingSaved == false)

        power.isDown = true
        _ = try await repository.allPhotosAfterFetching()
        #expect(await repository.state().isShowingSaved)
        #expect(await repository.state().isRefused == false)
        await #expect(throws: APIError.self) { try await repository.reconnect() }

        power.isDown = false
        try await repository.reconnect()
        #expect(await repository.state().isShowingSaved == false)
    }

    /// 서버에 닿았는데 목록을 거절하면(401) 닿지 못했다고 하지 않는다. 연결을 확인하라는 안내가 틀린다.
    @Test func refusedListIsNotReportedAsUnreachable() async throws {
        let server = try WriteServer()
        let refusing = HitCount()
        let host = FakeServer.start { request in
            refusing.value > 0 ? .json(401, #"{"error":"unauthorized"}"#) : server.handle(request)
        }
        let repository = makeRepository(host: host)
        _ = try await repository.allPhotos()

        refusing.add()
        _ = try await repository.allPhotosAfterFetching()

        let state = await repository.state()
        #expect(state.isShowingSaved && state.isRefused)
        #expect(await ServerNotices.savedMessage(state, reconnectFailed: false) == ServerNotices.refusedMessage)
    }

    /// 서버를 처음부터 받지 못해 보일 목록이 없으면 화면의 "다시 시도"가 맡는다. 아래 알림은 띄우지 않는다.
    @Test func nothingSavedIsNotReportedAsSaved() async throws {
        let power = ServerSwitch()
        power.isDown = true
        let server = try WriteServer()
        let repository = makeRepository(host: FakeServer.start(power.wrap(server.handle)))
        _ = try? await repository.allPhotos()
        #expect(await repository.state().isShowingSaved == false)
    }
}

@MainActor
struct PendingChangesTextTests {
    @Test func summaryNamesWhatChanges() throws {
        let trash = PendingChange(
            changeId: "a", method: .post, path: "/photos/trash", body: Data(), photoIds: ["p1", "p2"], savedAt: .now
        )
        #expect(trash.summary == "휴지통으로 보내기")
        let naming = PendingChange(
            changeId: "b", method: .post, path: "/faces/name", body: Data(), photoIds: ["face:f1", "p1"], savedAt: .now
        )
        #expect(naming.summary == "얼굴에 이름 붙이기")
        let unnaming = PendingChange(
            changeId: "c", method: .post, path: "/faces/unname", body: Data(), photoIds: ["face:f1", "person:t1", "p1"], savedAt: .now
        )
        #expect(unnaming.summary == "얼굴에서 이름 떼기")
        #expect(unnaming.photoCount == 1)
        // 순서를 정하는 얼굴 키는 사진 수에 넣지 않는다.
        #expect(naming.photoCount == 1)
        #expect(try patch("p1", favorite: true, savedAt: .now).summary == "즐겨찾기 바꾸기")
        for (path, text) in [("/photos/live-off", "라이브 끄기"), ("/photos/live-on", "라이브 다시 켜기")] {
            let live = PendingChange(changeId: "d", method: .post, path: path, body: Data(), photoIds: ["p1"], savedAt: .now)
            #expect(live.summary == text)
        }
        // 장소 빌려 오기는 위치와 두 이름을 모두 값으로 보낸다. 위치만 바꾸거나 지우는 변경은 넓은 이름이다.
        let location = #"{"lat":33.463,"lng":126.309}"#
        for (set, text) in [
            (#"{"location_override":\#(location),"place_name":"애월","place_detail":"애월읍 · 제주"}"#, "장소 빌려 오기"),
            (#"{"location_override":\#(location)}"#, "위치 바꾸기"),
            (#"{"location_override":null,"place_name":null,"place_detail":null}"#, "위치 바꾸기"),
        ] {
            let body = Data(#"{"change_id":"e","photos":[{"id":"p1","set":\#(set)}]}"#.utf8)
            let edit = PendingChange(changeId: "e", method: .patch, path: "/photos", body: body, photoIds: ["p1"], savedAt: .now)
            #expect(edit.summary == text)
        }
        let several = PendingChange(changeId: "c", method: .post, path: "/photos/trash", body: Data(),
                                    photoIds: Set((0..<1_200).map { "p\($0)" }), savedAt: .now)
        #expect(PendingChangesSheet.discardQuestion(several) == "사진 1,200장의 휴지통으로 보내기 변경을 보내지 않고 버릴까요?")
    }

    /// 메모, 링크를 더하거나 고치는 변경만 폰에서 쓴 글을 보인다. 지우기와 다른 변경은 보이지 않는다.
    @Test func writtenTextShowsMemoAndLink() {
        func change(_ method: APIClient.Method, _ path: String, _ json: String) -> PendingChange {
            PendingChange(changeId: "w", method: method, path: path, body: Data(json.utf8), photoIds: ["p1"], savedAt: .now)
        }
        #expect(change(.patch, "/memos/m1", #"{"change_id":"w","body":"긴 메모"}"#).writtenText == "긴 메모")
        #expect(change(.post, "/memos", #"{"change_id":"w","photo_id":"p1","body":"새 메모"}"#).writtenText == "새 메모")
        #expect(change(.post, "/memos/m1/remove", #"{"change_id":"w"}"#).writtenText == nil)
        let link = #"{"change_id":"w","url":"https://example.com/a","label":"글","app":null}"#
        #expect(change(.patch, "/links/l1", link).writtenText == "글\nhttps://example.com/a")
        let bare = #"{"change_id":"w","photo_id":"p1","url":"https://example.com/a","label":null,"app":null}"#
        #expect(change(.post, "/links", bare).writtenText == "https://example.com/a")
        #expect(change(.post, "/photos/trash", #"{"change_id":"w","photo_ids":["p1"]}"#).writtenText == nil)
    }

    /// 오류 문구는 무엇을 다시 하면 되는지 말한다.
    @Test func failureTextSaysWhatToDoNext() {
        #expect(ConfirmedSave.reason(for: LibraryOutdated()) == ConfirmedSave.outdatedMessage)
        #expect(ConfirmedSave.reason(for: PhotoRepositoryError.pendingChangeNotSent(["p"])) == ConfirmedSave.pendingMessage)
        #expect(ConfirmedSave.reason(for: APIError.unreachable(.cannotConnectToHost)) == ConfirmedSave.unreachableMessage)
        #expect(ConfirmedSave.reason(for: APIError.server(status: 503, code: "x")) == ConfirmedSave.unreachableMessage)
        #expect(ConfirmedSave.reason(for: PhotoRepositoryError.folderNameTaken) == nil)

        #expect(PendingChangesForm.resendFailure(APIError.unreachable(.timedOut)).contains("다시 보내 주세요"))
        #expect(PendingChangesForm.resendFailure(PhotoRepositoryError.pendingChangeNotSent(["p"])).contains("위의 것을 먼저"))
        #expect(PendingChangesForm.resendFailure(PhotoRepositoryError.photoPurging(["p"])).contains("목록에서 뺐어요"))
        // 새 id 파일을 저장하지 못했거나 목록이 계속 바뀌어 받지 못하면 파일이 남는다. 뺐다고 하지 않는다.
        #expect(PendingChangesForm.resendFailure(CocoaError(.fileWriteOutOfSpace)).contains("그대로 있어요"))
        #expect(PendingChangesForm.resendFailure(ListChanged()).contains("그대로 있어요"))
        #expect(PendingChangesForm.resendFailure(PendingChangesServerUnconfirmed()).contains("다시 확인"))
        // 앞에 선 프록시가 HTML로 401, 429를 주면 본문을 읽지 못해도 서버가 내용을 보지 않은 것이라 파일이 남는다.
        let refused = PendingChangesForm.resendFailure(APIError.server(status: 429, code: "rate_limited"))
        #expect(PendingChangesForm.resendFailure(APIError.invalidResponse(status: 401)) == refused)
        #expect(PendingChangesForm.resendFailure(APIError.invalidResponse(status: 429)) == refused)
        #expect(PendingChangesForm.resendFailure(APIError.invalidResponse(status: 400)).contains("목록에서 뺐어요"))
        // 깨진 서버 주소 표시는 다시 확인해도 안 풀린다. 치우라고 하고, 화면의 쓰기는 남은 변경 때문이라고 알린다.
        #expect(PendingChangesForm.resendFailure(PendingChangesServerMarkerBroken(pendingCount: 1)).contains("치워 주세요"))
        #expect(ConfirmedSave.reason(for: PendingChangesServerMarkerBroken(pendingCount: 1)) == ConfirmedSave.pendingMessage)
        #expect(PendingChangesSheet.brokenServerMarkerText(1_200).contains("남은 변경 1,200개는"))
        #expect(!PendingChangesSheet.brokenServerMarkerText(0).contains("남은 변경 0개"))
    }

    @Test func savedTimeUsesThisPhonesClock() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let parts = Calendar.current.dateComponents([.month, .day, .hour, .minute], from: date)
        let expected = String(format: "%02d.%02d %02d:%02d", parts.month!, parts.day!, parts.hour!, parts.minute!)
        #expect(PendingChangesSheet.savedText(date) == expected)
    }
}

/// 버리기는 장 수를 보여주고 확인받은 뒤에만 한다. 시트를 닫기 전에는 되살릴 수 있다.
@MainActor
struct PendingChangesFormTests {
    @Test func discardNeedsConfirmationAndCanBeUndone() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = try await leaveUnsentFavorite(repository)
        let model = ServerStatusModel(connection: repository)
        let form = PendingChangesForm(model: model)
        await form.load()
        #expect(model.state.unsent.count == 1)

        // 확인 없이 버리지 않는다.
        await form.discard()
        #expect(model.state.unsent.count == 1)

        form.askDiscard(changeId)
        #expect(form.confirmingDiscard == changeId)
        await form.discard()
        #expect(model.state.unsent.isEmpty)
        #expect(form.discarded != nil)
        // 되살리기가 남은 동안 다른 것을 버리지 않는다. 버리면 앞의 것을 되살릴 수 없다.
        form.askDiscard(changeId)
        #expect(form.confirmingDiscard == nil)

        await form.undoDiscard()
        #expect(model.state.unsent.map(\.changeId) == [changeId])

        down.add()
        let reloads = model.reloads
        await form.resend(changeId)
        #expect(model.state.unsent.isEmpty)
        #expect(form.message == "보냈어요")
        // 저장된 값을 보이게 떠 있는 화면이 다시 읽는다.
        #expect(model.reloads == reloads + 1)
    }

    /// 다른 변경을 다시 보내면 버린 변경은 되살릴 수 없으니, 되살리기를 지우고 버리기를 다시 연다.
    @Test func resendingAnotherChangeEndsTheUndo() async throws {
        let server = try WriteServer()
        let down = HitCount()
        server.setMode { _, _ in down.value == 0 ? .drop : .normal }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let first = try await leaveUnsentFavorite(repository)
        let second = try await leaveUnsentFavorite(repository, photoId: "photo-03")
        down.add()
        let model = ServerStatusModel(connection: repository)
        let form = PendingChangesForm(model: model)
        await form.load()
        form.askDiscard(first)
        await form.discard()
        #expect(form.discarded != nil)

        await form.resend(second)

        #expect(form.discarded == nil)
        form.askDiscard(first)
        #expect(form.confirmingDiscard == first)
    }

    @Test func reconnectReloadsScreensOnlyWhenItWorks() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let repository = makeRepository(host: FakeServer.start(power.wrap(server.handle)))
        _ = try await repository.allPhotos()
        power.isDown = true
        _ = try await repository.allPhotosAfterFetching()
        let model = ServerStatusModel(connection: repository)
        await model.refresh()
        #expect(model.state.isShowingSaved)

        await model.reconnect()
        #expect(model.reconnectFailed && model.reloads == 0)

        power.isDown = false
        await model.reconnect()
        #expect(!model.reconnectFailed && model.reloads == 1)
        #expect(!model.state.isShowingSaved)
    }

    /// 앱으로 돌아올 때처럼 다른 읽기가 서버에 닿으면 알림과 함께 "다시 연결"이 사라진다.
    /// 그때도 떠 있는 화면이 다시 읽어야, 닿지 못하는 동안 비워 둔 썸네일 칸이 채워진다.
    @Test func anotherReadReachingServerReloadsScreensOnce() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let repository = makeRepository(host: FakeServer.start(power.wrap(server.handle)))
        _ = try await repository.allPhotos()
        power.isDown = true
        _ = try await repository.allPhotosAfterFetching()
        let model = ServerStatusModel(connection: repository)
        await model.refresh()
        #expect(model.state.isShowingSaved && model.reloads == 0)

        power.isDown = false
        _ = try await repository.allPhotos()
        await model.refresh()
        #expect(!model.state.isShowingSaved && model.reloads == 1)

        await model.refresh()
        #expect(model.reloads == 1)
    }
}

private func pendingFiles(_ host: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []
}

extension WriteServer {
    /// 사진에 붙은 첫 메모. 같은 글의 새 메모를 더하는 변경을 만들 때 쓴다.
    var seedMemo: Memo? { (try? MockLibrary.load())?.memos.first { $0.targetKind == .photo } }
}

/// 알림 화면이 듣기 시작하기 전에 온 상태 변화도 놓치지 않는다. 앱을 켜자마자 받아 둔 목록을 꺼낼 때 그렇다.
@MainActor
struct ServerStatusModelTests {
    @Test func stateChangedWhileStartingIsNotMissed() async throws {
        let server = try WriteServer()
        let power = ServerSwitch()
        let repository = makeRepository(host: FakeServer.start(power.wrap(server.handle)))
        _ = try await repository.allPhotos()
        let model = ServerStatusModel(connection: repository)
        let observing = Task { await model.observe() }
        defer { observing.cancel() }

        power.isDown = true
        _ = try await repository.allPhotosAfterFetching()

        let deadline = ContinuousClock.now + .seconds(5)
        while !model.state.isShowingSaved, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(model.state.isShowingSaved)
    }
}

extension PendingChangesTextTests {
    @Test func cardShowsHowManyPhotos() throws {
        let change = try patch("p1", favorite: true, savedAt: Date(timeIntervalSince1970: 0))
        #expect(PendingChangesSheet.metaText(change).hasPrefix("1장 · "))
        let noPhoto = PendingChange(changeId: "x", method: .post, path: "/temporary-tags/remove", body: Data(), photoIds: [], savedAt: .now)
        #expect(!PendingChangesSheet.metaText(noPhoto).contains("장"))
    }
}
