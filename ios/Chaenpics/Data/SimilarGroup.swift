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
