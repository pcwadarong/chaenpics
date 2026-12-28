import Foundation

/// 사진을 바꾸고, 휴지통에 넣고 꺼내고, 비우고, 되돌리고, 폴더를 만드는 요청(api/README "라우트").
/// 모두 `ChangeSender`가 하나씩 보낸다. 다시 보내는 방법은 요청마다 다르다(api/README "응답을 못 받았을 때").
///
/// | 요청 | 답을 못 받으면 |
/// | --- | --- |
/// | 수정, 휴지통, 복구, 라이브 끄기와 켜기 | 디스크에 남긴 같은 `change_id`와 본문으로 그 자리에서 두 번 더 보낸다. 그래도 모르면 실패로 알리고, 사용자가 그 사진의 값을 다시 고르기 전에는 보내지 않는다 |
/// | 되돌리기, 폴더 만들기 | 그대로 다시 보낸다 |
/// | 휴지통 비우기 | 다시 보내지 않는다. 받는 쪽이 휴지통을 먼저 읽는다 |
extension HTTPPhotoRepository {
    func editPhotos(
        _ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> PhotoChange {
        // 편집은 본 값(`if_edit_json`)과 함께 `saveEdit`으로만 보낸다. 빠뜨리면 서버가 400으로 거절한다.
        if edits.values.contains(where: { $0.editJson != nil }) { throw PhotoRepositoryError.invalidRequest }
        let items = edits.sorted { $0.key < $1.key }.map { EditBody.Item(id: $0.key, set: SetValues(edits: $0.value)) }
        let reply = try await sender.send(
            .patch, "/photos", changeId: changeId, photoIds: Set(edits.keys), as: PhotosReply.self,
            patch: { LibraryPatch(photos: $0.photos) }
        ) {
            try APIClient.encoder.encode(EditBody(changeId: $0, photos: items, confirmedCount: confirmedCount))
        }
        // 보낸 id를 채워 넣지 않는다. 아무것도 바꾸지 않았으면 서버에 그 기록이 없고, 새 id로 다시 보냈으면
        // 보낸 id는 서버에서 다른 내용의 변경을 가리킨다. 어느 쪽이든 그 id로 되돌리면 안 된다.
        return PhotoChange(id: reply.changeId, photos: reply.photos, isUndone: reply.undone == true)
    }

    /// 편집 한 장. `if_edit_json`을 함께 보내 서버가 쓰는 순간에 본 값과 견주게 한다(docs/PHOTO_EDIT.md 1-5).
    /// 답을 못 받으면 `editPhotos`처럼 같은 `change_id`와 본문으로 다시 보내, 앞의 시도가 저장됐어도 자기 편집 때문에 409를 받지 않는다.
    func saveEdit(_ editJson: String?, of photoId: Photo.ID, seen: String?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        let item = EditBody.Item(
            id: photoId, set: SetValues(edits: PhotoEdits(editJson: editJson.map { .set($0) } ?? .clear)), seenEditJson: .some(seen)
        )
        let reply = try await sender.send(
            .patch, "/photos", changeId: changeId, photoIds: [photoId], as: PhotosReply.self,
            patch: { LibraryPatch(photos: $0.photos) }
        ) {
            try APIClient.encoder.encode(EditBody(changeId: $0, photos: [item], confirmedCount: nil))
        }
        return PhotoChange(id: reply.changeId, photos: reply.photos, isUndone: reply.undone == true)
    }

    /// 장소 이름 채우기가 답을 못 받고 남긴 변경을 정리한다(`ChangeSender.resendUnsentPlaceFills`).
    func resendUnsentPlaceFills() async throws {
        try await sender.resendUnsentPlaceFills()
    }

    /// 남길 사진은 바꾸지 않으므로 이 변경의 사진(`PendingChange.photoIds`)에 넣지 않는다.
    func trashPhotos(
        _ photoIds: Set<Photo.ID>, keeping keptGroups: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        // 서버도 400으로 거절하지만, 남길 사진을 버리거나 묶음과 지울 사진이 어긋난 요청은 디스크에 남기지도 않는다.
        let grouped = keptGroups.flatMap(\.photoIds)
        guard keptGroups.allSatisfy({ $0.keptPhotoId.map { !photoIds.contains($0) } ?? true }),
              keptGroups.isEmpty || (grouped.count == photoIds.count && Set(grouped) == photoIds)
        else { throw PhotoRepositoryError.invalidRequest }
        return try await sendPhotoIds("/photos/trash", photoIds, keeping: keptGroups, confirmedCount: confirmedCount, changeId: changeId)
    }

    func restorePhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await sendPhotoIds("/photos/restore", photoIds, keeping: [], confirmedCount: confirmedCount, changeId: changeId)
    }

