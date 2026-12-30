import Foundation

/// 정리 화면의 한 줄. 사진 한 장이거나, 비슷한 사진 묶음이나 사본 묶음 하나다.
struct CleanupItem: Identifiable, Hashable, Sendable {
    let id: DismissedCleanupItem.ID
    /// 비슷한 사진 묶음이면 남길 사진이, RAW와 JPEG 묶음이면 표지가 맨 앞이다. 사본 묶음은 찍은 때 순이다.
    let photos: [Photo]
    /// 비슷한 사진 묶음에서 남길 한 장. 비슷한 사진 묶음이 아니면 nil이다.
    let keptPhoto: Photo?
    /// 묶음 구성원의 RAW와 JPEG 짝 중 어느 묶음의 구성원도 아닌 것. 묶음에는 짝 중 표지 한 장만 들어간다.
    var pairedPhotos: [Photo] = []
    /// 사본 묶음을 이루는 짝. 다시 추천 안 함은 이 짝을 모두 보낸다. 하나만 보내면 남은 짝을 거쳐 다시 묶인다.
    var copyPairs: [CopyPair] = []
    /// 날짜 추천 항목의 추천. 센 것부터다. 다른 분류에서는 비어 있다.
    var dateSuggestions: [DateSuggestion] = []

    /// 찍은 날이 달라진 똑같은 사진(사본)의 묶음. 남길 사진을 정하지 않고 칸마다 고른다.
    var isCopyGroup: Bool { id.kind == .copyPair }

    /// 구성원마다 칸이 있는 묶음(비슷한 사진, 사본).
    var isGroup: Bool { keptPhoto != nil || isCopyGroup }

    /// RAW와 JPEG를 함께 보관한 한 장짜리 항목.
    var isRawPair: Bool { !isGroup && photos.count > 1 }

    /// 사본 묶음에 서로 짝이 아닌 두 장이 있는지. 다른 사진을 거쳐 이어진 것이라 서로는 덜 닮았을 수 있다.
    var hasIndirectCopies: Bool { isCopyGroup && copyPairs.count < photos.count * (photos.count - 1) / 2 }

    /// 묶음의 이 구성원에 RAW와 JPEG 짝이 있는지. 짝은 따로 보이지 않거나, 구성원이라 옆 칸에 보인다.
    func hasPairedPhoto(_ photo: Photo) -> Bool {
        guard isGroup, let bundleId = photo.bundleId else { return false }
        return (photos + pairedPhotos).contains { $0.id != photo.id && $0.bundleId == bundleId }
    }

    /// 비슷한 사진 묶음에서 남는 사진. 남길 사진과 `bundleId`가 같은 짝도 남는다. 그리드의 한 칸이 갈라지고, 서버도 `not_in_group`으로 거절한다.
    func isKept(_ photo: Photo) -> Bool {
        guard let keptPhoto else { return false }
        return photo.id == keptPhoto.id || (keptPhoto.bundleId != nil && photo.bundleId == keptPhoto.bundleId)
    }

    /// "삭제"를 누르면 휴지통으로 가는 사진. 비슷한 사진 묶음이면 지울 구성원의 짝도 함께 가고, 남는 사진(`isKept`)은 빠진다.
    var removablePhotos: [Photo] {
        guard isGroup else { return photos }
        return (photos + pairedPhotos).filter { !isKept($0) }
    }

    /// 정리하면 줄어드는 용량을 셀 사진. 사본 묶음은 한 장은 남긴다고 보고 가장 큰 한 장(같으면 앞의 것)과 그 RAW 짝을 뺀다.
    /// 무엇을 지울지는 사용자가 고르니 어림이다. 모두 더하면 남겨야 할 한 장까지 아낄 용량으로 보인다.
    /// 어느 것이 원본인지는 앱이 정하지 않는다. 목록에 촬영 정보가 없어 다시 저장해 커진 사본이 원본처럼 보일 수 있다.
    var savablePhotos: [Photo] {
        // 날짜 추천은 지우지 않아 아낄 용량이 없다.
        if id.kind == .dateSuggestion { return [] }
        // max(by:)는 더 클 때만 바꾸니 같은 크기면 앞의 것이 남는다.
        guard isCopyGroup, let kept = photos.max(by: { $0.bytes < $1.bytes }) else { return removablePhotos }
        return removablePhotos.filter { $0.id != kept.id && (kept.bundleId == nil || $0.bundleId != kept.bundleId) }
    }
    var bytes: Int { savablePhotos.reduce(0) { $0 + $1.bytes } }
    /// "이동"으로 옮기는 사진. 남길 사진까지 묶음 전체에 짝도 함께다. 짝만 남으면 그리드의 한 칸이 폴더마다 갈라진다.
    /// 사본 묶음은 그리드에서 접지 않아 고른 칸만 옮긴다(`CleanupSelection.movablePhotos`).
    var movablePhotos: [Photo] { photos + pairedPhotos }

