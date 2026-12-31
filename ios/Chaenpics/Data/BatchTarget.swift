import Foundation

/// 고른 사진에 한꺼번에 하는 일과 그 대상. 확인한 순간의 값이라, 저장하기 직전의 값과 맞춰 보는 데도 쓴다.
struct BatchTarget: Hashable, Sendable {
    enum Action: Hashable, Sendable {
        case favorite(Bool)
        case move(to: Folder)
        /// 적지 않은 태그는 그대로 둔다.
        case tags(adding: [Tag], removing: [Tag])
        /// 시각은 사진마다 그대로 두고 날짜만 옮긴다. `Photo.localClock`처럼 GMT로 읽는다.
        case day(Date)
        /// 사진마다 다른 날로 옮긴다(정리 탭의 날짜 추천). 시각은 `day`처럼 사진마다 그대로다. 날이 없는 사진은 바꾸지 않는다.
        case days([Photo.ID: Date])
        /// 사진마다 같은 만큼 민다. 이르게 밀면 음수다.
        case shift(minutes: Int)
        case trash
        case restore
        /// 라이브 포토의 영상만 끄거나(false) 끈 영상을 다시 켠다(true). 사진은 그대로다.
        case liveVideo(Bool)
        /// 위치 없는 사진에 같은 날 사진의 장소를 빌려 오거나 지도에서 고른 자리를 넣는다. 바꾼 위치(`location_override`)와 장소 이름에만 쓴다.
        case place(BorrowedPlace)
    }

    let action: Action
    /// 고른 사진 전부. 접은 묶음은 안의 사진이 모두 들어 있다.
    let photos: [Photo]
    /// 사진마다 붙어 있는 태그. 태그를 바꿀 때만 채운다.
    var tagIds: [Photo.ID: Set<Tag.ID>] = [:]
    /// 비슷한 사진 묶음에서 지울 때 묶음마다 남기는 사진. 나머지를 보내는 사이에 남길 사진이 없어졌으면 묶음 전체가 사라지므로 보내지 않는다.
    /// 비어 있으면 묶음에서 지우는 것이 아니다.
    var keptGroups: [KeptGroup] = []
    /// 고른 칸이 있는 사본 묶음의 수와, 그중 모든 칸을 골라 남는 사진이 없는 묶음의 수. 확인 창의 글에만 쓴다.
    /// 사본 묶음은 서버가 몰라 `keptGroups`로 보내지 않는다.
    var copyGroupCount = 0
    var emptiedCopyGroupCount = 0

    /// 같은 사진이 두 번 와도 한 번만 둔다. 사진 id로 사전을 만드는 곳(`values(of:)`, `refreshed`)이 겹치면 앱이 죽고, 장 수도 틀린다.
    init(
        action: Action, photos: [Photo], tagIds: [Photo.ID: Set<Tag.ID>] = [:], keptGroups: [KeptGroup] = [],
        copyGroupCount: Int = 0, emptiedCopyGroupCount: Int = 0
    ) {
        self.action = action
        self.photos = photos.uniqueIds
        self.tagIds = tagIds
        self.keptGroups = keptGroups
        self.copyGroupCount = copyGroupCount
        self.emptiedCopyGroupCount = emptiedCopyGroupCount
    }

    /// 지키는 남길 사진. 남길 사진까지 고른 묶음은 없다.
    var keptPhotoIds: [Photo.ID] { keptGroups.compactMap(\.keptPhotoId) }

    /// 예전 서버도 아는 `keep_photo_id` 하나로 보낼 수 없어 `kept_groups`로 보내는지. 묶음이 둘 이상이거나 남길 사진까지 지우는 묶음이 있다.
    var usesKeptGroups: Bool { keptGroups.count > 1 || keptGroups.contains { $0.keptPhotoId == nil } }

    /// 실제로 바뀌는 사진. 이미 그 상태인 사진까지 보내면 기록에 남아, 그 사진을 나중에 바꿨을 때 전체를 되돌리지 못한다.
    var changingPhotos: [Photo] {
        switch action {
        case .favorite(let isOn): photos.filter { $0.favorite != isOn }
        case .move(let folder): photos.filter { $0.folderId != folder.id }
        case .tags: photos.filter { !tagChoices(changing: $0).isEmpty }
        case .day(let day): photos.filter { $0.changesDay(to: day) }
        // 추천을 계산한 뒤 다른 곳에서 날짜를 고친 사진은 덮지 않는다. 고친 날짜가 추천보다 앞선다.
        case .days(let days): photos.filter { photo in
            photo.dateCertainty == .guessed && days[photo.id].map(photo.changesDay) == true
        }
        case .shift(let minutes): minutes == 0 ? [] : photos
        case .trash, .restore: photos
        case .liveVideo(let isOn): photos.filter { isOn ? $0.canTurnLiveVideoOn : $0.hasLiveVideo }
        // 그사이에 위치가 생긴 사진은 덮지 않는다.
        case .place: photos.filter { $0.location == nil }
        }
    }