    func setLiveVideo(
        _ isOn: Bool, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        try await sendPhotoIds(
            isOn ? "/photos/live-on" : "/photos/live-off", photoIds, keeping: [], confirmedCount: confirmedCount, changeId: changeId
        )
    }

    /// 사진 id만 보내는 변경(휴지통, 복구, 라이브 끄기와 켜기). 답의 모양도 같다.
    private func sendPhotoIds(
        _ path: String, _ photoIds: Set<Photo.ID>, keeping keptGroups: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID
    ) async throws -> TrashChange {
        let sorted = photoIds.sorted()
        let reply = try await sender.send(
            .post, path, changeId: changeId, photoIds: photoIds, as: PhotosReply.self, patch: { LibraryPatch(photos: $0.photos) }
        ) {
            try APIClient.encoder.encode(
                TrashBody(changeId: $0, photoIds: sorted, confirmedCount: confirmedCount, keeping: keptGroups)
            )
        }
        return TrashChange(
            id: reply.changeId, changedCount: reply.changedCount, photos: reply.photos, isUndone: reply.undone == true
        )
    }

    /// 사용자가 확인한 장 수가 보낼 장 수와 같을 때만 보낸다(AGENTS.md 0-6). 다르면 서버에 묻지 않고 거절한다.
    /// 답을 못 받으면 다시 보내지 않고 던진다. 요청이 남아 일부를 지웠을 수 있어서, 받는 쪽이 휴지통을 다시 읽고 남은 것만 다시 확인받는다.
    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult {
        guard !deletedAtById.isEmpty, confirmedCount == deletedAtById.count else {
            throw PhotoRepositoryError.confirmationRequired(targetCount: deletedAtById.count)
        }
        let body = PurgeBody(
            photos: deletedAtById.sorted { $0.key < $1.key }.map { PurgeBody.Item(id: $0.key, deletedAt: $0.value) },
            confirmedCount: confirmedCount
        )
        let (status, data) = try await sender.sendOnce(
            .post, "/photos/purge", body: try APIClient.encoder.encode(body), photoIds: Set(deletedAtById.keys),
            patch: { status, data in
                let reply: PurgeReply? = try? APIClient.decode(status: status, data: data)
                return LibraryPatch(purgedIds: Set(reply?.purgedPhotoIds ?? []))
            }
        )
        // 지운 사진에 달린 태그, 메모, 얼굴, 묶음은 답에 없다. 받아 둔 목록에는 남고 화면에서만 빠지니(`visible`) 다음 읽기가 다시 받는다.
        // 다시 받아야 지운 사진의 작은 썸네일도 폰에서 지운다.
        await library.needsFetch()
        let reply: PurgeReply = try APIClient.decode(status: status, data: data)
        return PurgeResult(
            purgedIds: Set(reply.purgedPhotoIds),
            // 앱이 모르는 이유면 복구할 수 없는 쪽(`unconfirmed`)으로 본다. 복구할 수 있다고 잘못 알리면 원본 없는 사진을 되살리려 한다.
            failed: Dictionary(reply.failed.map { ($0.photoId, PurgeResult.Reason(rawValue: $0.reason) ?? .unconfirmed) }) { $1 },
            notAttemptedCount: reply.notAttemptedCount,
            waitingCount: reply.waitingCount ?? 0
        )
    }

