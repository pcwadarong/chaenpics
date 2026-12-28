import Foundation
import Testing
@testable import Chaenpics

private func ok(_ object: [String: Any]) -> FakeServer.Reply { reply(200, object) }

private func reply(_ status: Int, _ object: [String: Any]) -> FakeServer.Reply {
    .json(status, String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self))
}

private func encoded(_ value: some Encodable) -> Any {
    try! JSONSerialization.jsonObject(with: APIClient.encoder.encode(value), options: .fragmentsAllowed)
}

private func pendingFiles(_ host: String) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []
}

private func body(_ request: URLRequest) -> NSDictionary { request.json as NSDictionary }

/// 시드의 사람(가짜 이름)과 얼굴로 만든 답. 서버의 `personChange`와 같은 모양이다.
private func personReply(
    _ changeId: PhotoChange.ID, tag: Chaenpics.Tag, faceIds: [Face.ID], photoIds: [Photo.ID], photoTags: [PhotoTag], merged: Chaenpics.Tag? = nil
) -> FakeServer.Reply {
    ok([
        "change_id": changeId, "changed_count": photoIds.count, "tag": encoded(tag), "face_ids": faceIds, "photo_ids": photoIds,
        "merged": merged.map { encoded($0) } ?? NSNull(), "merged_was_hidden": false, "photo_tags": encoded(photoTags), "undone": false,
    ])
}

