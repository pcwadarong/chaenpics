struct SimilarGroup: Identifiable, Hashable, Sendable, Codable {
    let id: String
    /// 그리드에서 한 칸으로 겹쳐 보여줄지.
    let stacked: Bool
    let coverPhotoId: String
}

struct SimilarMember: Hashable, Sendable, Codable {
    let groupId: String
    let photoId: String
    let distance: Double
    /// 남길 한 장으로 추천한 사진.
    let keep: Bool
}