    /// 되돌릴 변경의 사진에 남은 변경을 먼저 확인한다. 들어가지 않은 것이 있으면 보내지 않고 `pendingChangeNotSent`다.
    /// 다른 사진의 남은 변경은 보지 않는다. 사진 한 장의 실패가 앱 전체의 되돌리기를 막지 않게 한다.
    /// 실패로 알린 변경에는 되돌리기를 보이지 않으니, 되돌릴 변경 자체가 남아 있는 일은 없다.
    /// 다시 보낸 끝에 409 `already_undone`이면 앞의 시도가 되돌린 것이다. 그대로 던져서 받는 쪽이 지금 값을 다시 읽는다.
    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange {
        guard PendingChangeStore.isValid(id) else { throw PhotoRepositoryError.changeNotFound(id) }
        let answer = try await sender.sendRetrying(
            .post, "/changes/\(id.lowercased())/undo", body: try APIClient.encoder.encode(UndoBody(confirmedCount: confirmedCount)),
            undoing: id,
            patch: { status, data in
                guard let reply: UndoReply = try? APIClient.decode(status: status, data: data) else { return LibraryPatch() }
                return reply.patch
            }
        )
        // 답은 바뀐 사진과 태그, 메모, 링크만 담는다. 되살린 얼굴과 사람, 비운 날짜 메모는 없어 다음 읽기가 다시 받는다.
        await library.needsFetch()
        let reply: UndoReply = try APIClient.decode(status: answer.status, data: answer.data)
        return PhotoChange(
            id: reply.changeId, photos: reply.photos, photoTags: reply.photoTags, memos: reply.memos, links: reply.links
        )
    }

    /// 다시 보낸 끝에 409 `folder_name_taken`이면 앞의 시도가 만든 것일 수 있어 목록에서 찾는다.
    /// 처음 보낸 요청이 받은 409는 원래 있던 폴더라 그대로 던진다.
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        let answer = try await sender.sendRetrying(
            .post, "/folders", body: try APIClient.encoder.encode(FolderBody(name: name, parentId: parentId)), undoing: nil,
            patch: { status, data in
                let folder: Folder? = try? APIClient.decode(status: status, data: data)
                return LibraryPatch(folders: folder.map { [$0] } ?? [])
            }
        )
        do {
            return try APIClient.decode(status: answer.status, data: answer.data)
        } catch PhotoRepositoryError.folderNameTaken where answer.retried {
            let normalized = Folder.normalizedName(name)
            let folders = try await library.refresh().folders
            guard let folder = folders.first(where: { $0.parentId == parentId && $0.name == normalized }) else {
                throw PhotoRepositoryError.folderNameTaken
            }
            return folder
        }
    }
}

extension HTTPPhotoRepository {
    /// 같은 이름을 다시 보내면 서버가 그대로 주므로, 답을 못 받아 다시 보내도 된다.
    func renameFolder(_ id: Folder.ID, to name: String) async throws -> Folder {
        let answer = try await sender.sendRetrying(
            .patch, "/folders/\(id)", body: try APIClient.encoder.encode(NameBody(name: name)), undoing: nil,
            patch: { status, data in
                let folder: Folder? = try? APIClient.decode(status: status, data: data)
                return LibraryPatch(folders: folder.map { [$0] } ?? [])
            }
        )
        return try APIClient.decode(status: answer.status, data: answer.data)
    }

