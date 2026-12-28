import Foundation

/// `faces` 한 줄. 사진에서 찾은 얼굴 하나다.
struct Face: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let photoId: String
    /// 이름을 붙인 사람. 아직 누구인지 모르면 nil이다.
    var tagId: String?
    /// 서버는 벡터를 읽지 못하면 얼굴은 두고 이 값만 null로 준다. 벡터를 만드는 모델이 없을 때 폰이 올린 얼굴은 `[]`이다.
    let embedding: [Double]?
    /// 사진 안의 얼굴 위치. 서버의 값이 이 모양이 아니거나, 이 칸을 읽기 전에 폰에 받아 둔 목록이면 nil이다.
    var bbox: FaceBox?
    /// 서버에 벡터가 있는지(`has_embedding`). 받아 둔 목록은 벡터를 따로 두어(`FaceVectors`) `embedding`이 nil이어도 이 값은 참일 수 있다.
    /// 참인데 `embedding`이 nil이면 벡터가 아직 폰에 오지 않은 얼굴이다.
    let hasEmbedding: Bool

    /// `hasEmbedding`을 주지 않으면 `embedding`이 비어 있지 않은지로 정한다. 벡터가 든 `GET /faces`의 얼굴과 같다.
    init(id: String, photoId: String, tagId: String?, embedding: [Double]?, bbox: FaceBox? = nil, hasEmbedding: Bool? = nil) {
        self.id = id
        self.photoId = photoId
        self.tagId = tagId
        self.embedding = embedding
        self.bbox = bbox
        self.hasEmbedding = hasEmbedding ?? !(embedding ?? []).isEmpty
    }

    /// 벡터를 붙이거나 뗀 같은 얼굴.
    func with(embedding: [Double]?) -> Face {
        Face(id: id, photoId: photoId, tagId: tagId, embedding: embedding, bbox: bbox, hasEmbedding: hasEmbedding)
    }
}

extension Face {
    /// 얼굴 위치를 읽지 못하면 얼굴은 두고 위치만 nil로 둔다. 한 얼굴의 위치 때문에 목록 전체를 못 읽으면 안 된다.
    /// `has_embedding`이 없으면(벡터가 든 `GET /faces`, 옛 서버, 버전 3 캐시의 줄) 벡터로 정한다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let embedding = try container.decodeIfPresent([Double].self, forKey: .embedding)
        self.init(
            id: try container.decode(String.self, forKey: .id),
            photoId: try container.decode(String.self, forKey: .photoId),
            tagId: try container.decodeIfPresent(String.self, forKey: .tagId),
            embedding: embedding,
            bbox: try? container.decodeIfPresent(FaceBox.self, forKey: .bbox),
            hasEmbedding: try container.decodeIfPresent(Bool.self, forKey: .hasEmbedding)
        )
    }
}

/// 사진 안의 얼굴 위치. 사진 크기에 대한 비율(0~1)이고 원점은 왼쪽 위다(api/README "얼굴 올리기").
struct FaceBox: Hashable, Sendable, Codable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

/// 폰이 찾아 서버에 올릴 얼굴(`POST /faces`). 이름은 서버에서 비어 있고, 이름은 `nameFaces`로 붙인다.
struct DetectedFace: Hashable, Sendable, Codable {
    let id: Face.ID
    let photoId: Photo.ID
    let bbox: FaceBox
    /// 얼굴 벡터 모델이 앱에 없으면 비어 있다(`FaceEmbeddingAnalyzer`).
    var embedding: [Double] = []
}

/// `POST /faces`의 답.
struct AddedFaces: Hashable, Sendable, Decodable {
    /// 이번에 더한 얼굴. 같은 사진에 이미 있던 id는 여기 없다.
    var added: [Face]
    /// 같은 사진에 벡터 없이 있던 얼굴에 이번에 벡터를 채운 것. 이름, 숨김, 위치는 그대로다.
    var filled: [Face] = []
    /// 다른 사진의 얼굴이 이미 쓰는 id라 건너뛴 것. 앱의 id 규칙이 겹쳤다는 뜻이다.
    var skipped: [Face.ID]
    /// 같은 id인데 서버의 위치와 겹침(IoU)이 0.5보다 작거나 서버에 위치가 없어 벡터를 채우지 않은 것. 다시 찾아 얼굴 수가 바뀌어 id가 옆 얼굴을 가리킬 수 있어서다.
    var mismatched: [Face.ID] = []