@Suite(.timeLimit(.minutes(1)))
struct HTTPPeopleWriteTests {
    /// 끝난 기준: 인물 탭의 요청이 서버의 모양대로 나가고, 서버가 꺼진 채 앱을 다시 열어도 바뀐 이름, 얼굴, 합치기, 숨기기가 남는다.
    /// 이름을 붙이지 않은 얼굴과 다른 사람의 사진은 그대로다.
    @Test func writesGoOutAsTheServerExpectsAndSurviveRestartWhileServerIsDown() async throws {
        let server = try AttachmentServer()
        let seed = try SeedServer().library
        let host = FakeServer.start(server.handle)
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "PeopleCache-\(UUID().uuidString)", directoryHint: .isDirectory))
        let repository = makeRepository(host: host, cache: cache)
        _ = try await repository.faces()

        server.on("PATCH", "/people/tag-mom", ok(["id": "tag-mom", "kind": "person", "name": "엄마2", "status": "fixed"]))
        #expect(try await repository.renamePerson(id: "tag-mom", name: "엄마2").name == "엄마2")

        server.on("POST", "/people", reply(201, ["id": "tag-pet", "kind": "pet", "name": "보리", "status": "fixed"]))
        #expect(try await repository.createPet(name: "보리").id == "tag-pet")

        // face-a-1(photo-28)과 face-a-2(photo-29)에 새 이름을 붙인다. photo-28에는 다른 사람도 있다.
        let named = Chaenpics.Tag(id: "tag-sky", kind: .person, name: "하늘", status: .fixed)
        let nameChange = PhotoChange.newId()
        let namedTags = seed.photoTags.filter { ["photo-28", "photo-29"].contains($0.photoId) }
            + [PhotoTag(photoId: "photo-28", tagId: "tag-sky"), PhotoTag(photoId: "photo-29", tagId: "tag-sky")]
        server.on("POST", "/faces/name", personReply(
            nameChange, tag: named, faceIds: ["face-a-1", "face-a-2"], photoIds: ["photo-28", "photo-29"], photoTags: namedTags
        ))
        let naming = try await repository.nameFaces(["face-a-1", "face-a-2"], as: .new("하늘"), confirmedCount: 2, changeId: nameChange)
        #expect(naming.id == nameChange && naming.tag == named && naming.photoIds == ["photo-28", "photo-29"])

        // 지민(photo-24, photo-60)을 엄마에게 합친다.
        let jimin = try #require(seed.tags.first { $0.id == "tag-jimin" })
        let mom = Chaenpics.Tag(id: "tag-mom", kind: .person, name: "엄마2", status: .fixed)
        let mergeChange = PhotoChange.newId()
        let mergedTags = seed.photoTags.filter { ["photo-24", "photo-60"].contains($0.photoId) && $0.tagId != "tag-jimin" }
            + [PhotoTag(photoId: "photo-24", tagId: "tag-mom"), PhotoTag(photoId: "photo-60", tagId: "tag-mom")]
        server.on("POST", "/people/tag-jimin/merge", personReply(
            mergeChange, tag: mom, faceIds: ["face-jimin-1"], photoIds: ["photo-24", "photo-60"], photoTags: mergedTags, merged: jimin
        ))
        let merge = try await repository.mergePerson(id: "tag-jimin", into: "tag-mom", confirmedCount: 2, changeId: mergeChange)
        #expect(merge.merged == jimin && merge.photoIds == ["photo-24", "photo-60"])

        // 둘을 숨겼다가 하나를 다시 보이게 한다.
        let hiddenAt = "2026-12-21T00:00:00Z"
        server.on("POST", "/people/hidden", ok(["dismissed_suggestions": [
            ["kind": "hidden_face", "target_id": "face-b-1", "dismissed_at": hiddenAt],
            ["kind": "hidden_face", "target_id": "face-c-1", "dismissed_at": hiddenAt],
        ]]), ok(["dismissed_suggestions": [Any]()]))
        try await repository.setHidden(true, kind: .hiddenFace, targetIds: ["face-b-1", "face-c-1"])
        try await repository.setHidden(false, kind: .hiddenFace, targetIds: ["face-c-1"])

        let writes = server.writeLog
        #expect(writes.map { "\($0.httpMethod!) \($0.path)" } == [
            "PATCH /people/tag-mom", "POST /people", "POST /faces/name", "POST /people/tag-jimin/merge",
            "POST /people/hidden", "POST /people/hidden",
        ])
        #expect(body(writes[0]) == ["name": "엄마2"])
        #expect(body(writes[1]) == ["kind": "pet", "name": "보리"])
        #expect(body(writes[2]) == ["change_id": nameChange, "face_ids": ["face-a-1", "face-a-2"], "name": "하늘", "confirmed_count": 2])
        #expect(body(writes[3]) == ["change_id": mergeChange, "into": "tag-mom", "confirmed_count": 2])
        #expect(body(writes[4]) == ["kind": "hidden_face", "target_ids": ["face-b-1", "face-c-1"], "hidden": true])
        #expect(body(writes[5]) == ["kind": "hidden_face", "target_ids": ["face-c-1"], "hidden": false])
        #expect(pendingFiles(host).isEmpty)

        server.setDown(true)
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        let tags = try await restarted.tags()
        #expect(tags.first { $0.id == "tag-mom" }?.name == "엄마2")
        #expect(tags.contains { $0.id == "tag-pet" && $0.kind == .pet })
        #expect(tags.contains { $0.id == "tag-sky" })
        #expect(!tags.contains { $0.id == "tag-jimin" })
        let faces = Dictionary(uniqueKeysWithValues: try await restarted.faces().map { ($0.id, $0.tagId) })
        #expect(faces["face-a-1"] == "tag-sky" && faces["face-a-2"] == "tag-sky")
        #expect(faces["face-jimin-1"] == "tag-mom")
        // 고르지 않은 얼굴은 이름이 없는 그대로다.
        #expect(faces["face-a-3"] == .some(nil) && faces["face-b-1"] == .some(nil))
        let photoTags = Set(try await restarted.photoTags())
        #expect(photoTags.isSuperset(of: namedTags + mergedTags))
        #expect(!photoTags.contains { $0.tagId == "tag-jimin" })
        #expect(photoTags.filter { !["photo-24", "photo-28", "photo-29", "photo-60"].contains($0.photoId) }
            == Set(seed.photoTags.filter { !["photo-24", "photo-28", "photo-29", "photo-60"].contains($0.photoId) }))
        let hidden = try await restarted.dismissedSuggestions()
        #expect(hidden.map(\.targetId) == ["face-b-1"])
    }

    /// 답이 끊긴 이름 붙이기는 같은 `change_id`와 같은 바이트로 다시 보내고, 답을 받으면 남긴 파일을 지운다.
    @Test func droppedNamingIsResentWithTheSameBytes() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()
        server.on("POST", "/faces/name", .drop(.networkConnectionLost), personReply(
            changeId, tag: Chaenpics.Tag(id: "tag-mom", kind: .person, name: "엄마", status: .fixed), faceIds: ["face-c-1"],
            photoIds: ["photo-26"], photoTags: [PhotoTag(photoId: "photo-26", tagId: "tag-mom")]
        ))

        let change = try await repository.nameFaces(["face-c-1"], as: .existing("tag-mom"), confirmedCount: 1, changeId: changeId)

        let writes = server.writeLog
        #expect(writes.count == 2 && writes[0].bodyData == writes[1].bodyData)
        #expect(body(writes[0])["tag_id"] as? String == "tag-mom" && body(writes[0])["name"] == nil)
        #expect(change.id == changeId)
        #expect(pendingFiles(host).isEmpty)
    }

    /// 답이 끊긴 이름 떼기도 같은 `change_id`와 같은 바이트로 다시 보내고, 받아 둔 목록에서 그 얼굴은 이름 없는 얼굴이 된다.
    @Test func droppedUnnamingIsResentAndLeavesTheFaceUnnamed() async throws {
        let server = try AttachmentServer()
        let seed = try SeedServer().library
        let host = FakeServer.start(server.handle)
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "PeopleCache-\(UUID().uuidString)", directoryHint: .isDirectory))
        let repository = makeRepository(host: host, cache: cache)
        _ = try await repository.faces()
        let changeId = PhotoChange.newId()
        let jimin = try #require(seed.tags.first { $0.id == "tag-jimin" })
        let left = seed.photoTags.filter { $0.photoId == "photo-24" && $0.tagId != "tag-jimin" }
        server.on("POST", "/faces/unname", .drop(.networkConnectionLost), personReply(
            changeId, tag: jimin, faceIds: ["face-jimin-1"], photoIds: ["photo-24"], photoTags: left
        ))

        let change = try await repository.unnameFaces(["face-jimin-1"], from: "tag-jimin", confirmedCount: 1, changeId: changeId)

        let writes = server.writeLog
        #expect(writes.count == 2 && writes[0].bodyData == writes[1].bodyData)
        #expect(body(writes[0]) == ["change_id": changeId, "face_ids": ["face-jimin-1"], "tag_id": "tag-jimin", "confirmed_count": 1])
        #expect(change.isUnname && change.tag == jimin && change.photoIds == ["photo-24"])
        #expect(pendingFiles(host).isEmpty)
        // 목 서버는 쓰기를 기억하지 않아서, 서버를 끄고 다시 열어 캐시에 남은 값을 본다.
        server.setDown(true)
        let restarted = makeRepository(host: host, cache: LibraryCache(directory: cache.directory))
        let faces = Dictionary(uniqueKeysWithValues: try await restarted.faces().map { ($0.id, $0.tagId) })
        #expect(faces["face-jimin-1"] == .some(nil))
        #expect(!(try await restarted.photoTags()).contains(PhotoTag(photoId: "photo-24", tagId: "tag-jimin")))
    }

    /// 다시 보낸 답에서 그 사람이 그사이 다른 사람에게 합쳐져 `tag`가 null이면, 저장은 됐다고 알리고 다시 확인하게 한다.
    @Test func resentNamingWhosePersonWasMergedSaysItWasSaved() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let changeId = PhotoChange.newId()
        server.on("POST", "/faces/name", .drop(.networkConnectionLost), ok([
            "change_id": changeId, "changed_count": 1, "tag": NSNull(), "face_ids": ["face-c-1"], "photo_ids": ["photo-26"],
            "merged": NSNull(), "merged_was_hidden": false, "photo_tags": [Any](), "undone": false,
        ]))

        await #expect(throws: PhotoRepositoryError.savedButPersonMerged) {
            try await repository.nameFaces(["face-c-1"], as: .existing("tag-jimin"), confirmedCount: 1, changeId: changeId)
        }
        #expect(pendingFiles(host).isEmpty)
    }

    /// 끝내 답을 못 받은 이름 붙이기는 파일로 남고, 그 얼굴의 사진에 다음 태그를 보내지 않는다.
    /// 서버에서 그 얼굴에 이름이 붙은 것이 보이면 파일을 지우고 다음 태그를 보낸다. 엉뚱한 사람으로 덮이지 않는다.
    @Test func unansweredNamingHoldsTheNextTagOfThatPhotoUntilTheFacesAreNamed() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.faces()
        server.on("POST", "/faces/name", .drop(.networkConnectionLost), .drop(.networkConnectionLost), .drop(.networkConnectionLost))

        await #expect(throws: APIError.unreachable(.networkConnectionLost)) {
            try await repository.nameFaces(["face-c-1"], as: .new("하늘"), confirmedCount: 1, changeId: PhotoChange.newId())
        }
        #expect(pendingFiles(host).count == 1)
        await #expect(throws: PhotoRepositoryError.self) {
            try await repository.editTags(["tag-food": true], of: ["photo-26"], confirmedCount: nil)
        }

        server.change { library in
            library.tags.append(Chaenpics.Tag(id: "tag-sky", kind: .person, name: "하늘", status: .fixed))
            if let index = library.faces.firstIndex(where: { $0.id == "face-c-1" }) { library.faces[index].tagId = "tag-sky" }
        }
        server.on("PATCH", "/photo-tags", ok(["change_id": PhotoChange.newId(), "changed_count": 1, "photo_tags": [Any]()]))
        _ = try await repository.editTags(["tag-food": true], of: ["photo-26"], confirmedCount: nil)
        #expect(server.writeLog.last?.path == "/photo-tags")
        #expect(pendingFiles(host).isEmpty)
    }

    /// 처음 보낸 이름 바꾸기가 받은 409는 그 이름을 쓰는 다른 사람이라 그 사람을 담아 던지고, 받아 둔 목록에도 넣는다.
    /// 반려동물을 더하다 답이 끊겨 다시 보낸 끝의 409는 앞 시도가 만든 반려동물로 본다.
    @Test func takenNameIsAnotherPersonUnlessThePetWasResent() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        _ = try await repository.tags()
        let other: [String: Any] = ["id": "tag-other", "kind": "person", "name": "하늘", "status": "fixed"]
        server.on("PATCH", "/people/tag-mom", reply(409, ["error": "tag_name_taken", "tag": other]))
        let error = await #expect(throws: PhotoRepositoryError.self) {
            try await repository.renamePerson(id: "tag-mom", name: "하늘")
        }
        guard case .tagNameTaken(let taken)? = error else {
            Issue.record("tagNameTaken이 아니다: \(String(describing: error))")
            return
        }
        #expect(taken.id == "tag-other")

        let pet: [String: Any] = ["id": "tag-pet", "kind": "pet", "name": "보리", "status": "fixed"]
        server.on("POST", "/people", .drop(.networkConnectionLost), reply(409, ["error": "tag_name_taken", "tag": pet]))
        #expect(try await repository.createPet(name: "보리").id == "tag-pet")

        server.setDown(true)
        let tags = try await repository.tags()
        #expect(tags.contains { $0.id == "tag-other" } && tags.contains { $0.id == "tag-pet" })
        #expect(tags.first { $0.id == "tag-mom" }?.name == "엄마")
    }

    /// 숨기려던 얼굴에 그사이 다른 기기에서 이름이 붙었으면(409 `faces_changed`) 숨기지 않고,
    /// 인물 탭은 서버를 다시 읽어 그 얼굴을 이름 없는 얼굴에서 뺀다.
    @MainActor @Test func facesChangedReloadsThePeopleTab() async throws {
        let server = try AttachmentServer()
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first { $0.faceIds.contains("face-b-1") })

        server.change { library in
            for index in library.faces.indices where face.faceIds.contains(library.faces[index].id) {
                library.faces[index].tagId = "tag-mom"
            }
        }
        server.on("POST", "/people/hidden", reply(409, ["error": "faces_changed", "face_ids": face.faceIds.sorted()]))
        await #expect(throws: PhotoRepositoryError.facesChanged) { try await model.setHidden(true, face: face) }

        for _ in 0..<200 where model.loader.value?.unknownFaces.contains(where: { $0.faceIds.contains("face-b-1") }) != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.loader.value?.unknownFaces.contains { $0.faceIds.contains("face-b-1") } == false)
        #expect(model.loader.value?.hiddenFaces.isEmpty == true)
    }
}