    /// 남길 사진을 뺀 칸을 모두 골랐을 때의 삭제(`CleanupSelection.trashTarget`).
    var trashTarget: BatchTarget {
        let cellIds = Set(defaultCellIds)
        return BatchTarget(
            action: .trash, photos: removablePhotos(picking: cellIds), keptGroups: keptGroup(picking: cellIds).map { [$0] } ?? []
        )
    }
}

/// 정리 화면에 보여줄 값. 휴지통에 있는 사진은 처음부터 들어오지 않는다.
struct CleanupContents: Sendable, PhotoEditable {
    private var photos: [Photo]
    private var folders: [Folder]
    private let similarMembers: [SimilarMember]
    /// 사본 짝. 서버가 준 것에 다시 추천 안 함으로 한 짝을 더해 둔다. 되돌리면 다시 읽기 전에도 바로 묶음이 돌아온다.
    private var copyPairs: [String: CopyPair] = [:]
    /// 서버가 사본 묶음을 아는지. 모르면(배포 전) 분류를 숨긴다.
    let hasCopyGroups: Bool
    /// 서버가 짝을 다 잇지 못했다(`CopyGroups.truncated`). 정리하면 더 나온다.
    let isCopyListTruncated: Bool
    /// 사본 묶음을 읽지 못했다(500, 모르는 답 모양). 몇 번째로 이어진 실패인지라, 닫은 알림을 같은 실패에서 다시 띄우지 않는다.
    /// 분류만 숨기고 다른 분류는 그대로 보인다. 정리할 것이 없는 것과 달라서 알림으로 알린다.
    let copyFailure: Int?
    private var dismissedAtById: [DismissedCleanupItem.ID: Date]
    private var tags: [Tag]
    private var photoTags: Set<PhotoTag>
    /// 날짜 추천이 사람을 견줄 때 쓴다.
    private var faces: [Face]
    /// 30일을 세는 기준. 읽은 때로 정해 두어 같은 화면에서 셈이 달라지지 않는다.
    let readAt: Date
    let inboxId: Folder.ID

    /// 옮길 곳을 고를 때 쓴다.
    private(set) var tree: FolderTree
    private var itemsByKind: [CleanupKind: [CleanupItem]] = [:]
    /// 다시 추천 안 하기로 한 항목. 최근에 정한 것이 먼저다. 지금 조건에 맞지 않아 되돌려도 목록에 나오지 않을 것은 빠진다.
    private(set) var dismissedItems: [CleanupItem] = []
    /// 날짜를 짐작했고 다시 추천 안 하기로 하지 않은 사진. 찍은 때 순이다.
    private var dateCandidates: [CleanupItem] = []
    /// 지울지 물을 임시 태그. 적게 쓴 것부터, 같으면 먼저 만든 것부터.
    private(set) var temporaryTags: [TagUse] = []
    /// 보이는 항목을 모두 정리하면 줄어드는 용량. 여러 분류에 걸친 사진도 한 번만 더한다.
    private(set) var totalBytes = 0

    init(
        photos: [Photo], folders: [Folder], similarMembers: [SimilarMember], dismissed: [DismissedCleanupItem],
        tags: [Tag] = [], photoTags: [PhotoTag] = [], faces: [Face] = [], copies: CopyGroups? = nil, copyFailure: Int? = nil,
        inboxId: Folder.ID, readAt: Date
    ) {
        self.tags = tags
        self.photoTags = Set(photoTags)
        self.faces = faces
        self.photos = photos
        self.folders = folders
        self.similarMembers = similarMembers
        dismissedAtById = Dictionary(uniqueKeysWithValues: dismissed.map { ($0.id, $0.dismissedAt) })
        hasCopyGroups = copies != nil
        isCopyListTruncated = copies?.truncated ?? false
        self.copyFailure = copyFailure
        let dismissedPairs = dismissed.compactMap { $0.id.kind == .copyPair ? Self.copyPair(named: $0.id.targetId) : nil }
        copyPairs = Dictionary(((copies?.pairs ?? []) + dismissedPairs).map { ($0.targetId, $0) }) { first, _ in first }
        self.inboxId = inboxId
        self.readAt = readAt
        tree = FolderTree(folders: folders, photos: photos)
        summarize()
    }