    /// 같은 `change_id`로 다시 보내면 서버가 다시 지우지 않고 처음 답을 줘서, 답을 못 받으면 그대로 다시 보낸다.
    /// 답에는 수만 있다(사진이 수만 장일 수 있어서). 받아 둔 목록에 넣을 것이 없어 다음 읽기가 `/sync`로 맞춘다.
    func deleteFolder(
        _ id: Folder.ID, mode: FolderDeleteMode, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> FolderDeletion {
        let body = FolderDeleteBody(
            changeId: changeId, confirmedPhotoCount: confirmed.photoCount, confirmedFolderCount: confirmed.folderCount
        )
        let answer: (status: Int, data: Data, retried: Bool)
        do {
            answer = try await sender.sendRetrying(
                .post, "/folders/\(id)/\(mode == .remove ? "remove" : "trash")", body: try APIClient.encoder.encode(body),
                undoing: nil, patch: { _, _ in LibraryPatch() }
            )
        } catch {
            // 답을 잃었으면 지워졌을 수 있다. 받아 둔 목록을 서버의 값으로 보지 않게 다음 읽기가 다시 받는다.
            await library.needsFetch()
            throw error
        }
        await library.needsFetch()
        let reply: FolderDeleteReply = try APIClient.decode(status: answer.status, data: answer.data)
        return FolderDeletion(
            id: reply.changeId, folderId: reply.folderId, mode: mode, photoCount: reply.photoCount, isUndone: reply.undone == true
        )
    }
}

extension HTTPPhotoRepository {
    /// 같은 `change_id`로 다시 보내면 서버가 처음 답을 줘서, 답을 못 받으면 그대로 다시 보낸다.
    /// 답에는 폴더가 통째로 오지 않아 받아 둔 목록에 넣을 것이 없다. 다음 읽기가 `/sync`로 맞춘다(서버가 `folder_blog` 기록으로 폴더를 다시 준다).
    func setFolderBlogUrl(_ id: Folder.ID, to url: String?, changeId: PhotoChange.ID) async throws -> FolderBlogChange {
        let answer: (status: Int, data: Data, retried: Bool)
        do {
            answer = try await sender.sendRetrying(
                .patch, "/folders/\(id)/blog_url", body: try APIClient.encoder.encode(FolderBlogBody(changeId: changeId, url: url)),
                undoing: nil, patch: { _, _ in LibraryPatch() }
            )
        } catch {
            // 답을 잃었으면 저장됐을 수 있다. 받아 둔 목록을 서버의 값으로 보지 않게 다음 읽기가 다시 받는다.
            await library.needsFetch()
            throw error
        }
        await library.needsFetch()
        let reply: FolderBlogReply = try APIClient.decode(status: answer.status, data: answer.data)
        return FolderBlogChange(id: reply.changeId, folderId: reply.folderId, blogUrl: reply.blogUrl)
    }
}

/// 빼기는 `url: null`을 꼭 담아 보낸다. 만든 인코더는 nil인 칸을 빼고 보낸다.
private struct FolderBlogBody: Encodable {
    let changeId: PhotoChange.ID
    let url: String?

    private enum CodingKeys: String, CodingKey {
        case changeId, url
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(changeId, forKey: .changeId)
        try container.encode(url, forKey: .url)
    }
}

private struct FolderBlogReply: Decodable {
    let changeId: PhotoChange.ID
    let folderId: Folder.ID
    let blogUrl: String?
}

extension HTTPPhotoRepository {
    /// 칸은 수십 개 안쪽이라 서버가 나눠 주지 않는다. 휴지통 사진처럼 받아 둔 목록을 쓰지 않는다.
    func trashedFolders() async throws -> [TrashedFolder] {
        try await client.send(.get, "/folders/trash", as: TrashedFolderList.self).items
    }

