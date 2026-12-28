import Foundation

/// 인물 탭의 쓰기(api/README "인물"). 모두 `ChangeSender`가 하나씩 보내고, 답의 값을 받아 둔 목록(메모리와 디스크)에 넣는다.
///
/// | 요청 | 답을 못 받으면 |
/// | --- | --- |
/// | 얼굴에 이름 붙이기와 떼기, 합치기 | `change_id`를 디스크에 남기고 같은 바이트로 다시 보낸다(`editPhotos`와 같다) |
/// | 이름 바꾸기, 반려동물 더하기, 숨기기 | 그대로 다시 보낸다. 이미 그 상태면 서버가 지금 값을 준다 |
///
/// 이름 붙이기와 합치기가 기다리는 순서는 바뀌는 사진과 얼굴(`face:id`), 사람(`person:id`)으로 정한다.
/// 같은 사진의 태그 바꾸기와 한 줄로 서서, 답을 못 받은 변경이 남으면 그 사진의 다음 변경을 보내지 않는다(`ChangeSender`).
extension HTTPPhotoRepository {
    /// 다시 보낸 요청의 답이어도 서버가 지금 이름을 준다. 409 `tag_name_taken`이면 겹친 사람을 받아 둔 목록에도 넣는다.
    /// 화면이 그 사람의 얼굴과 장 수를 보여주며 같은 사람인지 묻는다.
    func renamePerson(id: Tag.ID, name: String) async throws -> Tag {
        let answer = try await sender.sendRetrying(
            .patch, "/people/\(id)", body: try APIClient.encoder.encode(NameBody(name: name)), undoing: nil,
            patch: { status, data in LibraryPatch(tags: Self.tagOrTaken(status: status, data: data).map { [$0] } ?? []) }
        )
        return try APIClient.decode(status: answer.status, data: answer.data)
    }

    /// 다시 보낸 끝에 409 `tag_name_taken`이고 반려동물이면 앞의 시도가 만든 것으로 본다(`createTag`와 같다).
    func createPet(name: String) async throws -> Tag {
        let answer = try await sender.sendRetrying(
            .post, "/people", body: try APIClient.encoder.encode(NewPetBody(name: name)), undoing: nil,
            patch: { status, data in LibraryPatch(tags: Self.tagOrTaken(status: status, data: data).map { [$0] } ?? []) }
        )
        do {
            return try APIClient.decode(status: answer.status, data: answer.data)
        } catch PhotoRepositoryError.tagNameTaken(let tag) where answer.retried && tag.kind == .pet {
            return tag
        }
    }

    /// 켜고 끄는 두 요청 모두 지금 숨겨진 것을 준다. 되돌리기(`undoChange`)가 아니라 반대 요청으로 되돌린다.
    /// 숨기려는 얼굴에 그사이 이름이 붙었으면 409 `faces_changed`이고 아무것도 숨기지 않는다.
    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws {
        guard !targetIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let body = HideBody(kind: kind, targetIds: targetIds.sorted(), hidden: isHidden)
        let answer = try await sender.sendRetrying(
            .post, "/people/hidden", body: try APIClient.encoder.encode(body), undoing: nil,
            patch: { status, data in
                guard let reply: HiddenReply = try? APIClient.decode(status: status, data: data) else { return LibraryPatch() }
                // 답에 없는 것은 지금 숨겨져 있지 않다.
                let now = Dictionary(reply.dismissedSuggestions.map { ($0.target, $0.dismissedAt) }) { first, _ in first }
                var patch = LibraryPatch()
                for id in targetIds {
                    let target = LibraryPatch.HiddenTarget(kind: kind, targetId: id)
                    patch.hidden[target] = .some(now[target])
                }
                return patch
            }
        )
        let _: HiddenReply = try APIClient.decode(status: answer.status, data: answer.data)
    }

