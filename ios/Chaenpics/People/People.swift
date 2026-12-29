import Foundation

/// 인물 탭의 타일 하나. 사람이나 반려동물이다.
struct Person: Identifiable, Hashable, Sendable {
    let tag: Tag
    let photoCount: Int
    /// 타일에 보일 사진. 태그가 붙은 사진이 없으면 nil이다.
    let facePhotoId: Photo.ID?
    /// `facePhotoId`에서 이 사람의 얼굴 위치. 얼굴이 없는 사진이거나 위치를 모르면 nil이고, 타일은 사진 전체를 보여준다.
    var faceBox: FaceBox? = nil

    var id: Tag.ID { tag.id }
}

/// 아직 이름이 없는, 같은 사람으로 묶인 얼굴들.
struct UnknownFace: Identifiable, Hashable, Sendable {
    /// 묶음의 얼굴 하나.
    struct Member: Identifiable, Hashable, Sendable {
        let id: Face.ID
        let photoId: Photo.ID
        let box: FaceBox?
    }

    let faceIds: Set<Face.ID>
    /// 최근에 찍은 순서다.
    let photoIds: [Photo.ID]
    /// 사진마다 이 얼굴의 위치. 위치를 모르는 사진은 없고, 그 사진은 전체를 보여준다.
    var boxes: [Photo.ID: FaceBox] = [:]
    /// 얼굴마다 하나. `photoIds` 순서이고 한 사진 안에서는 id 순서다. 한 사진에 이 묶음의 얼굴이 둘일 수 있다.
    var members: [Member] = []

    /// 묶음은 저장하지 않아서 id가 없다.
    var id: Face.ID { faceIds.min() ?? "" }

    /// `members`는 사진 순서, 한 사진 안에서는 id 순서여야 한다.
    init(members: [Member]) {
        self.members = members
        faceIds = Set(members.map(\.id))
        var seen = Set<Photo.ID>()
        photoIds = members.map(\.photoId).filter { seen.insert($0).inserted }
        // 한 사진에 같은 사람의 얼굴이 둘 이상이면 위치를 아는 얼굴 중 id가 앞선 것이라, 다시 읽어도 같은 얼굴이 나온다.
        for member in members where boxes[member.photoId] == nil {
            if let box = member.box { boxes[member.photoId] = box }
        }
    }

    init(faceIds: Set<Face.ID>, photoIds: [Photo.ID], boxes: [Photo.ID: FaceBox] = [:]) {
        self.faceIds = faceIds
        self.photoIds = photoIds
        self.boxes = boxes
    }

    /// 고른 얼굴만 남긴 묶음. 사진은 고른 얼굴이 나온 것만 남아, 이름을 붙일 장 수와 서버에 보낼 얼굴이 고른 것과 같다.
    /// 뺀 얼굴만 나온 사진은 빠지고, 고른 얼굴과 뺀 얼굴이 함께 나온 사진은 남는다.
    func only(_ picked: Set<Face.ID>) -> UnknownFace {
        UnknownFace(members: members.filter { picked.contains($0.id) })
    }
}

/// 이름 붙은 사람의 화면에서 넣을지 보여줄 묶음 하나(`People.recommendations`).
struct FaceRecommendation: Identifiable, Hashable, Sendable {
    /// 묶음에서 그 사람과 닮은 얼굴만 남긴 것.
    let face: UnknownFace
    /// 남긴 얼굴 중 그 사람과 가장 먼 거리. 이 순서로 보인다.
    let distance: Double
    /// 처음에 골라 둘 얼굴. 묶기 기준 안이고 다른 사람과 헷갈리지 않는 얼굴이다.
    let prechecked: Set<Face.ID>

    var id: Face.ID { face.id }
}