    /// 같은 `change_id`로 다시 보내면 서버가 다시 복구하지 않고 처음 답을 줘서, 답을 못 받으면 그대로 다시 보낸다.
    /// 답에는 수만 있어 받아 둔 목록은 다음 읽기가 `/sync`로 맞춘다. 폴더, 사진 자리, 날짜별, 검색이 모두 그 목록을 읽는다.
    func restoreTrashedFolder(
        _ id: Folder.ID, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> TrashedFolderRestore {
        let body = FolderDeleteBody(
            changeId: changeId, confirmedPhotoCount: confirmed.photoCount, confirmedFolderCount: confirmed.folderCount
        )
        let answer: (status: Int, data: Data, retried: Bool)
        do {
            answer = try await sender.sendRetrying(
                .post, "/folders/\(id)/restore", body: try APIClient.encoder.encode(body), undoing: nil, patch: { _, _ in LibraryPatch() }
            )
        } catch {
            await library.needsFetch()
            throw error
        }
        await library.needsFetch()
        let reply: FolderRestoreReply = try APIClient.decode(status: answer.status, data: answer.data)
        return TrashedFolderRestore(
            id: reply.changeId, folderId: reply.folderId, photoCount: reply.photoCount, folderCount: reply.folderCount,
            parentId: reply.parentId, name: reply.name, purgedCount: reply.purgedCount, isUndone: reply.undone == true
        )
    }

    /// 휴지통 칸의 표시만 비운다. 폴더 목록과 사진은 바뀌지 않아 받아 둔 목록을 버리지 않는다.
    func clearTrashedFolder(_ id: Folder.ID) async throws {
        let answer = try await sender.sendRetrying(
            .post, "/folders/\(id)/trash/clear", body: Data("{}".utf8), undoing: nil, patch: { _, _ in LibraryPatch() }
        )
        let _: FolderClearReply = try APIClient.decode(status: answer.status, data: answer.data)
    }
}

private struct TrashedFolderList: Decodable {
    let items: [TrashedFolder]
}

private struct FolderRestoreReply: Decodable {
    let changeId: PhotoChange.ID
    let folderId: Folder.ID
    let photoCount: Int
    let folderCount: Int
    let parentId: Folder.ID?
    let name: String
    let purgedCount: Int
    /// 다시 보낸 요청의 답에만 있다.
    var undone: Bool?
}

private struct FolderClearReply: Decodable {
    let cleared: Bool
}

private struct FolderDeleteBody: Encodable {
    let changeId: PhotoChange.ID
    let confirmedPhotoCount: Int
    let confirmedFolderCount: Int
}

private struct FolderDeleteReply: Decodable {
    let changeId: PhotoChange.ID
    let folderId: Folder.ID
    let photoCount: Int
    /// 다시 보낸 요청의 답에만 있다.
    var undone: Bool?
}

private struct EditBody: Encodable {
    struct Item: Encodable {
        let id: Photo.ID
        let set: SetValues
        /// 편집을 바꿀 때만 넣는다. 편집 화면을 열 때 편집이 없었으면 `null`로 넣어야 서버가 받는다.
        var seenEditJson: String?? = nil

        private enum CodingKeys: String, CodingKey {
            case id, set, ifEditJson
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(set, forKey: .set)
            if let seenEditJson { try container.encode(seenEditJson, forKey: .ifEditJson) }
        }
    }

    let changeId: PhotoChange.ID
    let photos: [Item]
    let confirmedCount: Int?
}

/// 서버의 `set`. 정하지 않은 값은 넣지 않고, 바꾼 시각, 위치, 장소 이름을 지우는 것은 `null`로 보낸다.
private struct SetValues: Encodable {
    let edits: PhotoEdits

    private enum CodingKeys: String, CodingKey {
        case folderId, favorite, takenAtOverride, locationOverride, placeDetail, placeName, editJson
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(edits.folderId, forKey: .folderId)
        try container.encodeIfPresent(edits.favorite, forKey: .favorite)
        switch edits.takenAtOverride {
        case .set(let date): try container.encode(date, forKey: .takenAtOverride)
        case .clear: try container.encodeNil(forKey: .takenAtOverride)
        case nil: break
        }
        switch edits.locationOverride {
        case .set(let location): try container.encode(location, forKey: .locationOverride)
        case .clear: try container.encodeNil(forKey: .locationOverride)
        case nil: break
        }
        switch edits.placeDetail {
        case .set(let name): try container.encode(name, forKey: .placeDetail)
        case .clear: try container.encodeNil(forKey: .placeDetail)
        case nil: break
        }
        switch edits.placeName {
        case .set(let name): try container.encode(name, forKey: .placeName)
        case .clear: try container.encodeNil(forKey: .placeName)
        case nil: break
        }
        switch edits.editJson {
        case .set(let json): try container.encode(json, forKey: .editJson)
        case .clear: try container.encodeNil(forKey: .editJson)
        case nil: break
        }
    }
}

/// `keep_photo_id`는 비슷한 사진 묶음에서 지울 때만 넣는다. 없으면 묶음이 아닌 요청이다.
/// 남길 사진을 지키는 묶음이 하나면 예전 서버도 아는 `keep_photo_id`로, 둘 이상이거나 남길 사진까지 지우는 묶음이 있으면
/// `kept_groups`로 보낸다. 예전 서버는 모르는 `kept_groups`를 400으로 거절해 아무것도 지우지 않는다.
private struct TrashBody: Encodable {
    let changeId: PhotoChange.ID
    let photoIds: [Photo.ID]
    let confirmedCount: Int?
    let keeping: [KeptGroup]

