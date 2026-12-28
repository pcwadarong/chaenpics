import Foundation

/// 태그, 메모, 링크와 정리 화면의 쓰기(api/README "메모, 링크, 태그 바꾸기", "임시 태그", "정리 화면의 다시 추천 안 함").
/// 모두 `ChangeSender`가 하나씩 보내고, 답의 값을 받아 둔 목록(메모리와 디스크)에 넣는다.
///
/// | 요청 | 답을 못 받으면 |
/// | --- | --- |
/// | 사진의 태그, 메모, 링크, 임시 태그 지우기 | `change_id`를 디스크에 남기고 같은 바이트로 다시 보낸다(`editPhotos`와 같다) |
/// | 태그 만들기, 임시 태그 남기기, 다시 추천 안 함 | 그대로 다시 보낸다. 이미 그 상태면 서버가 지금 값을 준다 |
///
/// 메모와 링크의 변경이 기다리는 순서는 그것이 딸린 사진(하루 메모는 `day:날짜`)으로 정한다.
/// 같은 사진의 별이나 휴지통과도 한 줄로 서서, 답을 못 받은 변경이 남으면 그 사진의 다음 변경을 보내지 않는다(`ChangeSender`).
extension HTTPPhotoRepository {
    /// 다시 보낸 끝에 409 `tag_name_taken`이고 같은 종류의 태그면 앞의 시도가 만든 것으로 본다.
    /// 처음 보낸 요청이 받은 409는 원래 있던 태그라 그 태그를 담아 던진다. 화면은 비슷한 이름으로 보여준다.
    func createTag(name: String, kind: Tag.Kind) async throws -> Tag {
        guard Tag.Kind.creatable.contains(kind) else { throw PhotoRepositoryError.invalidRequest }
        let answer = try await sender.sendRetrying(
            .post, "/tags", body: try APIClient.encoder.encode(NewTagBody(kind: kind, name: name)), undoing: nil,
            patch: { status, data in
                // 다시 보낸 요청이 앞 시도가 만든 태그에 부딪히면 409에 그 태그가 온다. 넣지 않으면 바로 붙인 태그가 목록에서 빠진다.
                var tag: Tag? = try? APIClient.decode(status: status, data: data)
                if tag == nil, case PhotoRepositoryError.tagNameTaken(let taken)? = ServerError.decode(status: status, data: data) as? PhotoRepositoryError {
                    tag = taken
                }
                return LibraryPatch(tags: tag.map { [$0] } ?? [])
            }
        )
        do {
            return try APIClient.decode(status: answer.status, data: answer.data)
        } catch PhotoRepositoryError.tagNameTaken(let tag) where answer.retried && tag.kind == kind && tag.status == .temporary {
            return tag
        }
    }

