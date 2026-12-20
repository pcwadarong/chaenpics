import Foundation

struct Folder: Identifiable, Hashable, Sendable, Codable {
    let id: String
    /// 맨 위 폴더는 nil.
    let parentId: String?
    let name: String
    let sortOrder: Int
    let coverPhotoId: String?
    let offlinePinned: Bool
    /// 만들거나, 이름을 바꾸거나, 사진이 들어오고 나간 마지막 시각. 하위 폴더의 변화는 들어 있지 않다.
    var updatedAt: Date
}

extension Folder {
    /// 저장하고 비교할 때 쓰는 이름. 맥에서 온 한글은 자모가 풀려 있어 완성형으로 맞춘다.
    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
}
