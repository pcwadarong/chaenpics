import Foundation
import Testing
@testable import Chaenpics

/// 목록은 시드를 주고, 쓰기는 시험이 정한 답을 차례로 준다. 받은 쓰기 요청을 남긴다. 인물 쓰기 시험(`HTTPPeopleWriteTests`)도 쓴다.
final class AttachmentServer: @unchecked Sendable {
    private let lock = NSLock()
    private var seed: SeedServer
    private var revision = 1
    private var replies: [String: [FakeServer.Reply]] = [:]
    private var writes: [URLRequest] = []
    var isDown = false

    /// nil이면 `/sync`가 없는 옛 서버처럼 404를 준다.
    private var sync: FakeSync?

    init() throws { seed = try SeedServer() }

    func serveSync() { lock.withLock { if sync == nil { sync = FakeSync() } } }

    var writeLog: [URLRequest] { lock.withLock { writes } }

    func on(_ method: String, _ path: String, _ answers: FakeServer.Reply...) {
        lock.withLock { replies["\(method) \(path)", default: []] += answers }
    }

    /// 다른 기기가 바꾼 것처럼 목록을 바꾼다. `revision`도 바뀐다.
    func change(_ edit: (inout MockLibrary) -> Void) {
        lock.withLock {
            edit(&seed.library)
            revision += 1
        }
    }

    func setDown(_ down: Bool) { lock.withLock { isDown = down } }

