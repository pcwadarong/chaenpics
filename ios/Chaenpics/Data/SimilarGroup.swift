struct SimilarGroup: Identifiable, Hashable, Sendable, Codable {
    /// 누가 만든 묶음인지. 폰이 다시 계산해 올려도 `manual` 묶음은 서버가 그대로 둔다(api/README "비슷한 사진 묶음 쓰기").
    enum Origin: String, Hashable, Sendable, Codable {
        /// 폰이 계산해 올린 묶음.
        case auto
        /// 사용자가 직접 묶었거나 풀기, 대표 바꾸기, 한 장 빼기로 손댄 묶음.
        case manual
    }

    let id: String
    /// 그리드에서 한 칸으로 겹쳐 보여줄지.
    let stacked: Bool
    let coverPhotoId: String
    var origin: Origin = .auto

    init(id: String, stacked: Bool, coverPhotoId: String, origin: Origin = .auto) {
        self.id = id
        self.stacked = stacked
        self.coverPhotoId = coverPhotoId
        self.origin = origin
    }

    /// `origin`이 없는 목데이터와 이 칸이 생기기 전에 저장한 캐시는 `auto`로 읽는다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        stacked = try container.decode(Bool.self, forKey: .stacked)
        coverPhotoId = try container.decode(String.self, forKey: .coverPhotoId)
        origin = try container.decodeIfPresent(Origin.self, forKey: .origin) ?? .auto
    }
}

struct SimilarMember: Hashable, Sendable, Codable {
    let groupId: String
    let photoId: String
    let distance: Double
    /// 남길 한 장으로 추천한 사진.
    let keep: Bool
}

/// 폰이 계산해 서버에 올리는 묶음(`POST /similar-groups`).
struct SimilarUpload: Hashable, Sendable, Encodable {
    struct Member: Hashable, Sendable, Codable {
        let photoId: Photo.ID
        /// 남길 사진과의 거리. 남길 사진은 0이다.
        let distance: Double
        let keep: Bool
    }

    struct Group: Hashable, Sendable, Codable {
        /// 남길 사진이 맨 앞이다.
        let members: [Member]
    }

    /// 이번에 계산한 사진 전부. 이 사진이 한 장이라도 든 자동 묶음은 서버가 통째로 지우고 `groups`로 바꾼다.
    let photoIds: [Photo.ID]
    let groups: [Group]
}

/// `POST /similar-groups`의 답. 이 요청이 다룬 묶음 중 남은 것과 그 구성원 전부, 없어진 묶음.
struct SavedSimilarGroups: Hashable, Sendable, Decodable {
    let similarGroups: [SimilarGroup]
    let similarMembers: [SimilarMember]
    let removedGroupIds: [String]
    /// 휴지통에 있거나 직접 묶은 묶음, 다시 추천 안 함으로 한 묶음에 있어 넣지 않은 사진.
    var skippedPhotoIds: [Photo.ID] = []

    init(similarGroups: [SimilarGroup], similarMembers: [SimilarMember], removedGroupIds: [String], skippedPhotoIds: [Photo.ID]) {
        self.similarGroups = similarGroups
        self.similarMembers = similarMembers
        self.removedGroupIds = removedGroupIds
        self.skippedPhotoIds = skippedPhotoIds
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        similarGroups = try container.decode([SimilarGroup].self, forKey: .similarGroups)
        similarMembers = try container.decode([SimilarMember].self, forKey: .similarMembers)
        removedGroupIds = try container.decode([String].self, forKey: .removedGroupIds)
        skippedPhotoIds = try container.decodeIfPresent([Photo.ID].self, forKey: .skippedPhotoIds) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case similarGroups, similarMembers, removedGroupIds, skippedPhotoIds
    }
}

