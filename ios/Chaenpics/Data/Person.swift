import Foundation

/// `faces` 한 줄. 사진에서 찾은 얼굴 하나다. 얼굴 위치(`bbox`)는 실제 사진에서 얼굴을 찾는 #17에서 읽는다.
struct Face: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let photoId: String
    /// 이름을 붙인 사람. 아직 누구인지 모르면 nil이다.
    var tagId: String?
    /// 서버는 벡터를 읽지 못하면 얼굴은 두고 이 값만 null로 준다. 저장 형식은 #17에서 정한다.
    let embedding: [Double]?
}

/// `dismissed_suggestions` 한 줄. 인물에서 숨긴 것도 여기에 남아서, 사진과 태그는 바뀌지 않는다.
struct DismissedSuggestion: Hashable, Sendable, Codable {
    enum Kind: String, Sendable, Codable {
        /// `targetId`는 사람이나 반려동물의 태그 id.
        case hiddenPerson = "hidden_person"
        /// `targetId`는 이름 없는 얼굴의 id. 얼굴 묶음은 저장하지 않아서 묶음의 얼굴마다 한 줄이다.
        case hiddenFace = "hidden_face"
    }

    let kind: Kind
    let targetId: String
    let dismissedAt: Date
}

/// 얼굴이나 사람에게 붙일 이름.
enum PersonName: Hashable, Sendable {
    case new(String)
    /// 사용자가 같은 사람이라고 고른, 이미 있는 사람.
    case existing(Tag.ID)
}

/// 얼굴에 이름을 붙이거나 두 사람을 합친 결과.
struct PersonChange: Identifiable, Hashable, Sendable {
    /// 되돌릴 때 쓴다.
    let id: PhotoChange.ID
    /// 얼굴과 사진이 속하게 된 사람.
    let tag: Tag
    let faceIds: Set<Face.ID>
    /// 태그가 바뀐 사진. 휴지통에 있는 사진도 들어 있다. 되돌릴 때는 이 장 수를 확인받는다.
    let photoIds: Set<Photo.ID>
    /// `tag`와 합쳐서 없어진 사람. 얼굴에 이름을 붙였으면 nil이다.
    var merged: Tag?
    /// `merged`가 인물 탭에서 숨겨져 있었는지. 되돌리면 다시 숨는다.
    var wasMergedHidden = false
}