/// 사람의 연결 보기에서 고른 사진에 "이 사람이 아니에요"를 누른 것. 누른 순간의 값으로 정해 둔다.
struct UnnameTarget: Hashable, Sendable {
    let person: Tag
    /// 고른 사진에 나온 그 사람의 얼굴 전부. 한 사진에 둘이면 둘 다다.
    let faceIds: Set<Face.ID>
    /// 그 얼굴이 나온 사진. 서버가 확인하는 장 수다(`unnameFaces`).
    let facePhotoIds: Set<Photo.ID>
    /// 얼굴이 나왔고 태그도 붙어 있어, 얼굴을 떼면 태그가 떨어지는 사진.
    let untaggedPhotoIds: Set<Photo.ID>
    /// 얼굴 없이 태그만 붙은 사진. 태그만 뗀다(`editTags`).
    let tagOnlyPhotoIds: Set<Photo.ID>

    /// 태그가 떨어지는 사진 전부. 확인받는 장 수다.
    var photoIds: Set<Photo.ID> { untaggedPhotoIds.union(tagOnlyPhotoIds) }
    var isEmpty: Bool { faceIds.isEmpty && tagOnlyPhotoIds.isEmpty }
}

/// 인물 탭에서만 보이는 것을 바꾼 것. 사진에 붙은 태그와 이름은 다른 탭도 읽어서 `SavedEdit`으로 알린다.
enum PeopleEdit: Sendable {
    /// nil이면 다시 이름 없는 얼굴이 된다.
    case faces(Set<Face.ID>, Tag.ID?)
    case removed(Tag.ID)
    case hidden(DismissedSuggestion.Kind, Set<String>, Bool)
    /// 이 얼굴들에 그 사람을 제안했더니 "아니에요"라고 했다. false면 그 기록을 거둔다(뺀 얼굴의 이름 붙이기를 되돌림).
    case rejectedSuggestion(Set<Face.ID>, Tag.ID, Bool)
    /// 몇 개만 골라 이름을 붙이고 남은 얼굴. 기다리지 않고 이어서 이름을 적게 카드에 바로 다음으로 보여준다.
    case showFirst(Set<Face.ID>)
}

/// 인물 탭에 보여줄 값.
struct People: Sendable, PhotoEditable {
    /// 최근에 찍은 순서다.
    private(set) var photos: [Photo]
    private(set) var photoTags: Set<PhotoTag>
    private var faces: [Face]
    private var hiddenPersonIds: Set<Tag.ID>
    private var hiddenFaceIds: Set<Face.ID>
    /// 이름 없는 얼굴마다 처음 읽을 때 묶인 묶음의 번호(`clusterNumbers`).
    private let clusterNumbers: [Face.ID: Int]
    /// 처음 읽을 때 숨겨 있던 묶음의 번호마다, 가까운 묶음끼리 이어지게 늘어놓은 자리(`FaceClusterer.nearestChain`).
    private let hiddenClusterRanks: [Int: Int]
    /// 이름 없는 얼굴마다 닮은 사람과의 거리(`NameSuggester.nearby`). 숨긴 얼굴도 재 두어 다시 보이게 해도 바로 묻는다.
    /// 처음 읽을 때 전체를 재고, 그 뒤 이름을 붙이거나 합치거나 되돌리면 바뀐 것만 다시 잰다(`NearbyWork`).
    private var nearbyPeople: [Face.ID: [Tag.ID: Double]]
    private var rejectedSuggestions: [Face.ID: Set<Tag.ID>]
    /// 벡터가 아직 다 오지 않았으면 거리를 재지 않고 묻지도 추천하지도 않는다.
    private let suggestsNames: Bool
    private let loadId = UUID()
    /// 사진, 태그, 폴더, 숨김이 바뀔 때마다 새 값이다. 화면이 센 것을 다시 쓸지 가른다(`ConnectionsScreen`).
    private(set) var version = UUID()
    /// 얼굴의 이름이 바뀐 횟수. 다시 잰 것이 어느 때의 얼굴로 잰 것인지 가른다.
    private var revision = 0
    /// 얼굴이 빠졌는데 아직 다시 재지 않은 사람과 빠진 때. 빠진 얼굴로 잰 거리가 남아 있어 그 얼굴 때문에 닮았다고 볼 수 있다.
    /// 다시 잴 때까지(수십 ms) 묻지도 추천하지도 않는다. 다른 사람과 견줄 때는 센다.
    private var staleTags: [Tag.ID: Int] = [:]
    /// 이름 없는 얼굴로 새로 들어왔는데 아직 다시 재지 않은 얼굴과 들어온 때. 거리 표에 그 얼굴의 옛 줄(이름이 있기 전이나
    /// 휴지통에 가기 전에 잰 것)이 남아 있으면, 그사이 떼어 낸 사람을 다시 묻거나 추천할 수 있다. 다시 잴 때까지 줄을 비워 둔다.
    private var staleRows: [Face.ID: Int] = [:]
    /// 아직 `NearbyWork`로 넘기지 않은 바뀐 얼굴과 사람.
    private var pendingUnnamed: Set<Face.ID> = []
    private var pendingShrunk: Set<Tag.ID> = []
    private var pendingAdded: Set<Face.ID> = []
    /// 거리 표에 이름 붙은 얼굴 전체와 잰 줄이 있는 이름 없는 얼굴(휴지통 사진 빼고). 휴지통에서 꺼낸 사진의 얼굴처럼 여기 없는 얼굴이
    /// 들어오면 전체와 잰다. 바뀐 사람과의 거리만 재면 다른 사람이 빠진 반쪽 줄이 되어, 더 가까운 사람이 있어도 미리 골라진다.
    private var measured: Set<Face.ID> = []
    /// 이 얼굴이 든 묶음을 맨 앞에 둔다(`PeopleEdit.showFirst`). 다시 읽으면 사진이 많은 순으로 돌아간다.
    private var shownFirst: Set<Face.ID> = []
    /// 숨긴 사람까지. 사진이 많은 사람부터다.
    private var everyone: [Person] = []