/// 답을 못 받은 인물 변경이 아직 보낼 것인지, 서버가 그 요청을 받아들이는 조건으로 본다(`ChangeSender.settle`).
struct PendingPeopleTests {
    private static func change(_ path: String, _ json: [String: Any]) throws -> PendingChange {
        PendingChange(
            changeId: PhotoChange.newId(), method: .post, path: path,
            body: try JSONSerialization.data(withJSONObject: json), photoIds: [], savedAt: .now
        )
    }

    private static func library(_ edit: (inout MockLibrary) -> Void = { _ in }) throws -> HTTPLibrary {
        var seed = try SeedServer().library
        edit(&seed)
        return HTTPLibrary(
            faces: seed.faces, hidden: [], dismissed: [], photoTags: seed.photoTags, memos: [], links: [],
            similarMembers: [], similarGroups: [], tags: seed.tags, photos: seed.photos, trashed: [], folders: seed.folders, revision: "r1"
        )
    }

    @Test func namingIsDoneOnceAnyFaceHasAName() throws {
        let naming = try Self.change("/faces/name", ["face_ids": ["face-a-1", "face-a-2"], "name": "하늘", "confirmed_count": 2])
        #expect(!naming.isApplied(in: try Self.library()))
        // 다른 사람이 붙었어도 서버는 이 요청을 다시 받지 않는다(`faces_changed`). 보낼 것이 없다.
        #expect(naming.isApplied(in: try Self.library { $0.faces[$0.faces.firstIndex { $0.id == "face-a-2" }!].tagId = "tag-mom" }))
        #expect(naming.isApplied(in: try Self.library { $0.faces.removeAll { $0.id == "face-a-1" } }))
        // 같은 사람이라고 고른 사람이 그사이 합쳐져 없어졌으면 서버가 404로 거절한다. 그 사진의 다음 쓰기를 막지 않는다.
        let toExisting = try Self.change("/faces/name", ["face_ids": ["face-a-1"], "tag_id": "tag-jimin", "confirmed_count": 1])
        #expect(!toExisting.isApplied(in: try Self.library()))
        #expect(toExisting.isApplied(in: try Self.library { $0.tags.removeAll { $0.id == "tag-jimin" } }))
    }

    @Test func mergeIsDoneOnceEitherPersonIsGone() throws {
        let merge = try Self.change("/people/tag-jimin/merge", ["into": "tag-mom", "confirmed_count": 2])
        #expect(!merge.isApplied(in: try Self.library()))
        #expect(merge.isApplied(in: try Self.library { $0.tags.removeAll { $0.id == "tag-jimin" } }))
        #expect(merge.isApplied(in: try Self.library { $0.tags.removeAll { $0.id == "tag-mom" } }))
    }
}