    private enum CodingKeys: String, CodingKey { case changeId, photoIds, confirmedCount, keepPhotoId, keptGroups }
    private enum GroupKeys: String, CodingKey { case groupId, keepPhotoId, photoIds }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(changeId, forKey: .changeId)
        try container.encode(photoIds, forKey: .photoIds)
        try container.encodeIfPresent(confirmedCount, forKey: .confirmedCount)
        let target = BatchTarget(action: .trash, photos: [], keptGroups: keeping)
        if !keeping.isEmpty, !target.usesKeptGroups, let keptPhotoId = keeping[0].keptPhotoId {
            try container.encode(keptPhotoId, forKey: .keepPhotoId)
        } else if !keeping.isEmpty {
            var groups = container.nestedUnkeyedContainer(forKey: .keptGroups)
            for group in keeping {
                var row = groups.nestedContainer(keyedBy: GroupKeys.self)
                try row.encode(group.groupId, forKey: .groupId)
                // 남길 사진까지 지우는 묶음은 null을 적는다. 빼면 서버가 빠뜨린 것으로 보고 거절한다.
                try row.encode(group.keptPhotoId, forKey: .keepPhotoId)
                try row.encode(group.photoIds.sorted(), forKey: .photoIds)
            }
        }
    }
}

private struct PurgeBody: Encodable {
    struct Item: Encodable {
        let id: Photo.ID
        let deletedAt: Date
    }

    let photos: [Item]
    let confirmedCount: Int
}

/// 한 장이면 장 수 없이 `{}`를 보낸다.
private struct UndoBody: Encodable {
    let confirmedCount: Int?
}

/// 맨 위 폴더도 `parent_id`를 `null`로 넣어야 서버가 받는다.
private struct FolderBody: Encodable {
    let name: String
    let parentId: Folder.ID?

    private enum CodingKeys: String, CodingKey {
        case name, parentId
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(parentId, forKey: .parentId)
    }
}

/// 수정, 휴지통, 복구의 답. 다시 보낸 요청이면 `replayed`와 `undone`이 더 온다.
private struct PhotosReply: Decodable, Sendable {
    let changeId: PhotoChange.ID?
    let changedCount: Int
    let photos: [Photo]
    var replayed: Bool?
    /// 처음 바꾼 뒤에 이미 되돌려졌다. 화면은 되돌리기를 보여주지 않는다.
    var undone: Bool?
}

private struct UndoReply: Decodable {
    let changeId: PhotoChange.ID
    let photos: [Photo]
    var photoTags: [PhotoTag]?
    var memos: [Memo]?
    var links: [PhotoLink]?

    /// 되돌린 종류의 목록만 온다. 그 목록은 되돌린 사진에 딸린 것 전부라 그 사진들의 것을 통째로 바꾼다.
    /// 되살린 태그 자체는 답에 없어서 넣지 못한다. 다음에 받기 전까지 그 태그는 화면에서 빠진다(`HTTPLibrary.visible`).
    /// 하루 메모를 되돌려 그날 메모가 하나도 남지 않았으면 어느 날인지 몰라 넣지 못한다. 다음에 받으면 맞는다.
    /// 얼굴 이름 붙이기와 합치기를 되돌린 얼굴, 되살린 사람, 다시 숨긴 사람도 답에 없다. 인물 탭이 되돌린 뒤 태그를 다시 읽어 맞춘다.
    var patch: LibraryPatch {
        var patch = LibraryPatch(photos: photos)
        let photoIds = Set(photos.map(\.id))
        if let photoTags {
            patch.photoTagsOf = photoIds
            patch.photoTags = photoTags
        }
        if let memos {
            patch.memoOwners = Set(photoIds.map(AttachmentOwner.photo)).union(memos.map(\.owner))
            patch.memos = memos
        }
        if let links {
            patch.linksOf = photoIds
            patch.links = links
        }
        return patch
    }
}

private struct PurgeReply: Decodable {
    struct Failure: Decodable {
        let photoId: Photo.ID
        let reason: String
    }

    let purgedPhotoIds: [Photo.ID]
    let failed: [Failure]
    let notAttemptedCount: Int
    /// 24시간 기다림이 생기기 전의 서버는 주지 않는다. 그때는 기다리는 사진이 없다.
    let waitingCount: Int?
}
