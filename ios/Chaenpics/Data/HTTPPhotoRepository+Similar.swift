import Foundation

extension HTTPPhotoRepository {
    /// 화면에서 누른 쓰기가 아니라 분석이 보내는 것이라 `addFaces`처럼 `ChangeSender`의 줄에 서지 않고, 실패해도 보내지 못한 변경으로 남기지 않는다.
    /// 다시 보내는 건 `SimilarUploader`가 장부를 보고 한다. 같은 묶음을 다시 올리면 서버가 같은 묶음으로 바꿀 뿐이다.
    /// 답의 묶음으로 캐시를 고치지 않고 다음 뒤에서 받기 때 받는다(`addFaces`와 같다).
    /// 보내기 전에 보이던 목록이 서버의 지금 목록인지 확인하는 이유는 `addFaces`와 같다.
    func saveSimilarGroups(_ upload: SimilarUpload, changeId: PhotoChange.ID) async throws -> SavedSimilarGroups {
        guard !upload.photoIds.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        try await library.confirmCurrent()
        await library.recordUploads(similarPhotos: Set(upload.photoIds))
        let body = try APIClient.encoder.encode(SimilarBody(changeId: changeId, photoIds: upload.photoIds, groups: upload.groups))
        let (status, data) = try await library.whileWriting { [client] in
            try await client.exchange(.post, "/similar-groups", body: body, timeout: ChangeSender.writeTimeout)
        }
        return try APIClient.decode(status: status, data: data)
    }

    /// 사용자가 누른 쓰기라 `ChangeSender`의 줄에 서고, 답을 못 받으면 같은 `change_id`로 다시 보낸다.
    /// 답의 묶음은 받아 둔 목록에도 넣는다(`LibraryPatch.similar`). 바로 뒤에 서버가 꺼져도 앱을 다시 열면 바꾼 묶음이 보인다.
    func editSimilar(_ edit: SimilarEdit, changeId: PhotoChange.ID) async throws -> SimilarChange {
        let method: APIClient.Method
        let path: String
        let body: SimilarEditBody
        switch edit {
        case .group(let photoIds, let cover):
            guard Set(photoIds).count == photoIds.count, photoIds.count > 1, photoIds.contains(cover) else {
                throw PhotoRepositoryError.invalidRequest
            }
            (method, path) = (.post, "/similar-groups/manual")
            body = SimilarEditBody(photoIds: photoIds, coverPhotoId: cover)
        case .unstack(let groupId):
            (method, path) = (.patch, "/similar-groups/\(groupId)")
            body = SimilarEditBody(stacked: false)
        case .cover(let groupId, let photoId):
            (method, path) = (.patch, "/similar-groups/\(groupId)")
            body = SimilarEditBody(coverPhotoId: photoId)
        case .remove(let groupId, let photoId):
            (method, path) = (.post, "/similar-groups/\(groupId)/members/remove")
            body = SimilarEditBody(photoId: photoId)
        }
        let reply = try await sender.send(
            method, path, changeId: changeId, photoIds: edit.orderKeys, as: SimilarEditReply.self,
            patch: { LibraryPatch(similar: [$0.change(edit)]) }
        ) { try APIClient.encoder.encode(body.with(changeId: $0)) }
        return reply.change(edit)
    }

    /// `saveSimilarGroups`처럼 분석이 보내는 것이라 `ChangeSender`의 줄에 서지 않고, 다시 보내는 건 `BlurScoreUploader`가 장부를 보고 한다.
    /// 서버가 `revision`을 바꾸지 않아 `confirmCurrent`와 `whileWriting`을 거치지 않는다. 받아 둔 목록의 점수는 다음에 목록을 받을 때 맞춰진다.
    func saveBlurScores(_ scores: [BlurScore]) async throws -> [BlurScore] {
        guard !scores.isEmpty else { throw PhotoRepositoryError.invalidRequest }
        let body = try APIClient.encoder.encode(BlurBody(photos: scores))
        let (status, data) = try await client.exchange(.post, "/photos/blur", body: body, timeout: ChangeSender.writeTimeout)
        let reply: BlurBody = try APIClient.decode(status: status, data: data)
        return reply.photos
    }
}

private struct BlurBody: Codable {
    let photos: [BlurScore]
}

private struct SimilarBody: Encodable {
    let changeId: PhotoChange.ID
    let photoIds: [Photo.ID]
    let groups: [SimilarUpload.Group]
}

private struct SimilarEditBody: Encodable {
    var changeId: PhotoChange.ID?
    var photoIds: [Photo.ID]?
    var photoId: Photo.ID?
    var stacked: Bool?
    var coverPhotoId: Photo.ID?

    func with(changeId: PhotoChange.ID) -> SimilarEditBody {
        var body = self
        body.changeId = changeId
        return body
    }
}

private struct SimilarEditReply: Decodable {
    let changeId: PhotoChange.ID
    var groupId: SimilarGroup.ID?
    let similarGroups: [SimilarGroup]
    let similarMembers: [SimilarMember]
    let removedGroupIds: [SimilarGroup.ID]
    var undone: Bool?

    func change(_ edit: SimilarEdit) -> SimilarChange {
        SimilarChange(
            id: changeId, edit: edit, groupId: groupId, groups: similarGroups, members: similarMembers,
            removedGroupIds: removedGroupIds, isUndone: undone == true
        )
    }
}