    /// 사람과 반려동물이 아닌 태그까지 모두 있다.
    private(set) var tags: [Tag]
    private(set) var folders: [Folder]
    /// 고른 사진을 옮기는 시트가 쓴다(`MoveDestinations`). 읽지 못했으면 nil이다.
    let inboxId: Folder.ID?
    private(set) var unknownFaces: [UnknownFace] = []
    private(set) var hiddenFaces: [UnknownFace] = []

    init(
        photos: [Photo], folders: [Folder], tags: [Tag], photoTags: [PhotoTag], faces: [Face], dismissed: [DismissedSuggestion],
        rejectedSuggestions: [Face.ID: Set<Tag.ID>] = [:], inboxId: Folder.ID? = nil
    ) {
        self.photos = photos
        self.folders = folders
        self.inboxId = inboxId
        self.tags = tags
        self.photoTags = Set(photoTags)
        self.faces = faces
        hiddenPersonIds = Set(dismissed.filter { $0.kind == .hiddenPerson }.map(\.targetId))
        hiddenFaceIds = Set(dismissed.filter { $0.kind == .hiddenFace }.map(\.targetId))
        (clusterNumbers, hiddenClusterRanks) = Self.clusterNumbers(faces, shown: Set(photos.map(\.id)), hidden: hiddenFaceIds)
        self.rejectedSuggestions = rejectedSuggestions
        // 휴지통에 있는 사진의 얼굴은 재지 않는다. 숨긴 얼굴은 재 두되 인물 탭에 보이지 않아 묻지 않는다(`unknownFaces`만 묻는다).
        // 벡터가 아직 다 오지 않았으면 묻지 않는다. 그 사람의 벡터가 빠진 채 견주면 닮은 다른 사람을 물을 수 있다.
        // 묶기는 그대로 한다. 벡터가 없는 얼굴은 혼자 보이고, 묶인 얼굴끼리는 어느 둘도 기준값 안이라 틀리게 묶이지 않는다.
        suggestsNames = !faces.contains { $0.hasEmbedding && $0.embedding == nil }
        let shown = Set(photos.map(\.id))
        let unknown = faces.filter { $0.tagId == nil && shown.contains($0.photoId) }
        nearbyPeople = suggestsNames ? NameSuggester.nearby(unknown: unknown, named: faces.filter { $0.tagId != nil }) : [:]
        measured = Set(unknown.map(\.id))
        summarize()
    }