    /// 화면에서 누른 쓰기가 아니라 분석이 보내는 것이라 `ChangeSender`의 줄에 서지 않고, 실패해도 보내지 못한 변경으로 남기지 않는다.
    /// 다시 보내는 건 `FaceUploader`가 장부를 보고 한다. 얼굴 id가 같아 서버가 건너뛰므로 같은 `change_id`를 지킬 필요가 없다.
    /// 쓰는 동안 전체 받기를 막는다(`whileWriting`). 답에 얼굴이 없어 받아 둔 목록은 고치지 않고, 다음 뒤에서 받기 때 들어온다.
    /// 올릴 때마다 다시 받으면 분석하는 동안 200장마다 목록 전체를 받는다(docs/CACHING.md 4).
    /// 보내기 전에 디스크의 목록을 보이던 중인지 확인한다(`confirmCurrent`). 확인하지 않고 보내면 이 올리기가 바꾼 `revision`을
    /// 다음 받기가 "서버가 그 사이 바뀌었다"로 읽어 사용자의 쓰기를 막는다. 정말 바뀌었으면 `LibraryOutdated`를 던지고 보내지 않는다.
    /// 올린 얼굴 id는 적어 둔다(`recordUploads`). 서버에 닿지 못하다 다시 닿았을 때 이 올리기만으로 화면을 새로 읽게 하지 않는다.
    func addFaces(_ faces: [DetectedFace], changeId: PhotoChange.ID) async throws -> AddedFaces {
        guard !faces.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await library.confirmCurrent()
        await library.recordUploads(faces: Set(faces.map(\.id)))
        let body = try APIClient.encoder.encode(FacesBody(changeId: changeId, faces: faces))
        let (status, data) = try await library.whileWriting { [client] in
            try await client.exchange(.post, "/faces", body: body, timeout: ChangeSender.writeTimeout)
        }
        return try APIClient.decode(status: status, data: data)
    }

