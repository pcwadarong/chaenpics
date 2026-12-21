import Foundation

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
    var name: String
    /// 정리 화면에서 남기기로 하면 임시에서 고정이 된다.
    var status: Status
    /// 만든 시각. 이 칸을 더하기 전에 만든 태그는 비어 있다.
    var createdAt: Date? = nil
}

struct PhotoTag: Hashable, Sendable, Codable {
    let photoId: String
    let tagId: String
}

/// 사진 여러 장에 태그를 붙이고 뗀 결과.
struct TagChange: Hashable, Sendable {
    /// `PhotoChange.ID`처럼 한꺼번에 되돌릴 때 쓴다. 모두 이미 그 상태여서 바뀐 것이 없으면 nil이다.
    let id: PhotoChange.ID?
    /// 실제로 바뀐 장 수. 되돌릴 때는 고른 장 수가 아니라 이 수를 확인받는다.
    let changedCount: Int
    /// 바꾼 뒤에 고른 사진들에 붙어 있는 태그 전부. 다시 보낸 요청이면 지금 붙어 있는 태그다.
    let photoTags: [PhotoTag]
    /// 다시 보낸 요청이고, 처음 바꾼 뒤에 이미 되돌려졌다.
    var isUndone = false
}

/// 지울지 묻는 임시 태그와 그 태그가 붙어 있던 사진. 사용자가 확인한 순간의 값이라, 저장소가 지금 값과 맞춰 보는 데 쓴다.
struct TagUse: Identifiable, Hashable, Sendable {
    let tag: Tag
    /// 휴지통에 있는 사진도 들어 있다. 지우면 그 사진에서도 떨어지고, 복구한 사진에 없는 태그가 남지 않는다.
    let photoIds: Set<Photo.ID>

    var id: Tag.ID { tag.id }
}

/// 임시 태그를 지운 결과. `id`로 한꺼번에 되돌린다.
struct TagDeletion: Identifiable, Hashable, Sendable {
    let id: PhotoChange.ID
    let uses: [TagUse]
    /// 다시 보낸 요청이고, 처음 지운 뒤에 이미 되돌려졌다.
    var isUndone = false

    /// 태그가 떨어진 사진. 되돌릴 때 이 장 수를 확인받는다.
    var photoIds: Set<Photo.ID> { Set(uses.flatMap(\.photoIds)) }
}

extension Set<Tag.ID> {
    /// 붙일 태그는 true, 뗄 태그는 false. 적지 않은 태그는 그대로 둔다.
    mutating func apply(_ choices: [Tag.ID: Bool]) {
        for (tagId, isOn) in choices {
            if isOn { insert(tagId) } else { remove(tagId) }
        }
    }
}

extension Tag.Kind {
    /// 직접 만들 수 있는 종류. 사람과 반려동물은 인물 탭에서 따로 만든다.
    static let creatable: [Tag.Kind] = [.topic, .occasion, .mood]

    /// 인물 탭에서 이름을 붙이고 숨기는 종류.
    var isPerson: Bool { self == .person || self == .pet }

    /// 화면에 태그를 늘어놓는 순서. 사람과 반려동물이 먼저다.
    var chipOrder: Int {
        switch self {
        case .person, .pet: 0
        case .topic: 1
        case .occasion: 2
        case .mood: 3
        }
    }

    var groupName: String {
        switch self {
        case .person, .pet: "사람 · 반려동물"
        case .topic: "무엇"
        case .occasion: "자리"
        case .mood: "느낌"
        }
    }
}

extension Tag {
    /// 임시 태그가 목록에 남으려면 만든 뒤 이 기간 안에 `keepingPhotoCount`장 이상 써야 한다. `docs/PLAN.md` 태그 규칙 5번.
    static let trialPeriod: TimeInterval = 30 * 24 * 60 * 60
    static let keepingPhotoCount = 5

    /// 정리 화면에서 지울지 물을 태그. 만든 지 30일이 지났는데 아직 임시이고 5장 미만에 붙어 있다.
    /// 만든 날이 없는 태그는 이 칸을 더하기 전부터 쓰던 것이라 묻지 않는다. 쓰던 태그를 지우라고 권하면 안 된다.
    /// 정확히 30일이면 아직이다. 흐른 시간으로 세서 기기의 시간대와 상관없다.
    func needsCleanup(photoCount: Int, at now: Date) -> Bool {
        guard status == .temporary, Kind.creatable.contains(kind), let createdAt else { return false }
        return now.timeIntervalSince(createdAt) > Self.trialPeriod && photoCount < Self.keepingPhotoCount
    }

    /// 사진에 붙이고 뗄 때 보이는 이름. 아직 남길지 정하지 않은 태그는 "노을 · 임시"로 나온다.
    var chipTitle: String { status == .temporary ? "\(name) · 임시" : name }
}

extension [Tag] {
    /// 새 태그로 만들 수 없는 이름의 태그. 종류가 달라도 이름은 하나뿐이고, 사람과 반려동물의 이름과는 겹쳐도 된다.
    func taken(name: String) -> Tag? {
        let name = Folder.normalizedName(name)
        return first { Tag.Kind.creatable.contains($0.kind) && Folder.normalizedName($0.name) == name }
    }

    /// 이 이름을 이미 쓰는 같은 종류의 사람이나 반려동물. 사람과 반려동물끼리는 이름이 겹쳐도 된다.
    /// `excluding`은 이름을 바꾸는 본인이다.
    func takenPerson(name: String, kind: Tag.Kind, excluding id: Tag.ID? = nil) -> Tag? {
        let name = Folder.normalizedName(name)
        return first { $0.kind == kind && $0.id != id && Folder.normalizedName($0.name) == name }
    }

    /// 이름이 같은 다른 사람에게 채워 줄 이름. "이나무"이 있으면 "이나무(2)", 그것도 있으면 "이나무(3)"이다.
    func numberedPersonName(from name: String, kind: Tag.Kind, excluding id: Tag.ID? = nil) -> String {
        let base = Folder.normalizedName(name).replacing(/\s*\([0-9]+\)$/, with: "")
        var number = 2
        while takenPerson(name: "\(base)(\(number))", kind: kind, excluding: id) != nil { number += 1 }
        return "\(base)(\(number))"
    }

    /// 한쪽 이름이 다른 쪽에 들어 있는 태그. 사람과 반려동물도 본다. 띄어쓰기와 대소문자는 보지 않는다.
    /// 글자로 비교하면 "바닷가"에 "바다"가 없어서, 한글을 자모로 풀어 비교한다.
    func similar(to name: String) -> [Tag] {
        let letters = name.comparableLetters
        guard !letters.isEmpty else { return [] }
        return filter {
            let other = $0.name.comparableLetters
            return letters.contains(other) || other.contains(letters)
        }
    }

    var inChipOrder: [Tag] { sorted { ($0.kind.chipOrder, $0.name, $0.id) < ($1.kind.chipOrder, $1.name, $1.id) } }
}

extension String {
    /// 비슷한 이름을 찾을 때 비교하는 글자. 한글은 자모로 풀고 띄어쓰기는 뺀다.
    var comparableLetters: [Unicode.Scalar] {
        lowercased().decomposedStringWithCanonicalMapping.unicodeScalars.filter { !$0.properties.isWhitespace }
    }
}