    /// 용량이 큰 것부터.
    func items(_ kind: CleanupKind) -> [CleanupItem] { itemsByKind[kind] ?? [] }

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
            case .faces(let faceIds, let tagId):
                for index in faces.indices where faceIds.contains(faces[index].id) { faces[index].tagId = tagId }
            case .photo, .trashed, .restored, .memos, .links: break
            }
        }
        summarize()
    }

    /// 추천이 있는 날짜 추천 항목. 추천은 이 값 밖에서 계산한 만큼 들어온다(`CleanupModel.dateSuggestions`).
    /// 이 값에 넣지 않는 것은, 계산이 끝날 때마다 목록 값을 바꾸면 그사이 다시 읽은 목록이 버려져서다(`Loader.update`).
    func dateItems(_ suggestions: [Photo.ID: [DateSuggestion]]) -> [CleanupItem] {
        dateCandidates.compactMap { item in
            suggestions[item.photos[0].id].map {
                CleanupItem(id: item.id, photos: item.photos, keptPhoto: nil, dateSuggestions: $0)
            }
        }
    }

    /// 날짜 추천을 계산할 목록. 이 화면이 받은 것을 그대로 쓰고 따로 읽지 않는다.
    var dateSuggestionInput: DateSuggestionScan.Input {
        DateSuggestionScan.Input(
            photos: photos, photoTags: Array(photoTags), faces: faces,
            peopleTags: Set(tags.filter { $0.kind == .person || $0.kind == .pet }.map(\.id))
        )
    }

    mutating func setDismissed(_ id: CleanupItem.ID, at date: Date?) {
        if id.kind == .copyPair, copyPairs[id.targetId] == nil, let pair = Self.copyPair(named: id.targetId) {
            copyPairs[id.targetId] = pair
        }
        dismissedAtById[id] = date
        summarize()
    }

    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !folders.contains(where: { $0.id == folder.id }) else { return }
        folders.append(folder)
        summarize()
    }

    /// 여러 분류에 걸친 사진도 한 번만 더한다.
    static func totalBytes(of items: [CleanupItem]) -> Int {
        Set(items.flatMap(\.savablePhotos)).reduce(0) { $0 + $1.bytes }
    }

    private mutating func summarize() {
        tree = FolderTree(folders: folders, photos: photos)
        let blogPhotos = tree.topFolder(named: "블로그 대기").map(tree.allPhotos) ?? []
        let dates = dateGroups
        let all = singles(.largeVideo, photos, where: \.isLargeVideo)
            + similarItems
            + singles(.screenshot, photos, where: \.isScreenCapture)
            + singles(.blogWaiting, blogPhotos) { $0.hasWaitedLong(at: readAt) }
            + singles(.blurry, photos, where: \.isBlurry)
            + dates.dismissed

        let copies = copyItems
        let shown = all.filter { dismissedAtById[$0.id] == nil } + copies.shown
        itemsByKind = Dictionary(grouping: shown, by: \.id.kind)
            .mapValues { $0.sorted { ($1.bytes, $0.id.targetId) < ($0.bytes, $1.id.targetId) } }
        dismissedItems = (all.compactMap { item in dismissedAtById[item.id].map { (item, $0) } } + copies.dismissed)
            .sorted { ($1.1, $0.0.id.targetId) < ($0.1, $1.0.id.targetId) }
            .map(\.0)
        totalBytes = Self.totalBytes(of: shown)
        dateCandidates = dates.candidates

        let photoIdsByTag = Dictionary(grouping: photoTags, by: \.tagId).mapValues { Set($0.map(\.photoId)) }
        temporaryTags = tags
            .map { TagUse(tag: $0, photoIds: photoIdsByTag[$0.id] ?? []) }
            .filter { $0.tag.needsCleanup(photoCount: $0.photoIds.count, at: readAt) }
            .sorted { ($0.photoIds.count, $0.tag.createdAt ?? .distantPast, $0.id) < ($1.photoIds.count, $1.tag.createdAt ?? .distantPast, $1.id) }
    }

    /// 다시 추천하기로 되돌릴 때 지울 기록. RAW와 JPEG 묶음은 짝마다 남은 기록을 모두 지워야 한 번에 돌아온다.
    /// 항목의 id(표지 쪽)는 맨 뒤다. 중간에 실패해도 항목의 id가 그대로라 다시 저장할 수 있다.
    func dismissalIds(restoring id: CleanupItem.ID) -> [CleanupItem.ID] {
        guard let item = dismissedItems.first(where: { $0.id == id }) else { return [id] }
        // 사본 묶음은 짝마다 남은 기록을 모두 지워야 묶음이 반쪽으로 돌아오지 않는다.
        if item.isCopyGroup { return item.copyPairIds.filter { $0 != id } + [id] }
        guard item.isRawPair else { return [id] }
        let others = item.photos.map { CleanupItem.ID(kind: id.kind, targetId: $0.id) }
            .filter { $0 != id && dismissedAtById[$0] != nil }
        return others + [id]
    }


    /// 사진이 있는 폴더의 이름. 사본 묶음의 칸에 적어 어느 폴더의 것을 지울지 고르게 한다.
    func folderName(of photo: Photo) -> String? { tree.folder(photo.folderId)?.name }

    /// 지울 태그를 확인할 때 쓰는 이름. 휴지통에 있는 사진은 이 화면에 없어 모른다.
    func fileName(of photoId: Photo.ID) -> String? { photos.first { $0.id == photoId }?.fileName }

    /// 한 장씩 보는 분류. RAW와 JPEG 묶음은 그리드의 한 칸처럼 한 항목이고, 지우면 두 장이 함께 휴지통으로 간다.
    /// 분류에 드는지는 표지(RAW가 아닌 사진)로 본다. 짝마다 따로 보면 점수가 다른 두 장 중 한 장만 나와 묶음이 갈라진다.
    private func singles(_ kind: CleanupKind, _ photos: [Photo], where isIncluded: (Photo) -> Bool) -> [CleanupItem] {
        photos.bundleGroups.filter { isIncluded($0[0]) }.map { group in
            // 묶음으로 보기 전에 짝 한 장으로 다시 추천 안 하기로 했으면 그 기록을 따라야 되돌릴 수 있다.
            let target = group.first { dismissedAtById[.init(kind: kind, targetId: $0.id)] != nil } ?? group[0]
            return CleanupItem(id: .init(kind: kind, targetId: target.id), photos: group, keptPhoto: nil)
        }
    }

    /// 날짜를 짐작한 사진의 항목. 그사이 날짜를 고쳤거나 휴지통으로 보냈으면 빠진다.
    /// RAW와 JPEG 묶음은 두 장 모두 짐작한 날짜일 때 한 항목이고, 추천은 표지 id로 찾는다(`DateSuggestionScan`).
    /// 다시 추천 안 하기로 한 것은 추천이 없어도 그 목록에 나온다. 되돌리면 추천이 있을 때만 다시 보인다.
    private var dateGroups: (candidates: [CleanupItem], dismissed: [CleanupItem]) {
        let items = photos.bundleGroups
            .filter { group in group.allSatisfy { $0.dateCertainty == .guessed } }
            .sorted { ($0[0].takenAt, $0[0].id) < ($1[0].takenAt, $1[0].id) }
            .map { group in
                // 묶음으로 보기 전에 짝 한 장으로 다시 추천 안 하기로 했으면 그 기록을 따라야 숨겨지고 되돌릴 수 있다.
                let target = group.first { dismissedAtById[.init(kind: .dateSuggestion, targetId: $0.id)] != nil } ?? group[0]
                return CleanupItem(id: .init(kind: .dateSuggestion, targetId: target.id), photos: group, keptPhoto: nil)
            }
        let byDismissal = Dictionary(grouping: items) { dismissedAtById[$0.id] != nil }
        return (byDismissal[false] ?? [], byDismissal[true] ?? [])
    }

    /// 두 장 이상 남고 지울 사진이 있는 묶음만. 한 장만 남은 묶음까지 보여주면 마지막 한 장을 지울 수 있다.
    /// 구성원이 남길 사진과 그 짝뿐이면 지울 것이 없다.
    private var similarItems: [CleanupItem] {
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let photosByBundle = Dictionary(grouping: photos.filter { $0.bundleId != nil }, by: { $0.bundleId! })
        // 사진 한 장이 묶음 두 개에 있으면, 한 묶음에서 남긴 사진을 다른 묶음에서 지울 수 있다. 폴더 화면처럼 하나로 정한다.
        let memberByPhoto = Dictionary(similarMembers.map { ($0.photoId, $0) }) { $0.groupId < $1.groupId ? $0 : $1 }
        return Dictionary(grouping: memberByPhoto.values.filter { photosById[$0.photoId] != nil }, by: \.groupId)
            .filter { $1.count > 1 }
            .map { groupId, members in
                let photos = members.sorted { $0.isBetter(than: $1, in: photosById) }.compactMap { photosById[$0.photoId] }
                // 짝도 이 묶음의 구성원이면 이미 `photos`에 있어 한 번만 넣는다. 휴지통에 있는 짝은 처음부터 `photos`에 없다.
                // 다른 묶음의 구성원인 짝은 넣지 않는다. 그 묶음의 남길 사진이면 함께 지우거나 옮겨 그 묶음의 한 장이 사라진다.
                var seenIds = Set(photos.map(\.id))
                let paired = Set(photos.compactMap(\.bundleId)).sorted().flatMap { photosByBundle[$0] ?? [] }
                    .filter { memberByPhoto[$0.id] == nil && seenIds.insert($0.id).inserted }
                return CleanupItem(
                    id: .init(kind: .similarGroup, targetId: groupId), photos: photos, keptPhoto: photos.first, pairedPhotos: paired
                )
            }
            .filter { !$0.removablePhotos.isEmpty }
    }
}