    /// 붙일 태그는 true, 뗄 태그는 false.
    var tagChoices: [Tag.ID: Bool] {
        guard case .tags(let adding, let removing) = action else { return [:] }
        return Dictionary(uniqueKeysWithValues: adding.map { ($0.id, true) } + removing.map { ($0.id, false) })
    }

    /// 이 사진에서 실제로 붙거나 떨어지는 태그.
    private func tagChoices(changing photo: Photo) -> [Tag.ID: Bool] {
        tagChoices.filter { (tagIds[photo.id]?.contains($0.key) ?? false) != $0.value }
    }

    var changingIds: Set<Photo.ID> { Set(changingPhotos.map(\.id)) }

    /// 모두 이미 켜져 있을 때만 끈다.
    static func favorites(of photos: [Photo]) -> BatchTarget {
        BatchTarget(action: .favorite(!photos.allSatisfy(\.favorite)), photos: photos)
    }

    /// 다시 읽은 대상이 확인한 것과 같은지. 그 사이에 다른 폴더로 옮겨진 사진까지 옮기면, 되돌려도 사용자가 본 폴더로 가지 않는다.
    /// 지우기도 폴더를 본다. 다른 기기가 다른 폴더로 옮긴 사진을 옛 폴더 화면에서 고른 채 지우지 않는다.
    func isSame(as confirmed: BatchTarget) -> Bool {
        guard photos.count == confirmed.photos.count, changingIds == confirmed.changingIds else { return false }
        return switch action {
        case .move, .trash: photos.values(of: \.folderId) == confirmed.photos.values(of: \.folderId)
        case .tags: photos.allSatisfy { tagChoices(changing: $0) == confirmed.tagChoices(changing: $0) }
        case .day, .days, .shift: photos.values(of: \.takenAt) == confirmed.photos.values(of: \.takenAt)
        case .favorite, .restore, .liveVideo, .place: true
        }
    }

    /// 방금 읽은 사진으로 다시 만든 대상. 사라진 사진은 빠지고, 고르지 않은 사진은 들어오지 않는다. 고른 순서는 그대로다.
    func refreshed(from allPhotos: [Photo], photoTags: [PhotoTag] = []) -> BatchTarget {
        let photoIds = Set(photos.map(\.id))
        let latest = Dictionary(uniqueKeysWithValues: allPhotos.filter { photoIds.contains($0.id) }.map { ($0.id, $0) })
        return BatchTarget(
            action: action, photos: photos.compactMap { latest[$0.id] },
            tagIds: Dictionary(grouping: photoTags.filter { latest[$0.photoId] != nil }, by: \.photoId)
                .mapValues { Set($0.map(\.tagId)) },
            keptGroups: keptGroups
        )
    }
}

/// 비슷한 사진 묶음 하나에서 지울 사진과 남길 사진. 서버는 쓰는 순간에 남길 사진이 휴지통 밖인지, 지울 사진이 이 묶음의 구성원이나 짝인지 본다.
struct KeptGroup: Hashable, Sendable {
    let groupId: SimilarGroup.ID
    /// nil이면 사용자가 남길 사진까지 골라 묶음 전체를 지운다. 남길 사진을 빠뜨린 것과 서버가 구별한다(api/README "묶음에서 남길 사진").
    let keptPhotoId: Photo.ID?
    /// 이 묶음에서 지울 사진. 구성원과 함께 가는 RAW 짝도 들어간다.
    let photoIds: [Photo.ID]
    /// 이 묶음의 사진 수. RAW와 JPEG 짝은 그리드처럼 한 장으로 센다. 확인 시트의 글에만 쓴다.
    var shownCount = 0
}

extension [Photo] {
    func values<Value>(of keyPath: KeyPath<Photo, Value>) -> [Photo.ID: Value] {
        Dictionary(map { ($0.id, $0[keyPath: keyPath]) }) { first, _ in first }
    }

    /// 같은 id는 처음 것만 남긴다. 순서는 그대로다.
    var uniqueIds: [Photo] {
        var seen = Set<Photo.ID>()
        return filter { seen.insert($0.id).inserted }
    }
}

/// 확인한 사진이 그 사이에 휴지통에 들어가거나 나왔거나, 바꾸려던 값이 달라졌다. 아무것도 바꾸지 않았다.
struct BatchTargetChangedError: Error {
    let target: BatchTarget
}

/// 묶음에서 남기려던 사진이 없어졌다. 아무것도 바꾸지 않았다.
struct KeptPhotoGoneError: Error {
    /// 보낸 요청을 서버가 거절했다. 앞에서 답을 못 받은 요청이 있었어도 이번 거절로 아무것도 버리지 않은 것을 안다.
    var isRefused = false
}

/// 고른 사진을 한꺼번에 바꾼 기록 하나. `id`로 한 번에 되돌린다.
struct BatchChange: Identifiable, Hashable, Sendable {
    enum Action: Hashable, Sendable {
        case batch(BatchTarget.Action)
        /// 편집 화면에서 저장한 편집 한 장. `reverted`면 원래대로 되돌린 것이다.
        case edit(reverted: Bool)
    }

