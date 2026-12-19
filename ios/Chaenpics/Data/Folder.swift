struct Folder: Identifiable, Hashable, Sendable, Codable {
    let id: String
    /// 맨 위 폴더는 nil.
    let parentId: String?
    let name: String
    let sortOrder: Int
    let coverPhotoId: String?
    let offlinePinned: Bool
}