extension CleanupContents {
    /// 다시 추천 안 함 기록의 이름에서 짝을 되살린다. 거리와 방법 번호는 화면에서 쓰지 않아 0이다.
    fileprivate static func copyPair(named targetId: String) -> CopyPair? {
        CopyPair.photoIds(in: targetId).map { CopyPair($0.0, $0.1, distance: 0, method: 0) }
    }

    /// 사본 묶음. 보이는 것은 다시 추천 안 함으로 하지 않은 짝을 이은 것이고, 다시 추천 안 함 목록은 그렇게 한 짝을 이은 것이다.
    /// 두 사진이 모두 휴지통 밖에 있는 짝만 잇는다. 서버가 읽은 뒤에 지운 사진은 여기서 빠지고, 되돌리면 다시 이어진다.
    fileprivate var copyItems: (shown: [CleanupItem], dismissed: [(CleanupItem, Date)]) {
        guard hasCopyGroups || copyPairs.values.contains(where: { dismissedAtById[$0.dismissalId] != nil }) else { return ([], []) }
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let photosByBundle = Dictionary(grouping: photos.filter { $0.bundleId != nil }, by: { $0.bundleId! })
        let byDismissal = Dictionary(grouping: copyPairs.values) { dismissedAtById[$0.dismissalId] != nil }
        let shown = hasCopyGroups
            ? CleanupItem.copyGroups(byDismissal[false] ?? [], photosById: photosById, photosByBundle: photosByBundle) : []
        let dismissed = CleanupItem.copyGroups(byDismissal[true] ?? [], photosById: photosById, photosByBundle: photosByBundle)
            .map { item in (item, item.copyPairIds.compactMap { dismissedAtById[$0] }.max() ?? readAt) }
        return (shown, dismissed)
    }
}

