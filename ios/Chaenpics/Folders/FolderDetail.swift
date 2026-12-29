import Foundation

/// 폴더 안 화면에 보여줄 값. 날짜와 태그까지 한 번에 계산해 두고, 거르거나 묶음을 펼칠 때는 `grid`만 다시 부른다.
struct FolderDetail: Sendable, PhotoEditable, SimilarEditable {
    /// 저장소에서 읽은 그대로의 값.
    private struct Source {
        var folders: [Folder]
        var photos: [Photo]
        var tags: [Tag]
        var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]
        var similarGroups: [SimilarGroup]
        var similarMembers: [SimilarMember]
        let inboxId: Folder.ID
    }

    /// 그리드에 놓을 사진 한 장.
    struct Item: Sendable {
        let photo: Photo
        /// 하위 폴더가 아니라 이 폴더에 바로 들어 있는지.
        let isDirect: Bool
        /// 찍은 곳 기준의 날짜. "2026-10-02"
        let day: String
        let tagIds: Set<Tag.ID>
        let stackId: SimilarGroup.ID?
    }

    let folder: Folder
    /// 이 폴더만이 아니라 모든 폴더와 사진. 옮길 곳을 고를 때 쓴다.
    let tree: FolderTree
    /// 받은 편지함은 아직 폴더에 넣지 않은 사진이 있는 곳이라 하위 폴더를 두지 않는다.
    let allowsSubfolders: Bool
    /// 날짜 머리글 없이 사진을 이어 붙이는지. 여행은 며칠 안에 몰려 있어 하루마다 끊으면 줄마다 빈칸이 남는다.
    let joinsDays: Bool
    /// 바로 아래 폴더.
    private(set) var subfolders: [FolderCard]
    /// 맨 위 "여행" 폴더면 하위 폴더를 옆으로 넘기지 않고 여행 목록(`trips`)으로 보인다.
    let isTripList: Bool
    /// 여행마다 처음과 끝 날. 읽을 때 한 번만 계산해, 목록을 그릴 때 사진을 다시 훑지 않는다.
    private let tripPeriods: [Folder.ID: TripPeriod]
    /// 하위 폴더 안의 폴더까지. 폴더 홈의 카드와 같은 수다.
    /// 하위 폴더의 사진까지.
    private(set) var photoCount: Int
    /// 하위 폴더의 사진까지. 최근 날짜가 먼저, 같은 날 안에서는 최근에 찍은 사진이 먼저다.
    private(set) var items: [Item]
    /// `items`에 붙은 태그. 사람과 반려동물이 먼저, 같은 종류 안에서는 많이 붙은 태그가 먼저다.
    let tags: [Tag]
    /// 즐겨찾기 칩으로 거를 사진이 있는지. 하위 폴더의 사진까지 본다.
    let hasFavorites: Bool
    private let coverIdByStack: [SimilarGroup.ID: Photo.ID]
    private var source: Source

    var inboxId: Folder.ID { source.inboxId }
    /// 아무 사진에도 붙지 않은 태그까지. 사람과 반려동물이 먼저다.
    var allTags: [Tag] { source.tags.inChipOrder }

    func tagIds(of photos: [Photo]) -> [Photo.ID: Set<Tag.ID>] {
        Dictionary(uniqueKeysWithValues: photos.map { ($0.id, source.tagIdsByPhoto[$0.id] ?? []) })
    }

    init(
        folderId: Folder.ID,
        folders: [Folder],
        photos: [Photo],
        tags: [Tag],
        photoTags: [PhotoTag],
        similarGroups: [SimilarGroup],
        similarMembers: [SimilarMember],
        inboxId: Folder.ID
    ) throws {
        guard let folder = folders.first(where: { $0.id == folderId }) else {
            throw PhotoRepositoryError.folderNotFound(folderId)
        }
        self.init(folder: folder, source: Source(
            folders: folders, photos: photos, tags: tags,
            tagIdsByPhoto: Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) },
            similarGroups: similarGroups, similarMembers: similarMembers, inboxId: inboxId
        ))
    }

    private init(folder: Folder, source: Source) {
        let tree = FolderTree(folders: source.folders, photos: source.photos)
        let allPhotos = tree.allPhotos(in: folder)
        let coverIdByStack = Dictionary(
            uniqueKeysWithValues: source.similarGroups.filter(\.stacked).map { ($0.id, $0.coverPhotoId) }
        )
        // 사진 한 장이 묶음 두 개에 들어 있어도 한 칸에만 나오게 하나로 정한다.
        let stackIdByPhoto = Dictionary(
            source.similarMembers.filter { coverIdByStack[$0.groupId] != nil }.map { ($0.photoId, $0.groupId) },
            uniquingKeysWith: min
        )
        let items = allPhotos
            .map { photo in
                Item(
                    photo: photo,
                    isDirect: photo.folderId == folder.id,
                    day: photo.localDay(of: photo.takenAt),
                    tagIds: source.tagIdsByPhoto[photo.id] ?? [],
                    stackId: stackIdByPhoto[photo.id]
                )
            }
            // 시차가 다른 곳의 사진이 섞이면 찍은 시각의 순서와 날짜의 순서가 다를 수 있어 날짜를 먼저 본다.
            .sorted { ($0.day, $0.photo.takenAt, $0.photo.id) > ($1.day, $1.photo.takenAt, $1.photo.id) }
        var countByTag: [Tag.ID: Int] = [:]
        for tagId in items.flatMap(\.tagIds) { countByTag[tagId, default: 0] += 1 }

        self.folder = folder
        self.source = source
        self.tree = tree
        allowsSubfolders = folder.id != source.inboxId
        joinsDays = tree.isTravel(folder)
        let children = tree.children(of: folder.id)
        subfolders = children
            .sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
            .map(tree.card)
        isTripList = tree.topFolder(named: "여행")?.id == folder.id
        tripPeriods = isTripList ? Self.periods(of: children, items: items, in: tree) : [:]
        photoCount = allPhotos.count
        self.items = items
        tags = source.tags
            .compactMap { tag in countByTag[tag.id].map { (tag: tag, count: $0) } }
            .sorted {
                ($0.tag.kind.chipOrder, $1.count, $0.tag.id) < ($1.tag.kind.chipOrder, $0.count, $1.tag.id)
            }
            .map(\.tag)
        hasFavorites = items.contains { $0.photo.favorite }
        self.coverIdByStack = coverIdByStack
    }

    /// 고른 칩 중 이 값으로 거를 것. 여행 목록에는 칩이 없어, 이름을 `여행`으로 바꾸기 전에 고른 칩이 남아도 풀 길이 없으니 거르지 않는다.
    func chipFilter(_ chosen: PhotoFilter) -> PhotoFilter {
        isTripList ? PhotoFilter() : chosen.limited(to: tags)
    }

    /// 여행 폴더가 아니면 비어 있다.
    var trips: [TripYear] {
        isTripList ? subfolders.map { Trip(card: $0, period: tripPeriods[$0.id]) }.byYear : []
    }

    /// 하위 폴더의 사진까지 여행마다 모은 찍은 날로 기간을 정한다. 사진을 한 번만 훑는다.
    private static func periods(of trips: [Folder], items: [Item], in tree: FolderTree) -> [Folder.ID: TripPeriod] {
        var tripByFolder: [Folder.ID: Folder.ID] = [:]
        for trip in trips {
            for folder in [trip] + tree.descendants(of: trip) { tripByFolder[folder.id] = trip.id }
        }
        var days: [Folder.ID: [String]] = [:]
        for item in items {
            guard let trip = tripByFolder[item.photo.folderId] else { continue }
            days[trip, default: []].append(item.day)
        }
        return days.compactMapValues(TripPeriod.init(days:))
    }

    /// 방금 만들어 아직 사진이 없는 폴더를 넣는다. 이 폴더 밖에 만든 것은 `tree`에만 나온다.
    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !source.folders.contains(where: { $0.id == folder.id }) else { return }
        source.folders.append(folder)
        self = FolderDetail(folder: self.folder, source: source)
    }

    /// 이름이 바뀐 폴더로 바꿔 끼운다. 이 폴더면 제목도 바뀐다.
    mutating func renameFolder(_ renamed: Folder) {
        guard let index = source.folders.firstIndex(where: { $0.id == renamed.id }) else { return }
        source.folders[index] = renamed
        self = FolderDetail(folder: folder.id == renamed.id ? renamed : folder, source: source)
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        source.photos.apply(savedEdits)
        for saved in savedEdits {
            switch saved {
            case .photo, .trashed, .restored, .memos, .links, .faces: break
            case .tags(let photoId, let choices): source.tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag):
                // 남기기로 해서 고정이 된 태그는 "· 임시"가 빠진 이름으로 바꾼다.
                if let index = source.tags.firstIndex(where: { $0.id == tag.id }) { source.tags[index] = tag } else { source.tags.append(tag) }
            case .removedTag(let tagId): source.tags.removeAll { $0.id == tagId }
            }
        }
        self = FolderDetail(folder: folder, source: source)
    }

    /// 푼 묶음은 한 장씩, 대표를 바꾼 묶음은 대표의 날짜 아래로 옮겨 다시 칸을 나눈다.
    mutating func apply(_ saves: [SimilarSave]) {
        (source.similarGroups, source.similarMembers) = saves.applied(to: source.similarGroups, source.similarMembers)
        self = FolderDetail(folder: folder, source: source)
    }
}