    var persons: [Person] { everyone.filter { $0.tag.kind == .person && !isHidden($0.id) } }
    var pets: [Person] { everyone.filter { $0.tag.kind == .pet && !isHidden($0.id) } }
    var hiddenPeople: [Person] { everyone.filter { isHidden($0.id) } }

    /// "기존 인물"에서 이름 없는 얼굴을 넣을 수 있는 사람. `first`(카드가 물은 닮은 사람)가 맨 앞, 나머지는 인물 탭과 같은 순서이고
    /// 숨긴 사람은 맨 뒤다. 숨긴 사람의 얼굴이 또 나왔을 때도 그 사람에게 넣을 수 있어야 해서다. 반려동물은 얼굴이 없어 넣지 않는다.
    func namingCandidates(first: Tag.ID? = nil) -> [Person] {
        let shown = persons
        return shown.filter { $0.id == first } + shown.filter { $0.id != first } + hiddenPeople.filter { $0.tag.kind == .person }
    }

    func isHidden(_ id: Tag.ID) -> Bool { hiddenPersonIds.contains(id) }
    /// 숨긴 사람도 준다.
    func person(_ id: Tag.ID) -> Person? { everyone.first { $0.id == id } }

    /// 폴더와 상관없이 이 사람이 나온 사진. 최근에 찍은 순서다.
    func photos(of id: Tag.ID) -> [Photo] { photos.filter { photoTags.contains(PhotoTag(photoId: $0.id, tagId: id)) } }
    /// 이 사람의 태그가 붙은 장 수와, 그중 휴지통에 있는 장 수. 합치면 휴지통에 있는 사진의 태그도 바뀐다.
    func taggedCount(of id: Tag.ID) -> (all: Int, trashed: Int) {
        let all = photoTags.count { $0.tagId == id }
        return (all, all - photos(of: id).count)
    }
    func photo(_ id: Photo.ID) -> Photo? { photos.first { $0.id == id } }
    func fileName(of photoId: Photo.ID) -> String? { photo(photoId)?.fileName }

    /// 이 묶음이 닮은, 이름 붙은 사람. 숨긴 사람과 반려동물은 묻지 않는다.
    /// 이름을 붙이거나 되돌린 얼굴은 다시 잴 때까지(`NearbyWork`) 견주지 않는다. 그동안은 묻지 않을 뿐 틀리게 묻지 않는다.
    func suggestion(for face: UnknownFace) -> Person? {
        let suggested = NameSuggester.suggestion(
            for: face.faceIds, nearby: nearbyPeople, rejected: rejectedSuggestions,
            exists: { person($0) != nil }, canSuggest: canSuggest
        )
        return suggested.flatMap(person)
    }

    /// 묻거나 추천할 수 있는 사람. 지금 있고 숨기지 않은 사람이며, 얼굴이 빠진 뒤 아직 다시 재지 않은 사람은 뺀다.
    private func canSuggest(_ id: Tag.ID) -> Bool {
        person(id)?.tag.kind == .person && !isHidden(id) && staleTags[id] == nil
    }

    /// 이 사람에게 넣을지 보여줄 이름 없는 얼굴. 묶음 하나가 한 칸이고 가까운 순서다(`NameSuggester.recommended`).
    /// 숨긴 얼굴, 휴지통 사진의 얼굴, 아니라고 한 얼굴은 없다. 숨긴 사람과 반려동물, 벡터를 아직 다 받지 못했으면 비어 있다.
    func recommendations(for id: Tag.ID) -> [FaceRecommendation] {
        guard suggestsNames, canSuggest(id) else { return [] }
        return unknownFaces.compactMap { face -> FaceRecommendation? in
            let found = NameSuggester.recommended(
                id, among: face.members.map(\.id), nearby: nearbyPeople, rejected: rejectedSuggestions,
                exists: { person($0) != nil }
            )
            guard let farthest = found.map(\.distance).max() else { return nil }
            return FaceRecommendation(
                face: face.only(Set(found.map(\.id))), distance: farthest,
                prechecked: Set(found.filter(\.isPrechecked).map(\.id))
            )
        }
        .sorted { ($0.distance, $0.id) < ($1.distance, $1.id) }
    }