extension CopyPair {
    /// 다시 추천 안 함의 항목 id.
    var dismissalId: CleanupItem.ID { .init(kind: .copyPair, targetId: targetId) }
}

extension CleanupItem {
    /// 다시 추천 안 함으로 보낼 기록. 사본 묶음은 이 항목의 짝 모두이고, 항목의 id(첫 짝)가 맨 뒤다. 나머지는 항목 하나다.
    /// 화면에 보인 항목으로 센다. 휴지통으로 보내는 중에 갈라진 묶음은 읽은 목록의 묶음과 짝이 달라서다(`CleanupModel.shown`).
    var dismissalIds: [CleanupItem.ID] {
        isCopyGroup ? copyPairIds.filter { $0 != id } + [id] : [id]
    }
}

extension CleanupItem {
    /// 사본 묶음의 짝마다의 다시 추천 안 함 id.
    var copyPairIds: [CleanupItem.ID] { copyPairs.map(\.dismissalId) }

    /// 짝을 이어 사본 묶음을 만든다. A와 B, B와 C가 짝이면 셋이 한 묶음이다(서버의 `connect`와 같다).
    /// 두 사진이 모두 `photosById`에 있는 짝만 잇는다. 묶음 밖의 RAW와 JPEG 짝은 `photosByBundle`에서 찾아 붙인다.
    /// 묶음의 id는 첫 짝의 이름이다.
    static func copyGroups(
        _ pairs: [CopyPair], photosById: [Photo.ID: Photo], photosByBundle: [String: [Photo]]
    ) -> [CleanupItem] {
        let pairs = pairs.filter { photosById[$0.photoA] != nil && photosById[$0.photoB] != nil }
        var parent: [Photo.ID: Photo.ID] = [:]
        func root(_ id: Photo.ID) -> Photo.ID {
            var id = id
            while let next = parent[id], next != id { id = next }
            return id
        }
        for pair in pairs {
            let (a, b) = (root(pair.photoA), root(pair.photoB))
            if a != b { parent[max(a, b)] = min(a, b) }
        }
        return Dictionary(grouping: pairs) { root($0.photoA) }.values.map { pairs in
            let pairs = pairs.sorted { $0.targetId < $1.targetId }
            let ids = Set(pairs.flatMap { [$0.photoA, $0.photoB] })
            let photos = ids.compactMap { photosById[$0] }.sorted { ($0.takenAt, $0.id) < ($1.takenAt, $1.id) }
            let paired = Set(photos.compactMap(\.bundleId)).sorted().flatMap { photosByBundle[$0] ?? [] }
                .filter { !ids.contains($0.id) }
            return CleanupItem(
                id: pairs[0].dismissalId, photos: photos, keptPhoto: nil, pairedPhotos: paired, copyPairs: pairs
            )
        }
    }

