/// 사람과 반려동물도 태그 한 종류다. 화면에서는 인물 탭이 따로 맡는다.
struct Tag: Identifiable, Hashable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        case person, pet, topic, occasion, mood
    }

    enum Status: String, Sendable, Codable {
        case fixed, temporary
    }

    let id: String
    let kind: Kind
    let name: String
    let status: Status
}

struct PhotoTag: Hashable, Sendable, Codable {
    let photoId: String
    let tagId: String
}