/// 사용자가 묶음을 바꾸는 일. 사진의 값은 바꾸지 않고 보이는 방식만 바꿔서 장 수를 확인받지 않고, 바꾼 뒤 되돌리기 알림을 띄운다
/// (AGENTS.md 0-6의 예외, api/README "비슷한 사진 묶음 쓰기").
enum SimilarEdit: Hashable, Sendable {
    /// 고른 사진을 새 묶음으로 묶는다(`POST /similar-groups/manual`). 다른 묶음에 있던 사진은 그 묶음에서 빠진다.
    case group([Photo.ID], cover: Photo.ID)
    /// 묶음을 풀어 그리드에 한 장씩 보이게 한다(`PATCH`의 `stacked: false`).
    case unstack(SimilarGroup.ID)
    /// 대표 사진을 바꾼다(`PATCH`의 `cover_photo_id`). 남길 사진 추천은 그대로다.
    case cover(SimilarGroup.ID, Photo.ID)
    /// 한 장을 묶음에서 뺀다(`POST /similar-groups/:id/members/remove`).
    case remove(SimilarGroup.ID, Photo.ID)
}

/// 묶음을 바꾼 답. 이 변경이 다룬 묶음 중 남은 것과 그 구성원 전부, 없어진 묶음.
struct SimilarChange: Hashable, Sendable {
    let id: PhotoChange.ID
    let edit: SimilarEdit
    /// 직접 묶어 새로 생긴 묶음.
    var groupId: SimilarGroup.ID?
    let groups: [SimilarGroup]
    let members: [SimilarMember]
    let removedGroupIds: [SimilarGroup.ID]
    /// 다시 보낸 요청이 이미 되돌려진 것이다.
    var isUndone = false

    /// 받아 둔 묶음에 넣는다. 다룬 묶음은 통째로 바꾸고 없어진 묶음은 지운다.
    /// 답에 든 사진이 다른 묶음에 남아 있으면 그 줄도 뺀다. 서버는 한 사진을 한 묶음에만 둔다.
    func applied(to groups: [SimilarGroup], _ members: [SimilarMember]) -> (groups: [SimilarGroup], members: [SimilarMember]) {
        let touched = Set(self.groups.map(\.id)).union(removedGroupIds)
        let movedPhotoIds = Set(self.members.map(\.photoId))
        return (
            groups.filter { !touched.contains($0.id) } + self.groups,
            members.filter { !touched.contains($0.groupId) && !movedPhotoIds.contains($0.photoId) } + self.members
        )
    }
}

extension SimilarEdit {
    /// 이 변경이 바꾸는 묶음과 사진. 같은 묶음의 변경은 앞의 답을 받은 뒤에 보낸다(`ChangeSender`).
    /// 묶음은 `similar:`를 붙여 사진 id와 섞이지 않게 한다. 보내지 못한 변경의 장 수에서는 빠진다(`PendingChange.photoCount`).
    var orderKeys: Set<String> {
        switch self {
        case .group(let photoIds, _): Set(photoIds)
        case .unstack(let groupId), .cover(let groupId, _): ["similar:\(groupId)"]
        case .remove(let groupId, let photoId): ["similar:\(groupId)", photoId]
        }
    }
}

/// 저장이 끝난 묶음 바꾸기 하나. 화면마다 읽어 둔 묶음에 다시 읽지 않고 넣는다(`SimilarEditable`).
/// 사진의 수정(`SavedEdit`)과 따로 둔다. 묶음을 보지 않는 화면은 이 값을 몰라도 된다.
enum SimilarSave: Sendable {
    /// 바꾼 답. 다룬 묶음만 바꾼다(`SimilarChange.applied`).
    case change(SimilarChange)
    /// 되돌린 뒤 다시 읽은 묶음 전부. 되돌리기의 답에는 묶음이 없다(api/README "비슷한 사진 묶음 쓰기").
    case all(groups: [SimilarGroup], members: [SimilarMember])
}

/// 저장한 묶음 바꾸기를 다시 읽지 않고 반영할 수 있는 값.
protocol SimilarEditable {
    mutating func apply(_ saves: [SimilarSave])
}

extension [SimilarSave] {
    /// 읽어 둔 묶음에 차례로 넣는다.
    func applied(to groups: [SimilarGroup], _ members: [SimilarMember]) -> (groups: [SimilarGroup], members: [SimilarMember]) {
        reduce((groups, members)) { current, save in
            switch save {
            case .change(let change): change.applied(to: current.0, current.1)
            case .all(let groups, let members): (groups, members)
            }
        }
    }
}