    func nameFaces(
        _ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        guard !faceIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let faces = await library.lastReceived()?.faces ?? []
        let keys = Set(faceIds.map { "face:\($0)" })
            .union(faces.filter { faceIds.contains($0.id) }.map(\.photoId))
        let body = FaceNameBody(faceIds: faceIds.sorted(), name: name, confirmedCount: confirmedCount)
        let reply = try await sender.send(
            .post, "/faces/name", changeId: changeId, photoIds: keys, as: PersonReply.self, patch: { $0.patch() }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return try reply.change()
    }

    /// 이름 붙이기처럼 바뀌는 얼굴과 사진으로 줄을 서고, 사람(`person:id`)도 넣어 같은 사람의 합치기와 섞이지 않게 한다.
    func unnameFaces(
        _ faceIds: Set<Face.ID>, from tagId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        guard !faceIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let faces = await library.lastReceived()?.faces ?? []
        let keys = Set(faceIds.map { "face:\($0)" })
            .union(faces.filter { faceIds.contains($0.id) }.map(\.photoId))
            .union(["person:\(tagId)"])
        let body = UnnameBody(faceIds: faceIds.sorted(), tagId: tagId, confirmedCount: confirmedCount)
        let reply = try await sender.send(
            .post, "/faces/unname", changeId: changeId, photoIds: keys, as: PersonReply.self, patch: { $0.patch(unnamed: true) }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return try reply.change(unnamed: true)
    }

    /// 사용자가 확인한 장 수(`id`가 붙은 사진)를 그대로 보낸다. 서버가 쓰는 순간의 장 수와 다르면 아무것도 합치지 않는다.
    func mergePerson(
        id: Tag.ID, into otherId: Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID
    ) async throws -> PersonChange {
        guard id != otherId else { throw PhotoRepositoryError.invalidRequest }
        let tagged = await library.lastReceived()?.photoTags.filter { $0.tagId == id }.map(\.photoId) ?? []
        let keys = Set(tagged).union(["person:\(id)", "person:\(otherId)"])
        let body = MergeBody(into: otherId, confirmedCount: confirmedCount)
        let reply = try await sender.send(
            .post, "/people/\(id)/merge", changeId: changeId, photoIds: keys, as: PersonReply.self, patch: { $0.patch() }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return try reply.change()
    }

    /// 이름을 쓰는 요청의 답에서 받아 둘 사람. 바꾼 사람이거나, 409면 그 이름을 쓰는 다른 사람이다.
    private static func tagOrTaken(status: Int, data: Data) -> Tag? {
        if let tag: Tag = try? APIClient.decode(status: status, data: data) { return tag }
        if case PhotoRepositoryError.tagNameTaken(let taken)? = ServerError.decode(status: status, data: data) as? PhotoRepositoryError {
            return taken
        }
        return nil
    }
}

private struct FacesBody: Encodable {
    let changeId: PhotoChange.ID
    let faces: [DetectedFace]
}

/// 이름만 바꾸는 요청. 사람과 폴더가 같이 쓴다.
struct NameBody: Encodable {
    let name: String
}

private struct NewPetBody: Encodable {
    let kind = Tag.Kind.pet
    let name: String
}

private struct HideBody: Encodable {
    let kind: DismissedSuggestion.Kind
    let targetIds: [String]
    let hidden: Bool
}

/// 새 이름이면 `name`, 같은 사람이라고 고른 것이면 `tag_id` 하나만 넣는다. 한 장이어도 장 수를 보낸다.
private struct FaceNameBody: Encodable, Sendable {
    var changeId: PhotoChange.ID = ""
    let faceIds: [Face.ID]
    let name: PersonName
    let confirmedCount: Int

    private enum CodingKeys: String, CodingKey {
        case changeId, faceIds, name, tagId, confirmedCount
    }

    func with(changeId: PhotoChange.ID) -> Self {
        var body = self
        body.changeId = changeId
        return body
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(changeId, forKey: .changeId)
        try container.encode(faceIds, forKey: .faceIds)
        switch name {
        case .new(let name): try container.encode(name, forKey: .name)
        case .existing(let id): try container.encode(id, forKey: .tagId)
        }
        try container.encode(confirmedCount, forKey: .confirmedCount)
    }
}

/// 한 장이어도 장 수를 보낸다.
private struct UnnameBody: Encodable, Sendable {
    var changeId: PhotoChange.ID = ""
    let faceIds: [Face.ID]
    let tagId: Tag.ID
    let confirmedCount: Int

    func with(changeId: PhotoChange.ID) -> Self {
        var body = self
        body.changeId = changeId
        return body
    }
}

/// 0장이어도 장 수를 보낸다.
private struct MergeBody: Encodable, Sendable {
    var changeId: PhotoChange.ID = ""
    let into: Tag.ID
    let confirmedCount: Int

    func with(changeId: PhotoChange.ID) -> Self {
        var body = self
        body.changeId = changeId
        return body
    }
}

private struct HiddenReply: Decodable {
    let dismissedSuggestions: [DismissedSuggestion]
}

/// 얼굴에 이름을 붙이거나 떼거나 합친 답. 다시 보낸 요청이어도 같은 모양이고, `tag`와 `photo_tags`는 지금 값이다.
private struct PersonReply: Decodable, Sendable {
    let changeId: PhotoChange.ID
    /// 다시 보낸 답에서 그 뒤에 되돌려 이름이 없어졌거나, 다른 사람에게 합쳐져 없어졌으면 null이다.
    let tag: Tag?
    let faceIds: [Face.ID]
    /// 태그가 바뀐 사진. 되돌릴 때 이 장 수를 확인받는다.
    let photoIds: [Photo.ID]
    let merged: Tag?
    let mergedWasHidden: Bool
    /// 바뀐 사진과 얼굴이 나온 사진에 붙은 태그 전부. 태그가 하나도 없는 사진은 줄이 없다.
    let photoTags: [PhotoTag]
    var undone: Bool?

    /// 되돌려졌으면 얼굴과 사람은 이미 바꾸기 전 값이라, 지금 값인 사진의 태그만 넣는다.
    /// `unnamed`면 얼굴이 이름 없는 얼굴이 된다.
    func patch(unnamed: Bool = false) -> LibraryPatch {
        var patch = LibraryPatch(
            photoTagsOf: Set(photoIds).union(photoTags.map(\.photoId)), photoTags: photoTags
        )
        guard undone != true, let tag else { return patch }
        patch.tags = [tag]
        patch.faceTags = Dictionary(uniqueKeysWithValues: faceIds.map { ($0, unnamed ? Tag.ID?.none : tag.id) })
        if let merged {
            patch.removedTagIds = [merged.id]
            patch.hidden[LibraryPatch.HiddenTarget(kind: .hiddenPerson, targetId: merged.id)] = .some(nil)
        }
        return patch
    }

    /// 다시 보낸 요청인데 그사이 되돌려졌으면, 화면이 저장됐다고 알리면 안 된다. 되돌린 변경이라 다시 되돌릴 것도 없다.
    func change(unnamed: Bool = false) throws -> PersonChange {
        guard undone != true else { throw PhotoRepositoryError.alreadyUndone }
        // 다시 보낸 답인데 그 사람이 그사이 다른 사람에게 합쳐졌다. 저장은 됐지만 보여줄 사람이 없다.
        guard let tag else { throw PhotoRepositoryError.savedButPersonMerged }
        return PersonChange(
            id: changeId, tag: tag, faceIds: Set(faceIds), photoIds: Set(photoIds), merged: merged, wasMergedHidden: mergedWasHidden,
            isUnname: unnamed
        )
    }
}