    func editTags(
        _ choices: [Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TagChange {
        guard !photoIds.isEmpty, (1...maxTagsPerEdit).contains(choices.count) else { throw PhotoRepositoryError.invalidRequest }
        let body = PhotoTagsBody(
            photoIds: photoIds.sorted(), addTagIds: choices.filter(\.value).keys.sorted(),
            removeTagIds: choices.filter { !$0.value }.keys.sorted(), confirmedCount: confirmedCount
        )
        let reply = try await sender.send(
            .patch, "/photo-tags", changeId: changeId, photoIds: photoIds, as: AttachedReply.self,
            patch: { LibraryPatch(photoTagsOf: photoIds, photoTags: $0.photoTags ?? []) }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return TagChange(
            id: reply.changeId, changedCount: reply.changedCount, photoTags: reply.photoTags ?? [], isUndone: reply.undone == true
        )
    }

    /// 사용자가 확인한 그대로 보낸다. 서버가 쓰는 순간의 태그와 붙은 사진을 맞춰 보고, 다르면 하나도 지우지 않는다.
    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion {
        let tagIds = Set(confirmed.map(\.id))
        guard !confirmed.isEmpty, tagIds.count == confirmed.count,
              confirmed.allSatisfy({ $0.tag.status == .temporary && Tag.Kind.creatable.contains($0.tag.kind) })
        else { throw PhotoRepositoryError.invalidRequest }
        let photoIds = Set(confirmed.flatMap(\.photoIds))
        let body = TagRemovalBody(
            tags: confirmed.sorted { $0.id < $1.id }.map { TagRemovalBody.Use(id: $0.id, photoIds: $0.photoIds.sorted()) },
            confirmedCount: photoIds.count
        )
        let reply = try await sender.send(
            .post, "/temporary-tags/remove", changeId: changeId, photoIds: photoIds, as: TagRemovalReply.self,
            patch: { reply in
                // 다시 보낸 요청이 이미 되돌려졌으면 태그가 살아 있다. 사진에 붙은 태그만 지금 값으로 맞춘다.
                LibraryPatch(
                    removedTagIds: reply.undone == true ? [] : tagIds,
                    photoTagsOf: Set(reply.photoIds), photoTags: reply.photoTags
                )
            }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return TagDeletion(id: reply.changeId, uses: confirmed, isUndone: reply.undone == true)
    }

    /// 지울지 물을 태그가 아니게 됐으면(그사이에 남겼거나 사진이 늘었다) 409 `not_cleanup_target`이고 `tagsChanged`로 온다.
    func keepTags(_ tagIds: Set<Tag.ID>) async throws -> [Tag] {
        guard !tagIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let answer = try await sender.sendRetrying(
            .post, "/temporary-tags/keep", body: try APIClient.encoder.encode(KeepBody(tagIds: tagIds.sorted())), undoing: nil,
            patch: { status, data in
                let reply: KeepReply? = try? APIClient.decode(status: status, data: data)
                return LibraryPatch(tags: reply?.tags ?? [])
            }
        )
        let reply: KeepReply = try APIClient.decode(status: answer.status, data: answer.data)
        return reply.tags
    }

    func editMemo(
        _ edit: AttachmentEdit<Memo>, unchangedFrom seen: Memo?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<Memo> {
        let request: AttachmentRequest
        switch edit {
        case .add(let owner, let body):
            request = AttachmentRequest(.post, "/memos", owner: owner, body: MemoBody(owner: owner, body: body))
        case .update(let id, let body):
            request = AttachmentRequest(.patch, "/memos/\(id)", owner: await owner(ofMemo: id), body: MemoBody(owner: nil, body: body))
        case .remove(let id):
            request = AttachmentRequest(.post, "/memos/\(id)/remove", owner: await owner(ofMemo: id), body: NoValues())
        }
        let reply = try await send(
            request, changeId: changeId, fallbackKey: edit.itemId, unchanged: edit.unchanged(from: seen, in: \.memos)
        ) { reply, owners in
            LibraryPatch(memoOwners: owners.union((reply.memos ?? []).map(\.owner)), memos: reply.memos ?? [])
        }
        return AttachmentChange(id: reply.changeId, items: reply.memos ?? [], isUndone: reply.undone == true)
    }

    /// 서버가 주소를 다듬어 저장하므로 화면은 답의 `url`을 쓴다. 하루에는 링크를 달 수 없다.
    func editLink(
        _ edit: AttachmentEdit<PhotoLink>, unchangedFrom seen: PhotoLink?, changeId: PhotoChange.ID
    ) async throws -> AttachmentChange<PhotoLink> {
        let request: AttachmentRequest
        switch edit {
        case .add(.photo(let photoId), let content):
            request = AttachmentRequest(.post, "/links", owner: .photo(photoId), body: LinkBody(photoId: photoId, content: content))
        case .add(.day, _):
            throw PhotoRepositoryError.invalidRequest
        case .update(let id, let content):
            request = AttachmentRequest(
                .patch, "/links/\(id)", owner: await owner(ofLink: id), body: LinkBody(photoId: nil, content: content)
            )
        case .remove(let id):
            request = AttachmentRequest(.post, "/links/\(id)/remove", owner: await owner(ofLink: id), body: NoValues())
        }
        let reply = try await send(
            request, changeId: changeId, fallbackKey: edit.itemId, unchanged: edit.unchanged(from: seen, in: \.links)
        ) { reply, owners in
            let photoIds = owners.compactMap { if case .photo(let id) = $0 { id } else { nil } }
            return LibraryPatch(linksOf: Set(photoIds).union((reply.links ?? []).map(\.photoId)), links: reply.links ?? [])
        }
        return AttachmentChange(id: reply.changeId, items: reply.links ?? [], isUndone: reply.undone == true)
    }

    /// 켜고 끄는 두 요청 모두 지금 상태를 준다. 되돌리기(`undoChange`)가 아니라 반대 요청으로 되돌린다.
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws {
        let answer = try await sender.sendRetrying(
            .post, isDismissed ? "/cleanup/dismissed" : "/cleanup/dismissed/remove",
            body: try APIClient.encoder.encode(DismissBody(kind: id.kind, targetId: id.targetId)), undoing: nil,
            patch: { status, data in
                guard let reply: DismissReply = try? APIClient.decode(status: status, data: data) else { return LibraryPatch() }
                return LibraryPatch(dismissed: [id: reply.dismissedSuggestion?.dismissedAt])
            }
        )
        let _: DismissReply = try APIClient.decode(status: answer.status, data: answer.data)
    }

    /// 받아 둔 목록에서 찾는다. 모르는 메모면 nil이고, 서버가 답에 준 메모로 주인을 안다.
    private func owner(ofMemo id: Memo.ID) async -> AttachmentOwner? {
        await library.lastReceived()?.memos.first { $0.id == id }?.owner
    }

    private func owner(ofLink id: PhotoLink.ID) async -> AttachmentOwner? {
        await library.lastReceived()?.links.first { $0.id == id }?.owner
    }

    /// 주인을 모르는 메모나 링크는 그 id로 줄을 세운다. 같은 메모의 다음 변경과는 순서가 지켜진다.
    private func send(
        _ request: AttachmentRequest, changeId: PhotoChange.ID, fallbackKey: String?,
        unchanged: (@Sendable (HTTPLibrary) -> Bool)?,
        patch: @escaping @Sendable (AttachedReply, Set<AttachmentOwner>) -> LibraryPatch
    ) async throws -> AttachedReply {
        let owners: Set<AttachmentOwner> = request.owner.map { [$0] } ?? []
        let keys: Set<String> = request.owner.map { [$0.key] } ?? Set([fallbackKey].compactMap(\.self))
        let content = request.body
        return try await sender.send(
            request.method, request.path, changeId: changeId, photoIds: keys, as: AttachedReply.self, unchanged: unchanged,
            patch: { patch($0, owners) }
        ) { try APIClient.encoder.encode(ChangeBody(changeId: $0, content: content)) }
    }
}

private extension AttachmentEdit {
    var itemId: Item.ID? {
        switch self {
        case .add: nil
        case .update(let id, _), .remove(let id): id
        }
    }

    /// 고치기에서 본 값을 받았으면, 받아 둔 목록의 그것이 본 값과 같은지. 목록에 없으면 서버가 없다고 답하게 둔다.
    func unchanged(from seen: Item?, in list: KeyPath<HTTPLibrary, [Item]> & Sendable) -> (@Sendable (HTTPLibrary) -> Bool)? {
        guard case .update(let id, _) = self, let seen else { return nil }
        return { library in library[keyPath: list].first { $0.id == id }.map { $0 == seen } ?? true }
    }
}

private struct AttachmentRequest: Sendable {
    let method: APIClient.Method
    let path: String
    let owner: AttachmentOwner?
    let body: any Encodable & Sendable

    init(_ method: APIClient.Method, _ path: String, owner: AttachmentOwner?, body: any Encodable & Sendable) {
        self.method = method
        self.path = path
        self.owner = owner
        self.body = body
    }
}

/// `change_id`를 맨 앞에 붙이고 나머지 키를 그대로 쓴다.
private struct ChangeBody: Encodable {
    let changeId: PhotoChange.ID
    let content: any Encodable & Sendable

    private enum CodingKeys: String, CodingKey {
        case changeId
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(changeId, forKey: .changeId)
        try content.encode(to: encoder)
    }
}

private struct NoValues: Encodable, Sendable {}

/// 더할 때는 사진이나 하루 중 하나를 넣고, 고칠 때는 글만 넣는다.
private struct MemoBody: Encodable, Sendable {
    let owner: AttachmentOwner?
    let body: String

    private enum CodingKeys: String, CodingKey {
        case photoId, day, body
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch owner {
        case .photo(let id): try container.encode(id, forKey: .photoId)
        case .day(let day): try container.encode(day, forKey: .day)
        case nil: break
        }
        try container.encode(body, forKey: .body)
    }
}

/// 비운 이름과 앱은 `null`로 보낸다. 고칠 때도 세 값을 모두 보내서 이름을 지운 것이 서버에 남는다.
private struct LinkBody: Encodable, Sendable {
    let photoId: Photo.ID?
    let content: LinkContent

    private enum CodingKeys: String, CodingKey {
        case photoId, url, label, app
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(photoId, forKey: .photoId)
        try container.encode(content.address, forKey: .url)
        try container.encode(content.label, forKey: .label)
        try container.encode(content.app, forKey: .app)
    }
}

private struct NewTagBody: Encodable {
    let kind: Tag.Kind
    let name: String
}

private struct PhotoTagsBody: Encodable, Sendable {
    var changeId: PhotoChange.ID = ""
    let photoIds: [Photo.ID]
    let addTagIds: [Tag.ID]
    let removeTagIds: [Tag.ID]
    let confirmedCount: Int?

    func with(changeId: PhotoChange.ID) -> Self {
        var body = self
        body.changeId = changeId
        return body
    }
}

private struct TagRemovalBody: Encodable, Sendable {
    struct Use: Encodable, Sendable {
        let id: Tag.ID
        let photoIds: [Photo.ID]
    }

    var changeId: PhotoChange.ID = ""
    let tags: [Use]
    /// 태그가 붙은 사진을 한 번씩 센 장 수. 0장이어도 보낸다.
    let confirmedCount: Int

    func with(changeId: PhotoChange.ID) -> Self {
        var body = self
        body.changeId = changeId
        return body
    }
}

private struct KeepBody: Encodable {
    let tagIds: [Tag.ID]
}

private struct DismissBody: Encodable {
    let kind: CleanupKind
    let targetId: String
}

/// 메모, 링크, 사진의 태그를 바꾼 답. 바꾼 종류의 목록 하나만 온다.
private struct AttachedReply: Decodable, Sendable {
    let changeId: PhotoChange.ID?
    let changedCount: Int
    var photoTags: [PhotoTag]?
    var memos: [Memo]?
    var links: [PhotoLink]?
    var undone: Bool?
}

private struct TagRemovalReply: Decodable, Sendable {
    let changeId: PhotoChange.ID
    let photoIds: [Photo.ID]
    let photoTags: [PhotoTag]
    var undone: Bool?
}

private struct KeepReply: Decodable {
    let tags: [Tag]
}

private struct DismissReply: Decodable {
    struct Row: Decodable {
        let dismissedAt: Date
    }

    let dismissedSuggestion: Row?
}