/// 고른 칩. 여러 개를 고르면 모두 맞는 사진만 남는다.
struct PhotoFilter: Equatable, Sendable {
    var favoritesOnly = false
    var tagIds: Set<Tag.ID> = []

    var isEmpty: Bool { !favoritesOnly && tagIds.isEmpty }

    func matches(_ item: FolderDetail.Item) -> Bool {
        (!favoritesOnly || item.photo.favorite) && tagIds.isSubset(of: item.tagIds)
    }

    mutating func toggle(_ tagId: Tag.ID) {
        tagIds.formSymmetricDifference([tagId])
    }

    /// 다시 읽은 뒤 칩이 사라진 태그로 거르면, 화면에는 고른 것이 없는데 사진이 줄어 있다.
    func limited(to tags: [Tag]) -> PhotoFilter {
        PhotoFilter(favoritesOnly: favoritesOnly, tagIds: tagIds.intersection(tags.map(\.id)))
    }
}

extension FolderDetail {
    struct Grid {
        /// 묶음으로 겹친 사진까지 센 장 수.
        let photoCount: Int
        let sections: [PhotoGridSection]

        /// 화면에 보이는 순서. 접은 묶음은 보이는 대표 사진 한 장이다.
        var photoIds: [Photo.ID] { cells.map(\.id) }