    /// 고른 사진에서 그 사람을 뗄 것. 그 사람의 얼굴은 모두 이름을 떼고, 얼굴 없이 태그만 붙은 사진은 태그를 뗀다.
    func unnameTarget(of photoIds: Set<Photo.ID>, from tagId: Tag.ID) -> UnnameTarget? {
        guard let tag = tags.first(where: { $0.id == tagId && $0.kind == .person }) else { return nil }
        let faces = faces.filter { $0.tagId == tagId && photoIds.contains($0.photoId) }
        let facePhotoIds = Set(faces.map(\.photoId))
        let tagged = Set(photoTags.filter { $0.tagId == tagId && photoIds.contains($0.photoId) }.map(\.photoId))
        return UnnameTarget(
            person: tag, faceIds: Set(faces.map(\.id)), facePhotoIds: facePhotoIds,
            untaggedPhotoIds: tagged.intersection(facePhotoIds), tagOnlyPhotoIds: tagged.subtracting(facePhotoIds)
        )
    }

    /// 고른 사진의 태그를 바꾸는 시트가 쓴다. 사람과 반려동물도 들어 있다.
    var allTags: [Tag] { tags.inChipOrder }

    func tagIds(of photos: [Photo]) -> [Photo.ID: Set<Tag.ID>] {
        let ids = Set(photos.map(\.id))
        let byPhoto = Dictionary(grouping: photoTags.filter { ids.contains($0.photoId) }, by: \.photoId)
        return Dictionary(uniqueKeysWithValues: photos.map { photo in (photo.id, Set(byPhoto[photo.id]?.map(\.tagId) ?? [])) })
    }

    /// 고른 사진을 옮기려고 새로 만든 폴더.
    mutating func addFolder(_ folder: Folder) {
        if !folders.contains(where: { $0.id == folder.id }) { folders.append(folder) }
        version = UUID()
    }