    /// 휴지통으로 보내는 중인 사진을 뺀 사본 묶음. 가운데 사진이 빠지면 둘로 갈라지고, 한 장만 남으면 없어진다.
    func removingCopies(_ photoIds: Set<Photo.ID>) -> [CleanupItem] {
        let left = (photos + pairedPhotos).filter { !photoIds.contains($0.id) }
        return Self.copyGroups(
            copyPairs, photosById: Dictionary(uniqueKeysWithValues: left.map { ($0.id, $0) }),
            photosByBundle: Dictionary(grouping: left.filter { $0.bundleId != nil }, by: { $0.bundleId! })
        )
    }
}

private extension SimilarMember {
    /// 추천해 둔 사진이 휴지통으로 갔으면 남은 사진 중 `KeepRank`(해상도, 촬영 정보, 흔들림) 순, 같으면 대표와 비슷한 것, id 순으로 남긴다.
    func isBetter(than other: SimilarMember, in photosById: [Photo.ID: Photo]) -> Bool {
        func rank(_ member: SimilarMember) -> (Int, KeepRank, Double, String) {
            let photo = photosById[member.photoId]
            return (
                member.keep ? 0 : 1, photo.map(KeepRank.init) ?? KeepRank(area: 0, hasExif: false, sharpness: nil),
                member.distance, member.photoId
            )
        }
        return rank(self) < rank(other)
    }
}

private extension Photo {
    /// 1분 넘는 동영상. 화면 녹화는 스크린샷과 함께 모은다.
    var isLargeVideo: Bool { kind == .video && (durationMs ?? 0) > 60_000 }

    /// 잰 선명도가 기준(`SharpnessAnalyzer.blurryBelow`)보다 낮은 사진. 아직 재지 않았으면 아니다.
    /// 동영상과 화면 녹화는 첫 장면 하나로 잰 점수라 영상이 흐린지 알 수 없어 뺀다.
    /// 스크린샷은 무늬가 적은 화면이면 점수가 낮게 나오고, 스크린샷 분류가 따로 있어 뺀다.
    var isBlurry: Bool {
        guard ![.video, .screenRecording, .screenshot].contains(kind), let blurScore else { return false }
        return blurScore < SharpnessAnalyzer.blurryBelow
    }

    /// 블로그 대기의 30일을 세기 시작하는 시각. 폴더에 들어온 날은 저장하지 않아서 앱에 가져온 때부터 센다. 기준을 바꾸려면 여기만 고친다.
    var blogWaitingSince: Date { importedAt }

    /// 휴지통처럼 정확히 30일이면 아직이다. 흐른 시간으로 세서 기기의 시간대와 상관없다.
    func hasWaitedLong(at now: Date) -> Bool { now.timeIntervalSince(blogWaitingSince) > 30 * 24 * 60 * 60 }
}