        var cells: [PhotoGridCell] { sections.flatMap(\.cells) }
    }

    var directPhotoCount: Int { items.count(where: \.isDirect) }

    /// 옮기거나 지우려고 보내는 중인 사진을 뺀 값(`BatchSender`). 그리드와 제목 옆 장 수에서 같이 빠진다.
    func hiding(_ photoIds: Set<Photo.ID>) -> FolderDetail {
        guard !photoIds.isEmpty else { return self }
        var shown = self
        shown.items = items.filter { !photoIds.contains($0.photo.id) }
        shown.photoCount -= items.count - shown.items.count
        shown.subfolders = subfolders.map { card in
            card.hiding(tree.allPhotos(in: card.folder).count { photoIds.contains($0.id) })
        }
        return shown
    }

    /// 사진을 날짜별 칸으로 나눈다(여행이면 한 칸으로 잇는다). 평소에는 이 폴더에 바로 든 사진만, 칩을 고르면 하위 폴더까지 찾는다.
    func grid(
        filter: PhotoFilter,
        expandedStackIds: Set<SimilarGroup.ID>
    ) -> Grid {
        let matching = items.filter { filter.isEmpty ? $0.isDirect : filter.matches($0) }
        // 거르고 남은 사진끼리만 묶어야 칸의 장 수를 더한 값이 위에 적은 장 수와 같다.
        let stacks = Dictionary(grouping: matching.filter { $0.stackId != nil }, by: { $0.stackId! })
            .filter { $0.value.count > 1 }
            .mapValues { [coverIdByStack] members in
                let cover = members.first { $0.photo.id == coverIdByStack[$0.stackId!] } ?? members[0]
                // 묶음은 대표 사진의 날짜에서 가장 먼저 나오는 사진의 칸에 둔다. 자정을 넘긴 연사도 대표 사진과 머리글의
                // 날짜가 같고, 펼치면 같은 날의 나머지가 그 뒤로 들어가 누른 칸이 밀리지 않는다.
                let anchor = members.first { $0.day == cover.day } ?? cover
                return (cover: cover.photo, anchorId: anchor.photo.id, photos: members.map(\.photo))
            }

        var cellsByDay: [(day: String, cells: [PhotoGridCell])] = []
        for item in matching {
            let cell: PhotoGridCell
            if let stackId = item.stackId, let stack = stacks[stackId] {
                let isAnchor = item.photo.id == stack.anchorId
                if expandedStackIds.contains(stackId) {
                    cell = PhotoGridCell(photo: item.photo, stack: isAnchor ? .expanded(id: stackId) : nil)
                } else if isAnchor {
                    cell = PhotoGridCell(photo: stack.cover, stack: .collapsed(id: stackId, photos: stack.photos))
                } else {
                    continue
                }
            } else {
                cell = PhotoGridCell(photo: item.photo)
            }
            if cellsByDay.last?.day != item.day { cellsByDay.append((item.day, [])) }
            cellsByDay[cellsByDay.count - 1].cells.append(cell)
        }

        if joinsDays {
            let cells = PhotoGridCell.bundling(cellsByDay.flatMap(\.cells))
            return Grid(photoCount: matching.count, sections: cells.isEmpty ? [] : [PhotoGridSection(id: "folder", cells: cells)])
        }
        let itemsByDay = Dictionary(grouping: matching, by: \.day)
        let sections = cellsByDay.map { day, cells in
            PhotoGridSection(
                id: day,
                header: .init(day: DayText.withWeekday(day), places: (itemsByDay[day] ?? []).reversed().map(\.photo).placeText),
                // RAW와 JPEG는 찍은 시각이 같아 같은 날에 든다.
                cells: PhotoGridCell.bundling(cells)
            )
        }
        return Grid(photoCount: matching.count, sections: sections)
    }
}

extension [Photo] {
    /// 사진이 놓인 순서대로 장소를 한 번씩 적는다. "애월 · 협재". 이름이 없는 사진은 뺀다.
    var placeText: String {
        var seen: Set<String> = []
        return compactMap(\.placeName).filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}

extension FolderTree {
    /// 맨 위 단계의 "여행" 폴더와 그 아래. 폴더 추천과 같은 기준이라(`topFolder(named:)`) 이름을 바꾸면 날짜 머리글이 다시 나온다.
    func isTravel(_ folder: Folder) -> Bool {
        guard let travel = topFolder(named: "여행") else { return false }
        return path(to: folder).first?.id == travel.id
    }
}

extension FolderDetail: FolderRenamable {
    var renamableFolders: [Folder] { source.folders }
}