    /// 여러 묶음에서 고른 얼굴을 이름 붙일 묶음 하나로. 사진은 최근에 찍은 순서, 한 사진 안에서는 id 순서다(`UnknownFace.init(members:)`).
    func unknownFace(of faceIds: Set<Face.ID>) -> UnknownFace {
        let order = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, $0) })
        return UnknownFace(members: unknownFaces.flatMap(\.members).filter { faceIds.contains($0.id) }
            .sorted { (order[$0.photoId] ?? .max, $0.id) < (order[$1.photoId] ?? .max, $1.id) })
    }

    /// 지난번 뒤로 바뀐 얼굴을 다시 잴 일. 없거나 거리를 재지 않는 중이면 nil이다. 메인 액터에서 바뀐 바로 뒤에 불러 그때의 얼굴을 담는다.
    mutating func takeNearbyWork() -> NearbyWork? {
        defer { (pendingUnnamed, pendingShrunk, pendingAdded) = ([], [], []) }
        let unknown = shownUnknownFaces()
        noteNewcomers(unknown)
        guard suggestsNames, !(pendingUnnamed.isEmpty && pendingShrunk.isEmpty && pendingAdded.isEmpty) else { return nil }
        return NearbyWork(
            loadId: loadId, revision: revision, unknown: unknown, named: faces.filter { $0.tagId != nil },
            unnamed: pendingUnnamed, shrunk: pendingShrunk, added: pendingAdded
        )
    }

    /// 휴지통 사진의 얼굴은 빼고, 숨긴 얼굴은 넣는다.
    private func shownUnknownFaces() -> [Face] {
        let shown = Set(photos.map(\.id))
        return faces.filter { $0.tagId == nil && shown.contains($0.photoId) }
    }

    /// 전체와 잰 줄이 없는 이름 없는 얼굴을 다음 일에서 전체와 재게 한다. 휴지통으로 간 얼굴은 빼서, 꺼내면 다시 전체와 잰다.
    /// 들어온 얼굴의 옛 줄은 다시 잴 때까지 지운다(`staleRows`).
    private mutating func noteNewcomers(_ unknown: [Face]) {
        let ids = Set(unknown.map(\.id))
        let newcomers = ids.subtracting(measured)
        pendingUnnamed.formUnion(newcomers)
        measured = ids
        guard !newcomers.isEmpty else { return }
        revision += 1
        dropRows(of: newcomers)
    }

    /// 다시 잴 때까지 이 얼굴들의 거리를 쓰지 않는다. 그 전에 시작한 일이 옛 줄을 되살려 붙여도 다시 지운다(`apply(_:)`).
    private mutating func dropRows(of faceIds: Set<Face.ID>) {
        for faceId in faceIds {
            nearbyPeople[faceId] = nil
            staleRows[faceId] = revision
        }
    }

    /// 다음 `NearbyWork`가 고쳐 만들 지금의 거리 표. 다른 읽기의 일이면 nil이다.
    func nearby(for work: NearbyWork) -> [Face.ID: [Tag.ID: Double]]? { work.loadId == loadId ? nearbyPeople : nil }

    /// 다시 잰 거리 표로 바꾼다. 그사이 인물 탭을 다시 읽었으면 버린다. 이 일을 만든 뒤에 또 바뀐 사람은 다음 일이 맡아 그대로 둔다.
    mutating func apply(_ result: NearbyResult) {
        guard result.loadId == loadId else { return }
        staleTags = staleTags.filter { $0.value > result.revision }
        staleRows = staleRows.filter { $0.value > result.revision }
        nearbyPeople = staleRows.isEmpty ? result.nearby : result.nearby.filter { staleRows[$0.key] == nil }
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        photos.apply(savedEdits)
        for saved in savedEdits {
            switch saved {
            case .tags(let photoId, let choices):
                for (tagId, isOn) in choices {
                    let photoTag = PhotoTag(photoId: photoId, tagId: tagId)
                    if isOn { photoTags.insert(photoTag) } else { photoTags.remove(photoTag) }
                }
            case .newTag(let tag):
                if let index = tags.firstIndex(where: { $0.id == tag.id }) { tags[index] = tag } else { tags.append(tag) }
            case .removedTag(let tagId): tags.removeAll { $0.id == tagId }
            // 다른 화면(다른 탭의 사진 정보)에서 붙이거나 뗀 이름. 이 값에서 바꾼 것이면 이미 같아 아무것도 바뀌지 않는다.
            case .faces(let faceIds, let tagId): setTag(tagId, of: faceIds)
            default: break
            }
        }
        noteNewcomers(shownUnknownFaces())
        summarize()
    }

    mutating func apply(_ edit: PeopleEdit) {
        defer { summarize() }
        switch edit {
        case .faces(let faceIds, let tagId): setTag(tagId, of: faceIds)
        case .removed(let tagId):
            tags.removeAll { $0.id == tagId }
            hiddenPersonIds.remove(tagId)
        case .hidden(.hiddenPerson, let ids, let isHidden):
            hiddenPersonIds = isHidden ? hiddenPersonIds.union(ids) : hiddenPersonIds.subtracting(ids)
        case .hidden(.hiddenFace, let ids, let isHidden):
            hiddenFaceIds = isHidden ? hiddenFaceIds.union(ids) : hiddenFaceIds.subtracting(ids)
        case .rejectedSuggestion(let faceIds, let tagId, true):
            for faceId in faceIds { rejectedSuggestions[faceId, default: []].insert(tagId) }
        case .showFirst(let faceIds): shownFirst = faceIds
        case .rejectedSuggestion(let faceIds, let tagId, false):
            for faceId in faceIds {
                rejectedSuggestions[faceId]?.remove(tagId)
                if rejectedSuggestions[faceId]?.isEmpty == true { rejectedSuggestions[faceId] = nil }
            }
        }
    }

    private mutating func setTag(_ tagId: Tag.ID?, of faceIds: Set<Face.ID>) {
        revision += 1
        for index in faces.indices where faceIds.contains(faces[index].id) && faces[index].tagId != tagId {
            let id = faces[index].id
            if let old = faces[index].tagId {
                staleTags[old] = revision
                pendingShrunk.insert(old)
            }
            if tagId == nil {
                pendingUnnamed.insert(id)
                pendingAdded.remove(id)
                dropRows(of: [id])
            } else {
                pendingAdded.insert(id)
                pendingUnnamed.remove(id)
            }
            faces[index].tagId = tagId
        }
    }

    private mutating func summarize() {
        photos.sort { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
        version = UUID()
        let order = Dictionary(uniqueKeysWithValues: photos.enumerated().map { ($1.id, $0) })
        let photoIdsByTag = Dictionary(grouping: photoTags.filter { order[$0.photoId] != nil }, by: \.tagId)
            .mapValues { $0.map(\.photoId).sorted { order[$0]! < order[$1]! } }
        let faceBoxesByTag = Dictionary(grouping: faces.filter { $0.tagId != nil }, by: \.tagId!)
            .mapValues { faces in (photoIds: Set(faces.map(\.photoId)), boxes: Self.boxes(of: faces)) }

        everyone = tags.filter(\.kind.isPerson).map { tag in
            let photoIds = photoIdsByTag[tag.id] ?? []
            let named = faceBoxesByTag[tag.id]
            // 얼굴 둘레를 잘라 보일 수 있는 사진, 얼굴이 있는 사진, 아무 사진 순으로 고른다.
            let facePhotoId = photoIds.first { named?.boxes[$0] != nil }
                ?? photoIds.first { named?.photoIds.contains($0) == true } ?? photoIds.first
            return Person(
                tag: tag, photoCount: photoIds.count, facePhotoId: facePhotoId,
                faceBox: facePhotoId.flatMap { named?.boxes[$0] }
            )
        }
        .sorted { ($1.photoCount, $0.tag.name, $0.id) < ($0.photoCount, $1.tag.name, $1.id) }

        // 휴지통에 있는 사진의 얼굴은 확인할 장 수에 들어가지 않게 뺀다.
        let unnamed = faces.filter { $0.tagId == nil && order[$0.photoId] != nil }
        let unknown = grouped(unnamed.filter { !hiddenFaceIds.contains($0.id) }, order: order)
        // 남은 얼굴이 묶음 둘로 나뉘어 있으면 그 둘이 사진이 많은 순으로 앞에 온다.
        let shownFirst = shownFirst
        let isFirst = { (face: UnknownFace) in !face.faceIds.isDisjoint(with: shownFirst) }
        unknownFaces = unknown.filter(isFirst) + unknown.filter { !isFirst($0) }
        // 숨긴 것은 가까운 묶음끼리 이어 둔다. 기준값 때문에 여러 묶음으로 나뉜 같은 사람이 "이름 없는 얼굴" 격자에서 나란히 보인다.
        // 처음 읽은 뒤에 숨긴 묶음은 자리가 없어 다시 읽을 때까지 뒤에 사진이 많은 순으로 둔다.
        let ranks = hiddenClusterRanks
        let clusterNumbers = clusterNumbers
        let rank = { (face: UnknownFace) in clusterNumbers[face.id].flatMap { ranks[$0] } ?? Int.max }
        hiddenFaces = grouped(unnamed.filter { hiddenFaceIds.contains($0.id) }, order: order)
            .enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// 벡터가 가까운 얼굴끼리 묶는다(`FaceClusterer`). 벡터가 없거나(`nil`) 빈(`[]`) 얼굴은 누구와 같은지 모르니 묶지 않는다.
    /// 함께 묶으면 다른 사람에게 한 번에 같은 이름이 붙는다. 숨긴 얼굴과 보이는 얼굴은 따로 묶어서, 숨긴 것과 닮은 새 얼굴은 다시 보인다.
    ///
    /// 묶기는 얼굴 수의 제곱만큼 걸려서 처음 만들 때 한 번만 한다(`PeopleModel`이 메인 액터 밖에서 만든다).
    /// 그 뒤 이름 붙이기, 숨기기, 휴지통으로 바뀐 것은 메인 액터에서 그 묶음을 나누거나 얼굴을 빼기만 한다(`grouped`).
    /// 묶음에서 얼굴을 빼도 남은 얼굴끼리는 여전히 기준값 안이라 틀리게 묶이지 않는다.
    /// 처음에 없던 얼굴(이름을 되돌린 얼굴, 휴지통에서 꺼낸 사진의 얼굴)은 다시 읽을 때까지 혼자 보인다.
    ///
    /// 숨긴 묶음은 사진이 많은 묶음에서 시작해 가까운 것끼리 이어지는 자리도 함께 준다. 숨긴 묶음은 적어서 묶음 수의 제곱이어도 괜찮다.
    private static func clusterNumbers(
        _ faces: [Face], shown: Set<Photo.ID>, hidden: Set<Face.ID>
    ) -> (numbers: [Face.ID: Int], hiddenRanks: [Int: Int]) {
        let unnamed = faces.filter { $0.tagId == nil && shown.contains($0.photoId) }
        let visible = FaceClusterer.clusters(unnamed.filter { !hidden.contains($0.id) })
        let hiddenClusters = FaceClusterer.clusters(unnamed.filter { hidden.contains($0.id) })
            .map { cluster in (cluster: cluster, photoCount: Set(cluster.map(\.photoId)).count) }
            .sorted { ($1.photoCount, $0.cluster[0].id) < ($0.photoCount, $1.cluster[0].id) }
            .map(\.cluster)
        var numbers: [Face.ID: Int] = [:]
        for (number, cluster) in (visible + hiddenClusters).enumerated() {
            for face in cluster { numbers[face.id] = number }
        }
        var ranks: [Int: Int] = [:]
        for (rank, index) in FaceClusterer.nearestChain(hiddenClusters).enumerated() { ranks[visible.count + index] = rank }
        return (numbers, ranks)
    }

    private func grouped(_ faces: [Face], order: [Photo.ID: Int]) -> [UnknownFace] {
        // 처음에 묶지 않은 얼굴은 다른 얼굴과 겹치지 않는 자기 id를 묶음 이름으로 쓴다.
        let byCluster = Dictionary(grouping: faces) { (face: Face) -> String in
            if let number = clusterNumbers[face.id] { String(number) } else { "face:" + face.id }
        }
        return byCluster.values
            .map { (faces: [Face]) -> UnknownFace in
                UnknownFace(members: faces
                    .sorted { (order[$0.photoId]!, $0.id) < (order[$1.photoId]!, $1.id) }
                    .map { UnknownFace.Member(id: $0.id, photoId: $0.photoId, box: $0.bbox) })
            }
            .sorted { ($1.photoIds.count, $0.id) < ($0.photoIds.count, $1.id) }
    }

    /// 사진마다 보여줄 얼굴 위치. 한 사진에 같은 사람의 얼굴이 둘 이상이면 위치를 아는 얼굴 중 id가 앞선 것이라, 다시 읽어도 같은 얼굴이 나온다.
    private static func boxes(of faces: [Face]) -> [Photo.ID: FaceBox] {
        var boxes: [Photo.ID: FaceBox] = [:]
        for face in faces.sorted(by: { $0.id < $1.id }) where boxes[face.photoId] == nil {
            boxes[face.photoId] = face.bbox
        }
        return boxes
    }
}