    func handle(_ request: URLRequest) -> FakeServer.Reply {
        lock.withLock {
            if isDown { return .drop(.cannotConnectToHost) }
            if sync != nil, request.path == "/sync" { return sync!.reply(request, seed: seed) }
            if sync != nil, request.path == "/faces/embeddings" { return FakeSync.embeddings(request, seed: seed) }
            guard request.httpMethod != "GET" else { return seed.reply(request, revision: "r\(revision)") }
            writes.append(request)
            let key = "\(request.httpMethod ?? "") \(request.path)"
            guard var queue = replies[key], !queue.isEmpty else { return .json(404, #"{"error":"route_not_found"}"#) }
            let answer = queue.removeFirst()
            replies[key] = queue
            return answer
        }
    }
}

/// `APIClient`가 보내는 모양(snake_case, 초까지의 UTC)으로 만든 답.
private func ok(_ object: [String: Any]) -> FakeServer.Reply { reply(200, object) }

private func reply(_ status: Int, _ object: [String: Any]) -> FakeServer.Reply {
    .json(status, String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
}

private func encoded(_ value: some Encodable) -> Any {
    try! JSONSerialization.jsonObject(with: APIClient.encoder.encode(value), options: .fragmentsAllowed)
}

private func emptyCache() -> LibraryCache {
    LibraryCache(directory: URL.temporaryDirectory.appending(path: "AttachmentCache-\(UUID().uuidString)", directoryHint: .isDirectory))
}

private func pendingFiles(_ host: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []
}

private func body(_ request: URLRequest) -> NSDictionary { request.json as NSDictionary }

@Suite(.timeLimit(.minutes(1)))
struct HTTPAttachmentWriteTests {
    /// 끝난 기준: 태그, 메모, 링크, 정리 화면의 요청이 서버의 모양대로 나가고, 서버가 꺼진 채 앱을 다시 열어도 바뀐 값이 남는다.
    /// 다른 사진의 메모와 태그는 그대로다.
    @Test func writesGoOutAsTheServerExpectsAndSurviveRestartWhileServerIsDown() async throws {
        let server = try AttachmentServer()
        let seed = try SeedServer().library
        let host = FakeServer.start(server.handle)
        let cache = emptyCache()
        let repository = makeRepository(host: host, cache: cache)
        _ = try await repository.allPhotos()

        let createdAt = "2026-12-20T00:00:00Z"
        let newTag: [String: Any] = ["id": "tag-new", "kind": "topic", "name": "바람", "status": "temporary", "created_at": createdAt]
        server.on("POST", "/tags", reply(201, newTag))
        let tag = try await repository.createTag(name: "바람", kind: .topic)
        #expect(tag.id == "tag-new" && tag.status == .temporary)

        let tagChange = PhotoChange.newId()
        let attached = [PhotoTag(photoId: "photo-02", tagId: "tag-new")]
        server.on("PATCH", "/photo-tags", ok(["change_id": tagChange, "changed_count": 1, "photo_tags": encoded(attached)]))
        let tags = try await repository.editTags(["tag-new": true], of: ["photo-02"], confirmedCount: nil, changeId: tagChange)
        #expect(tags.id == tagChange && tags.changedCount == 1 && tags.photoTags == attached)

        let memoChange = PhotoChange.newId()
        let memo = Memo(id: "memo-new", targetKind: .photo, targetId: "photo-02", body: "바람이 셌다", updatedAt: .init(timeIntervalSince1970: 1_800_000_000))
        server.on("POST", "/memos", ok(["change_id": memoChange, "changed_count": 1, "memos": encoded([memo])]))
        let memos = try await repository.editMemo(.add(.photo("photo-02"), "바람이 셌다"), changeId: memoChange)
        #expect(memos.items == [memo])

        // photo-40의 하나뿐인 메모를 지운다. 답에는 남은 메모가 없어서, 받아 둔 목록에서 그 메모의 사진을 찾아 비운다.
        let removeChange = PhotoChange.newId()
        server.on("POST", "/memos/memo-1/remove", ok(["change_id": removeChange, "changed_count": 1, "memos": [Any]()]))
        _ = try await repository.editMemo(.remove("memo-1"), changeId: removeChange)

        let linkChange = PhotoChange.newId()
        let link = PhotoLink(id: "link-new", photoId: "photo-02", url: URL(string: "https://example.com/a%20b")!, label: nil, app: nil)
        server.on("POST", "/links", ok(["change_id": linkChange, "changed_count": 1, "links": encoded([link])]))
        let links = try await repository.editLink(
            .add(.photo("photo-02"), LinkContent(address: "https://example.com/a b", label: nil, app: nil)), changeId: linkChange
        )
        #expect(links.items == [link])

        let dismissed = DismissedCleanupItem.ID(kind: .screenshot, targetId: "photo-03")
        server.on("POST", "/cleanup/dismissed", ok(["dismissed_suggestion": [
            "kind": "screenshot", "target_id": "photo-03", "dismissed_at": "2026-12-21T00:00:00Z",
        ]]))
        try await repository.setDismissed(true, dismissed)

        let wave = try #require(seed.tags.first { $0.id == "tag-wave" })
        let waveUse = TagUse(tag: wave, photoIds: ["photo-54", "photo-51"])
        let removalChange = PhotoChange.newId()
        let leftTags = seed.photoTags.filter { ["photo-51", "photo-54"].contains($0.photoId) && $0.tagId != "tag-wave" }
        server.on("POST", "/temporary-tags/remove", ok([
            "change_id": removalChange, "changed_count": 2, "tags": [encoded(wave)], "photo_ids": ["photo-51", "photo-54"],
            "photo_tags": encoded(leftTags),
        ]))
        let deletion = try await repository.deleteTags([waveUse], changeId: removalChange)
        #expect(deletion.id == removalChange && deletion.photoIds == ["photo-51", "photo-54"])

        var calm = try #require(seed.tags.first { $0.id == "tag-calm" })
        calm.status = .fixed
        server.on("POST", "/temporary-tags/keep", ok(["tags": [encoded(calm)]]))
        #expect(try await repository.keepTags(["tag-calm"]) == [calm])

        // 서버가 받는 본문(api/README "라우트"). 없는 값은 보내지 않고, 링크의 비운 이름과 앱은 `null`이다.
        let writes = server.writeLog
        #expect(writes.map { "\($0.httpMethod!) \($0.path)" } == [
            "POST /tags", "PATCH /photo-tags", "POST /memos", "POST /memos/memo-1/remove", "POST /links",
            "POST /cleanup/dismissed", "POST /temporary-tags/remove", "POST /temporary-tags/keep",
        ])
        #expect(body(writes[0]) == ["kind": "topic", "name": "바람"])
        #expect(body(writes[1]) == [
            "change_id": tagChange, "photo_ids": ["photo-02"], "add_tag_ids": ["tag-new"], "remove_tag_ids": [String](),
        ])
        #expect(body(writes[2]) == ["change_id": memoChange, "photo_id": "photo-02", "body": "바람이 셌다"])
        #expect(body(writes[3]) == ["change_id": removeChange])
        #expect(body(writes[4]) == [
            "change_id": linkChange, "photo_id": "photo-02", "url": "https://example.com/a b", "label": NSNull(), "app": NSNull(),
        ])
        #expect(body(writes[5]) == ["kind": "screenshot", "target_id": "photo-03"])
        #expect(body(writes[6]) == [
            "change_id": removalChange, "confirmed_count": 2, "tags": [["id": "tag-wave", "photo_ids": ["photo-51", "photo-54"]]],
        ])
        #expect(body(writes[7]) == ["tag_ids": ["tag-calm"]])
        #expect(pendingFiles(host).isEmpty)

        server.setDown(true)
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        let savedTags = try await restarted.tags()
        #expect(savedTags.contains { $0.id == "tag-new" && $0.name == "바람" })
        #expect(!savedTags.contains { $0.id == "tag-wave" })
        #expect(savedTags.first { $0.id == "tag-calm" }?.status == .fixed)
        let savedPhotoTags = try await restarted.photoTags()
        #expect(savedPhotoTags.filter { $0.photoId == "photo-02" } == attached)
        #expect(!savedPhotoTags.contains { $0.tagId == "tag-wave" })
        // 바뀐 사진의 줄은 끝으로 옮겨 가므로 순서 말고 무엇이 남았는지만 본다.
        #expect(Set(savedPhotoTags.filter { $0.photoId != "photo-02" && $0.tagId != "tag-wave" })
            == Set(seed.photoTags.filter { $0.photoId != "photo-02" && $0.tagId != "tag-wave" }))
        let savedMemos = try await restarted.memos()
        #expect(savedMemos.filter { $0.targetId == "photo-02" } == [memo])
        #expect(!savedMemos.contains { $0.id == "memo-1" })
        #expect(savedMemos.filter { !["photo-02", "photo-40"].contains($0.targetId) }
            == seed.memos.filter { !["photo-02", "photo-40"].contains($0.targetId) })
        let savedLinks = try await restarted.links()
        #expect(savedLinks.filter { $0.photoId == "photo-02" } == [link])
        #expect(savedLinks.filter { $0.photoId != "photo-02" } == seed.links)
        #expect(try await restarted.dismissedCleanupItems().contains { $0.id == dismissed })
    }

    /// 답이 끊긴 태그 바꾸기는 같은 `change_id`와 같은 바이트로 다시 보내고, 답을 받으면 남긴 파일을 지운다.
    @Test func droppedTagEditIsResentWithTheSameBytes() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()
        server.on(
            "PATCH", "/photo-tags", .drop(.networkConnectionLost),
            ok(["change_id": changeId, "changed_count": 1, "photo_tags": encoded([PhotoTag(photoId: "photo-02", tagId: "tag-best")])])
        )

        let change = try await repository.editTags(["tag-best": true], of: ["photo-02"], confirmedCount: nil, changeId: changeId)

        let writes = server.writeLog
        #expect(writes.count == 2 && writes[0].bodyData == writes[1].bodyData)
        #expect(change.id == changeId)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 끝내 답을 못 받은 메모는 파일로 남고, 서버에 들어간 것을 확인하기 전에는 그 사진의 다음 메모를 보내지 않는다.
    /// 다른 기기에서 받아 보니 들어가 있으면 다음 메모를 보낸다. 같은 사진의 다른 메모가 엉뚱하게 덮이지 않는다.
    @Test func unansweredMemoHoldsTheNextMemoOfThatPhotoUntilTheServerHasIt() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.memos()
        let first = PhotoChange.newId()
        server.on("POST", "/memos", .drop(.networkConnectionLost), .drop(.networkConnectionLost), .drop(.networkConnectionLost))

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editMemo(.add(.photo("photo-02"), "처음 글"), changeId: first)
        }
        #expect(pendingFiles(host).count == 1)

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.editMemo(.add(.photo("photo-02"), "다음 글"), changeId: PhotoChange.newId())
        }
        // 다른 사진의 메모는 막지 않는다.
        server.on("POST", "/memos", ok(["change_id": PhotoChange.newId(), "changed_count": 1, "memos": [Any]()]))
        _ = try await repository.editMemo(.add(.photo("photo-03"), "다른 사진"), changeId: PhotoChange.newId())

        server.change { library in
            library.memos.append(Memo(id: "memo-late", targetKind: .photo, targetId: "photo-02", body: "처음 글", updatedAt: .now))
        }
        server.on("POST", "/memos", ok(["change_id": first, "changed_count": 1, "memos": [Any]()]))
        _ = try await repository.editMemo(.add(.photo("photo-02"), "다음 글"), changeId: PhotoChange.newId())

        let sent = try #require(server.writeLog.last)
        #expect(body(sent)["body"] as? String == "다음 글" && body(sent)["photo_id"] as? String == "photo-02")
        #expect(pendingFiles(host).isEmpty)
    }

    /// 같은 사진에 같은 글의 메모가 이미 있어도, 답을 못 받은 새 메모가 들어갔다고 보지 않는다.
    /// 들어갔다고 보면 서버에 없는 메모의 파일을 지우고 그 사진의 다음 쓰기를 보내, 실패로 알린 메모가 목록에서 사라진다.
    @Test func lostMemoIsNotTakenForAnEqualMemoThatWasAlreadyThere() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let memos = try await repository.memos()
        let existing = try #require(memos.first { $0.id == "memo-1" })
        server.on("POST", "/memos", .drop(.networkConnectionLost), .drop(.networkConnectionLost), .drop(.networkConnectionLost))

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editMemo(.add(existing.owner, existing.body), changeId: PhotoChange.newId())
        }
        let left = try #require(try pendingStore(host: host).all().first)
        #expect(left.attachmentIdsBefore?.contains("memo-1") == true)

        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-40"])) {
            try await repository.editMemo(.add(existing.owner, "다음 글"), changeId: PhotoChange.newId())
        }
        #expect(pendingFiles(host) == ["\(left.changeId).json"])
    }

    /// 서버는 주소를 다듬어 저장해서(점 경로, 따옴표, 한글 도메인) 보낸 주소와 다를 수 있다. 앱은 그 링크가 내 것인지
    /// 짐작하지 않고 남긴다. 사용자가 다시 보내면 서버가 같은 change_id로 답해 두 번 생기지 않고, 그 사진의 쓰기가 풀린다.
    @Test func lostLinkStoredInAnotherFormIsResolvedByResending() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.links()
        server.on("POST", "/links", .drop(.networkConnectionLost), .drop(.networkConnectionLost), .drop(.networkConnectionLost))
        let content = LinkContent(address: "https://한국.kr/a/../b?q='1'", label: "가게", app: nil)

        let changeId = PhotoChange.newId()
        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.editLink(.add(.photo("photo-02"), content), changeId: changeId)
        }
        #expect(pendingFiles(host).count == 1)

        server.change { library in
            let stored = URL(string: "https://xn--3e0b707e.kr/b?q=%271%27")!
            library.links.append(PhotoLink(id: "link-late", photoId: "photo-02", url: stored, label: "가게", app: nil))
        }
        await #expect(throws: PhotoRepositoryError.pendingChangeNotSent(["photo-02"])) {
            try await repository.editPhotos(["photo-02": PhotoEdits(favorite: true)], confirmedCount: nil, changeId: PhotoChange.newId())
        }

        server.on("POST", "/links", ok(["change_id": changeId, "changed_count": 1, "replayed": true, "links": [Any]()]))
        try await repository.resend(changeId)
        let resent = try #require(server.writeLog.last)
        #expect(resent.path == "/links" && body(resent)["change_id"] as? String == changeId)

        server.on("PATCH", "/photos", ok(["change_id": PhotoChange.newId(), "changed_count": 1, "photos": [Any]()]))
        _ = try await repository.editPhotos(["photo-02": PhotoEdits(favorite: true)], confirmedCount: nil, changeId: PhotoChange.newId())

        #expect(server.writeLog.last?.path == "/photos")
        #expect(pendingFiles(host).isEmpty)
    }

    /// 처음 보낸 요청이 받은 409는 원래 있던 태그라 그 태그를 담아 던진다(화면은 비슷한 이름으로 보인다).
    /// 답이 끊겨 다시 보낸 끝의 409는 앞의 시도가 만든 태그로 본다.
    @Test(arguments: [false, true])
    func takenTagNameDependsOnWhetherItWasResent(resent: Bool) async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let existing: [String: Any] = [
            "id": resent ? "tag-mine" : "tag-sea", "kind": "topic", "name": "바다", "status": "temporary", "created_at": "2026-12-20T00:00:00Z",
        ]
        let taken = reply(409, ["error": "tag_name_taken", "tag": existing])
        if resent {
            _ = try await repository.tags()
            server.on("POST", "/tags", .drop(.networkConnectionLost), taken)
            #expect(try await repository.createTag(name: "바다", kind: .topic).id == "tag-mine")
            // 앞 시도가 만든 태그도 받아 둔 목록에 넣어야, 서버에 닿지 못할 때 바로 붙인 태그가 빠지지 않는다.
            server.setDown(true)
            #expect(try await repository.tags().contains { $0.id == "tag-mine" })
        } else {
            server.on("POST", "/tags", taken)
            let error = await #expect(throws: PhotoRepositoryError.self) {
                try await repository.createTag(name: "바다", kind: .topic)
            }
            guard case .tagNameTaken(let tag)? = error else {
                Issue.record("tagNameTaken이 아니다: \(String(describing: error))")
                return
            }
            #expect(tag.id == "tag-sea")
        }
    }

    /// 묶음에서 지울 때 남길 사진을 같이 보낸다. 서버가 거절하면 하나도 버리지 않은 것이라, 앞에서 답이 끊겼어도
    /// "휴지통을 확인해 주세요"가 아니라 멈췄다고 알리고 묶음을 다시 보게 한다.
    @Test(arguments: [
        (#"{"error":"kept_photo_trashed","photo_ids":["photo-46"]}"#, "남기려던 사진이 그사이에 휴지통으로 갔거나 지워져서 멈췄어요. 닫고 묶음을 다시 확인해 주세요"),
        (#"{"error":"not_in_group","photo_ids":["photo-49"]}"#, "그사이에 묶음이 달라져서 아무것도 지우지 않았어요. 닫고 묶음을 다시 확인해 주세요"),
    ])
    @MainActor func groupTrashSendsTheKeptPhotoAndStopsWhenRefused(refusal: String, message: String) async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let photos = try await repository.allPhotos().filter { ["photo-45", "photo-47", "photo-48", "photo-49"].contains($0.id) }
        let editor = PhotoEditor(repository: repository)
        server.on("POST", "/photos/trash", .drop(.networkConnectionLost), .json(409, refusal))
        let form = BatchForm(target: BatchTarget(
            action: .trash, photos: photos,
            keptGroups: [KeptGroup(groupId: "group-1", keptPhotoId: "photo-46", photoIds: photos.map(\.id))]
        ), editor: editor)

        #expect(await form.save() == false)

        #expect(form.errorMessage == message)
        #expect(!form.isUncertain && !form.hasPhotosToChange)
        let sent = try #require(server.writeLog.last)
        #expect(body(sent)["keep_photo_id"] as? String == "photo-46")
        #expect(body(sent)["photo_ids"] as? [String] == ["photo-45", "photo-47", "photo-48", "photo-49"])
        #expect(pendingFiles(host).isEmpty)
    }

    /// 묶음 둘 이상이나 남길 사진까지 고른 묶음은 `kept_groups`로 보내고, 남길 사진이 없는 묶음은 null을 적는다.
    /// 옛 서버는 모르는 칸이라 400 invalid_body로 거절한다. 아무것도 지우지 않은 것이라 다시 보낼 것도 남기지 않는다.
    @MainActor @Test func severalGroupsGoAsKeptGroupsAndOldServerRefusalDeletesNothing() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let ids = ["photo-45", "photo-47", "photo-36", "photo-37"]
        let photos = try await repository.allPhotos().filter { ids.contains($0.id) }
        try #require(photos.count == ids.count)
        let editor = PhotoEditor(repository: repository)
        server.on("POST", "/photos/trash", .json(400, #"{"error":"invalid_body"}"#))
        let form = BatchForm(target: BatchTarget(
            action: .trash, photos: photos,
            keptGroups: [
                KeptGroup(groupId: "group-1", keptPhotoId: "photo-46", photoIds: ["photo-47", "photo-45"]),
                KeptGroup(groupId: "group-2", keptPhotoId: nil, photoIds: ["photo-36", "photo-37"]),
            ]
        ), editor: editor)

        #expect(await form.save() == false)

        #expect(form.errorMessage == "서버가 아직 여러 묶음을 한 번에 지우지 못해서 아무것도 지우지 않았어요. 묶음을 하나씩 골라 지워 주세요")
        #expect(!form.isUncertain && !form.hasPhotosToChange)
        let sent = body(try #require(server.writeLog.last))
        #expect(sent["keep_photo_id"] == nil)
        let groups = try #require(sent["kept_groups"] as? [[String: Any]])
        #expect(groups.count == 2)
        #expect(groups[0]["group_id"] as? String == "group-1")
        #expect(groups[0]["keep_photo_id"] as? String == "photo-46")
        #expect(groups[0]["photo_ids"] as? [String] == ["photo-45", "photo-47"])
        #expect(groups[1]["group_id"] as? String == "group-2")
        #expect(groups[1]["keep_photo_id"] is NSNull)
        #expect(groups[1]["photo_ids"] as? [String] == ["photo-36", "photo-37"])
        #expect(pendingFiles(host).isEmpty)
    }

    /// 남길 사진을 지울 목록에 넣은 요청은 보내지도, 디스크에 남기지도 않는다.
    @Test func keptPhotoAmongTrashedIsNeverSent() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)

        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.trashPhotos(["photo-46", "photo-47"], keeping: [.init(groupId: "group-1", keptPhotoId: "photo-46", photoIds: ["photo-46", "photo-47"])], confirmedCount: 2, changeId: PhotoChange.newId())
        }
        #expect(server.writeLog.isEmpty && pendingFiles(host).isEmpty)
    }
}