    init(added: [Face], filled: [Face] = [], skipped: [Face.ID], mismatched: [Face.ID] = []) {
        self.added = added
        self.filled = filled
        self.skipped = skipped
        self.mismatched = mismatched
    }

    /// 채우기 전의 서버는 `filled`와 `mismatched`를 주지 않는다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        added = try container.decode([Face].self, forKey: .added)
        filled = try container.decodeIfPresent([Face].self, forKey: .filled) ?? []
        skipped = try container.decode([Face.ID].self, forKey: .skipped)
        mismatched = try container.decodeIfPresent([Face.ID].self, forKey: .mismatched) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case added, filled, skipped, mismatched
    }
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

/// 얼굴에 이름을 붙이거나 떼거나 두 사람을 합친 결과.
struct PersonChange: Identifiable, Hashable, Sendable {
    /// 되돌릴 때 쓴다.
    let id: PhotoChange.ID
    /// 얼굴과 사진이 속하게 된 사람. 이름을 뗐으면(`isUnname`) 얼굴과 사진에서 떨어진 사람이다.
    let tag: Tag
    let faceIds: Set<Face.ID>
    /// 태그가 바뀐 사진. 휴지통에 있는 사진도 들어 있다. 되돌릴 때는 이 장 수를 확인받는다.
    let photoIds: Set<Photo.ID>
    /// `tag`와 합쳐서 없어진 사람. 얼굴에 이름을 붙였으면 nil이다.
    var merged: Tag?
    /// `merged`가 인물 탭에서 숨겨져 있었는지. 되돌리면 다시 숨는다.
    var wasMergedHidden = false
    /// "이 사람이 아니에요"로 얼굴에서 이름을 뗐다(`unnameFaces`).
    var isUnname = false
    /// 같이 고른 사진 중 얼굴 없이 태그만 붙어 있던 사진에서 뗀 태그(`editTags`). 서버에는 따로 기록돼서 되돌릴 때 함께 되돌린다.
    /// 되돌렸으면 nil이 된다.
    var tagOnly: TagOnlyRemoval?
    /// `id`의 기록(얼굴 쪽)이 아직 되돌릴 것으로 남았다. 태그만 뗀 기록뿐이거나 얼굴 쪽을 먼저 되돌렸으면 false다.
    var hasFacePart = true

    /// 태그가 떨어지거나 붙은 사진 전부. 뗀 뒤 화면에 적는 데 쓴다.
    var allPhotoIds: Set<Photo.ID> { photoIds.union(tagOnly?.photoIds ?? []) }
    /// 아직 되돌릴 장 수. 알림과 되돌리기 확인에 보인다. 태그만 뗀 쪽은 서버가 실제로 바꾼 장 수다.
    var photoCount: Int { (hasFacePart ? photoIds.count : 0) + (tagOnly?.changedCount ?? 0) }
}

/// "이 사람이 아니에요"에서 얼굴이 없는 사진의 태그를 뗀 기록.
/// 서버는 바뀐 장 수만 알려 준다. 그사이 다른 기기가 먼저 뗀 사진이 있으면 `changedCount`가 `photoIds`보다 적고,
/// 되돌릴 때는 고른 장 수가 아니라 이 수를 확인받아야 서버가 받는다.
struct TagOnlyRemoval: Hashable, Sendable {
    let id: PhotoChange.ID
    /// 서버가 실제로 태그를 뗀 장 수.
    let changedCount: Int
    /// 떼려고 보낸 사진. 이 중 `changedCount`장이 바뀌었다.
    let photoIds: Set<Photo.ID>
}