    let id: PhotoChange.ID
    let action: Action
    /// 실제로 바뀐 장 수.
    let count: Int
    /// 되돌리지 못하게 막은 사진을 알릴 때 쓴다. 휴지통으로 간 사진은 화면의 목록에 없다.
    let fileNames: [Photo.ID: String]
}

/// 알림과 되돌리기 시트에 보이는 글.
extension BatchChange {
    private var target: String { "사진 \(count.photoCountText)을" }

    /// 원래대로 되돌린 편집인지. 편집은 늘 한 장이라 글에 장 수를 적지 않는다.
    private var isRevertedEdit: Bool { action == .edit(reverted: true) }

    var summary: String {
        guard case .batch(let action) = action else { return isRevertedEdit ? "사진을 원래대로 되돌렸어요" : "사진을 편집했어요" }
        return switch action {
        case .favorite(true): "\(target) 즐겨찾기에 넣었어요"
        case .favorite(false): "\(target) 즐겨찾기에서 뺐어요"
        case .move(let folder): "\(target) \(folder.name) 폴더로 옮겼어요"
        case .tags: "사진 \(count.photoCountText)의 태그를 바꿨어요"
        case .day(let day): "\(target) \(DayText.dotted(day.gmtDay).withDirection) 바꿨어요"
        case .days: "\(target) 추천한 날로 바꿨어요"
        case .shift(let minutes): "사진 \(count.photoCountText)의 시각을 \(minutes.signedTimeText) 밀었어요"
        case .trash: "\(target) 휴지통으로 보냈어요"
        case .restore: "\(target) 복구했어요"
        case .liveVideo(false): "사진 \(count.photoCountText)의 라이브를 껐어요. 30일 안에 다시 켤 수 있어요"
        case .liveVideo(true): "사진 \(count.photoCountText)의 라이브를 다시 켰어요"
        case .place(let place): "사진 \(count.photoCountText)에 \(place.sourceId == nil ? "고른" : "같은 날 사진의") 장소를 넣었어요"
        }
    }

    var undoTitle: String {
        guard case .batch(let action) = action else { return "편집 되돌리기" }
        return switch action {
        case .favorite: "즐겨찾기 되돌리기"
        case .move: "옮기기 되돌리기"
        case .tags: "태그 되돌리기"
        case .day, .days: "날짜 되돌리기"
        case .shift: "시간 밀기 되돌리기"
        case .trash: "휴지통에서 꺼내기"
        case .restore: "복구 되돌리기"
        case .liveVideo(false): "라이브 끄기 되돌리기"
        case .liveVideo(true): "라이브 켜기 되돌리기"
        case .place(let place): place.sourceId == nil ? "장소 넣기 되돌리기" : "장소 빌려 오기 되돌리기"
        }
    }

    var undoDetail: String {
        guard case .batch(let action) = action else { return isRevertedEdit ? "원래대로 하기 전의 편집으로 되돌려요" : "편집하기 전 모습으로 되돌려요" }
        let target = count == 1 ? target : "\(target) 모두"
        return switch action {
        case .favorite(true): "\(target) 즐겨찾기에서 다시 빼요"
        case .favorite(false): "\(target) 즐겨찾기에 다시 넣어요"
        case .move, .trash: "\(target) 원래 있던 폴더로 되돌려요"
        case .tags: "\(target) 태그를 바꾸기 전으로 되돌려요"
        case .day(let day): "\(target) \(DayText.dotted(day.gmtDay).withDirection) 바꾸기 전의 날짜로 되돌려요"
        case .days: "\(target) 추천한 날로 바꾸기 전의 날짜로 되돌려요"
        case .shift(let minutes): "\(target) \(minutes.signedTimeText) 밀기 전의 시각으로 되돌려요"
        case .restore: "\(target) 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요"
        case .liveVideo(false): "사진 \(count.photoCountText)의 라이브를 다시 켜요"
        case .liveVideo(true): "사진 \(count.photoCountText)의 라이브를 다시 꺼요. 영상은 지금부터 30일이 지나면 지워져요"
        case .place(let place): "\(target) 장소를 \(place.sourceId == nil ? "넣기" : "빌려 오기") 전으로 되돌려요"
        }
    }

    var laterChange: String {
        guard case .batch(let action) = action else { return "또 편집한" }
        return switch action {
        case .favorite: "즐겨찾기를 또 바꾼"
        case .move: "다른 폴더로 또 옮긴"
        case .tags: "같은 태그를 또 바꾼"
        case .day, .days, .shift: DateChange.laterChange
        case .trash: "휴지통에서 꺼냈거나, 다시 버렸거나, 완전히 지운"
        case .restore: "다시 휴지통으로 보낸"
        case .liveVideo(false): "라이브를 다시 켠"
        case .liveVideo(true): "라이브를 다시 끈"
        case .place: "위치나 장소 이름을 또 바꾼"
        }
    }
}