/// 답을 못 받은 변경이 서버에 들어갔는지 서버의 지금 값으로 본다(`ChangeSender.settle`).
struct PendingAttachmentTests {
    private static func change(
        _ method: APIClient.Method, _ path: String, _ json: [String: Any], before: [String]? = nil
    ) throws -> PendingChange {
        var change = PendingChange(
            changeId: PhotoChange.newId(), method: method, path: path,
            body: try JSONSerialization.data(withJSONObject: json), photoIds: [], savedAt: .now
        )
        change.attachmentIdsBefore = before
        return change
    }

    private static func library() throws -> HTTPLibrary {
        let seed = try SeedServer().library
        return HTTPLibrary(
            faces: [], hidden: [], dismissed: [], photoTags: seed.photoTags, memos: seed.memos, links: seed.links,
            similarMembers: [], similarGroups: [], tags: seed.tags, photos: seed.photos, trashed: [], folders: seed.folders, revision: "r1"
        )
    }

    @Test func appliedWhenTheServerAlreadyHasTheValue() throws {
        let library = try Self.library()
        let link = try #require(library.links.first { $0.id == "link-3" })
        let applied: [PendingChange] = [
            try Self.change(.patch, "/photo-tags", ["photo_ids": ["photo-51"], "add_tag_ids": ["tag-wave"], "remove_tag_ids": ["tag-food"]]),
            // 없어진 태그는 보내도 붙지 않는다.
            try Self.change(.patch, "/photo-tags", ["photo_ids": ["photo-02"], "add_tag_ids": ["tag-gone"], "remove_tag_ids": []]),
            // 남길 때 없던 메모가 같은 글로 생겼다.
            try Self.change(.post, "/memos", ["photo_id": "photo-40", "body": library.memos.first { $0.id == "memo-1" }!.body], before: []),
            try Self.change(.post, "/memos", ["day": "2026-10-02", "body": library.memos.first { $0.id == "memo-4" }!.body], before: []),
            // 완전히 지운 사진의 메모는 보내도 남지 않는다.
            try Self.change(.post, "/memos", ["photo_id": "photo-gone", "body": "글"]),
            try Self.change(.post, "/memos/memo-gone/remove", [:]),
            try Self.change(.post, "/links", [
                "photo_id": "photo-21", "url": link.url.absoluteString, "label": link.label ?? NSNull(), "app": link.app ?? NSNull(),
            ], before: []),
            try Self.change(.post, "/temporary-tags/remove", ["tags": [["id": "tag-gone", "photo_ids": []]]]),
        ]
        let notApplied: [PendingChange] = [
            try Self.change(.patch, "/photo-tags", ["photo_ids": ["photo-02"], "add_tag_ids": ["tag-wave"], "remove_tag_ids": []]),
            // 같은 글이 다른 사진에 있어도 이 사진에는 들어가지 않았다.
            try Self.change(.post, "/memos", ["photo_id": "photo-02", "body": library.memos.first { $0.id == "memo-1" }!.body], before: []),
            // 같은 글의 메모가 남길 때부터 있었다. 이번 메모가 들어갔는지는 모른다.
            try Self.change(.post, "/memos", ["photo_id": "photo-40", "body": library.memos.first { $0.id == "memo-1" }!.body], before: ["memo-1"]),
            try Self.change(.post, "/links", [
                "photo_id": "photo-21", "url": link.url.absoluteString, "label": link.label ?? NSNull(), "app": link.app ?? NSNull(),
            ], before: ["link-3"]),
            // 남길 때 있던 것을 적지 않은 옛 파일은 짐작하지 않는다. 사용자가 다시 보내면 서버가 같은 id로 답한다.
            try Self.change(.post, "/memos", ["photo_id": "photo-40", "body": library.memos.first { $0.id == "memo-1" }!.body]),
            try Self.change(.patch, "/memos/memo-1", ["body": "고친 글"]),
            try Self.change(.post, "/links/link-3/remove", [:]),
            try Self.change(.post, "/temporary-tags/remove", ["tags": [["id": "tag-wave", "photo_ids": ["photo-51"]]]]),
        ]
        #expect(library.photoTags.contains(PhotoTag(photoId: "photo-51", tagId: "tag-wave")))
        for change in applied { #expect(change.isApplied(in: library), "\(change.path)") }
        for change in notApplied { #expect(!change.isApplied(in: library), "\(change.path)") }
    }

    /// 서버는 받은 주소를 `URL.parse(...).href`로 바꿔 저장한다. 사용자가 적은 그대로와 비교하면 이미 고친 링크를
    /// 안 고쳤다고 보고, 그 사진의 다음 쓰기가 계속 막힌다. 더하기는 주소를 견주지 않는다(위 시험).
    @Test(arguments: [
        ("https://naver.com", "https://naver.com/", true),
        ("https://Naver.COM/a", "https://naver.com/a", true),
        ("HTTPS://naver.com:443", "https://naver.com/", true),
        ("http://naver.com:80/a?q=1", "http://naver.com/a?q=1", true),
        ("https://example.com/a b", "https://example.com/a%20b", true),
        ("https://naver.com:8443", "https://naver.com/", false),
        ("https://naver.com/A", "https://naver.com/a", false),
    ])
    func linkMatchesTheAddressTheServerStored(sent: String, stored: String, applied: Bool) throws {
        let link = PhotoLink(id: "link-x", photoId: "photo-02", url: try #require(URL(string: stored)), label: nil, app: nil)
        let seed = try Self.library()
        let library = HTTPLibrary(
            faces: [], hidden: [], dismissed: [], photoTags: [], memos: [], links: [link],
            similarMembers: [], similarGroups: [], tags: [], photos: seed.photos, trashed: [], folders: [], revision: "r1"
        )
        let edited = try Self.change(.patch, "/links/link-x", ["url": sent, "label": NSNull(), "app": NSNull()])
        #expect(edited.isApplied(in: library) == applied)
    }

    /// 이름과 앱이 비어 있는 링크는 그것만으로 내 것인지 가릴 수 없다. 다른 기기가 같은 사진에 주소만 적은 다른 링크를
    /// 더했으면 내 링크가 들어갔다고 보지 않는다. 그렇게 보면 파일이 지워지고 내 주소는 서버에 끝내 없다.
    @Test func anotherAddressIsNotMyLostLink() throws {
        let seed = try Self.library()
        let theirs = PhotoLink(id: "link-other", photoId: "photo-02", url: try #require(URL(string: "https://other.example/")), label: nil, app: nil)
        let library = HTTPLibrary(
            faces: [], hidden: [], dismissed: [], photoTags: [], memos: [], links: [theirs],
            similarMembers: [], similarGroups: [], tags: [], photos: seed.photos, trashed: [], folders: [], revision: "r1"
        )
        let mine = try Self.change(.post, "/links", ["photo_id": "photo-02", "url": "https://mine.example", "label": NSNull(), "app": NSNull()], before: [])
        let same = try Self.change(.post, "/links", ["photo_id": "photo-02", "url": "https://other.example", "label": NSNull(), "app": NSNull()], before: [])
        #expect(!mine.isApplied(in: library))
        #expect(same.isApplied(in: library))
    }

    /// 두 주소를 모두 읽지 못하면 같은 주소로 보지 않는다. 같다고 보면 고치지 못한 링크의 파일을 지운다.
    @Test func unreadableAddressesAreNotTheSame() {
        #expect(!PendingChange.isSameAddress("http://[a", "http://[b"))
        #expect(PendingChange.isSameAddress("https://naver.com", "https://naver.com/"))
    }
}
