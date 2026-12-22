import Foundation

/// 위젯에 놓을 사진을 고르는 곳마다 정한다. 썸네일은 아직 없어서 `WidgetSupplier`가 파일 이름을 채운다.
struct WidgetFeedBuilder: Sendable {
    /// 1시간마다 하루치.
    static let picksPerFeed = 24
    /// "n년 전 오늘"이 많은 날에도 하루치 사진이 그 뒤로 밀려 사라지지 않게 따로 센다.
    static let onThisDayPerFeed = 6

    struct Draft: Sendable {
        let source: WidgetSource
        let title: String
        let onThisDay: [Photo]
        let picks: [Photo]
        /// 하위 폴더는 상위 폴더 이름을 붙인다. 위젯 편집에서 여러 여행의 "1일차"를 가린다.
        var choiceTitle: String? = nil
    }

    let folders: [Folder]
    /// 휴지통에 있는 사진이 섞여 와도 뺀다.
    let photos: [Photo]
    let tags: [Tag]
    let photoTags: [PhotoTag]
    let memos: [Memo]
    let similarGroups: [SimilarGroup]
    let similarMembers: [SimilarMember]
    /// 인물 탭에서 숨긴 사람과 반려동물. 보고 싶지 않다는 뜻이라 위젯에도 목록을 만들지 않는다.
    var hiddenTagIds: Set<Tag.ID> = []

    /// 즐겨찾기, 폴더, 태그 순이다. 사진이 없는 폴더와 태그도 넣어서 위젯이 "사진 없음"과 "목록을 아직 못 받음"을 가린다.
    /// `today`는 기기 시간대 기준의 "2026-12-22"다. 같은 날에는 같은 순서가 나온다.
    func drafts(today: String) -> [Draft] {
        let live = photos.filter { $0.deletedAt == nil }
        let tree = FolderTree(folders: folders, photos: live)
        let photoIdsByTag = Dictionary(grouping: photoTags, by: \.tagId).mapValues { Set($0.map(\.photoId)) }
        let byId = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
        let sources: [(WidgetSource, String, [Photo])] =
            [(.favorites, "즐겨찾기", live.filter(\.favorite))]
                + folders.sorted { ($0.sortOrder, $0.id) < ($1.sortOrder, $1.id) }
                .map { (.folder(id: $0.id), $0.name, tree.allPhotos(in: $0)) }
                + tags.inChipOrder.filter { !hiddenTagIds.contains($0.id) }.map { tag in
                    let ids = photoIdsByTag[tag.id] ?? []
                    return (.tag(id: tag.id), tag.name, live.filter { ids.contains($0.id) })
                }
        return sources.map { source, title, candidates in
            var draft = draft(source: source, title: title, candidates: oneCellEach(candidates), today: today)
            if case .folder(let id) = source, let folder = byId[id] { draft.choiceTitle = path(of: folder, in: byId) }
            return draft
        }
    }

    /// "2026.10 제주 / 1일차". 부모를 따라 올라가고, 고리가 있어도 멈춘다.
    private func path(of folder: Folder, in byId: [Folder.ID: Folder]) -> String {
        var names = [folder.name]
        var seen: Set<Folder.ID> = [folder.id]
        var parentId = folder.parentId
        while let id = parentId, !seen.contains(id), let parent = byId[id] {
            names.insert(parent.name, at: 0)
            seen.insert(id)
            parentId = parent.parentId
        }
        return names.joined(separator: " / ")
    }

    private func draft(source: WidgetSource, title: String, candidates: [Photo], today: String) -> Draft {
        let (todayYear, todayMonthDay) = (today.prefix(4), today.dropFirst(4))
        let onThisDay = candidates
            .filter { photo in
                let day = photo.localDay(of: photo.takenAt)
                return day.dropFirst(4) == todayMonthDay && day.prefix(4) < todayYear
            }
            .sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
            .prefix(Self.onThisDayPerFeed)
        let onThisDayIds = Set(onThisDay.map(\.id))
        var generator = SeededGenerator(seed: "\(today)|\(source.key)")
        let picks = candidates
            .filter { !onThisDayIds.contains($0.id) }
            .sorted { $0.id < $1.id }
            .shuffled(using: &generator)
            .prefix(Self.picksPerFeed)
        return Draft(source: source, title: title, onThisDay: Array(onThisDay), picks: Array(picks))
    }

    /// 앱 그리드(`FolderDetail.grid`, `PhotoGridCell.bundling`)처럼 한 칸에 한 장만 남긴다.
    /// 라이브 포토는 원래 사진 한 장이다.
    private func oneCellEach(_ candidates: [Photo]) -> [Photo] {
        let (photos, stackCovers) = collapsingStacks(candidates)
        // 그리드처럼 접은 묶음의 칸은 RAW+JPEG로 다시 묶지 않는다. 표지는 RAW가 아닌 사진이다.
        let bundled = photos.filter { !stackCovers.contains($0.id) }.bundleGroups.map { $0[0] }
        let kept = stackCovers.union(bundled.map(\.id))
        return photos.filter { kept.contains($0.id) }
    }

    /// 고른 곳에 비슷한 사진 묶음의 사진이 둘 이상 있으면 대표 사진 한 장만 남기고, 대표 사진이 없으면 가장 최근에 찍은
    /// 사진을 남긴다. 접은 칸의 사진 id도 함께 돌려준다.
    private func collapsingStacks(_ candidates: [Photo]) -> (photos: [Photo], stackCovers: Set<Photo.ID>) {
        let coverByStack = Dictionary(
            uniqueKeysWithValues: similarGroups.filter(\.stacked).map { ($0.id, $0.coverPhotoId) }
        )
        // 사진 한 장이 묶음 두 개에 들어 있어도 그리드처럼 하나로 정한다.
        let stackByPhoto = Dictionary(
            similarMembers.filter { coverByStack[$0.groupId] != nil }.map { ($0.photoId, $0.groupId) },
            uniquingKeysWith: min
        )
        let newestFirst = candidates.sorted {
            ($0.localDay(of: $0.takenAt), $0.takenAt, $0.id) > ($1.localDay(of: $1.takenAt), $1.takenAt, $1.id)
        }
        let membersByStack = Dictionary(grouping: newestFirst.filter { stackByPhoto[$0.id] != nil }) {
            stackByPhoto[$0.id]!
        }
        .filter { $0.value.count > 1 }
        let keptByStack = membersByStack.mapValues { members in
            members.first { $0.id == coverByStack[stackByPhoto[$0.id]!] } ?? members[0]
        }
        let photos = newestFirst.filter { photo in
            guard let stackId = stackByPhoto[photo.id], let kept = keptByStack[stackId] else { return true }
            return kept.id == photo.id
        }
        return (photos, Set(keptByStack.values.map(\.id)))
    }

    /// 사진 메모의 첫 줄. 여러 개면 최근에 고친 것이다.
    func memoLine(of photoId: Photo.ID) -> String? {
        memos.filter { $0.targetKind == .photo && $0.targetId == photoId }.newestFirst
            .lazy
            .compactMap { memo in
                memo.body.split(whereSeparator: \.isNewline)
                    .lazy
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .first { !$0.isEmpty }
            }
            .first
    }
}

/// 같은 글에서 같은 순서를 내는 난수. 위젯 목록을 다시 만들어도 그날 순서가 바뀌지 않게 한다.
/// `Hasher`는 실행할 때마다 값이 달라서 쓰지 않는다.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: String) {
        // FNV-1a
        state = seed.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
    }

    // SplitMix64
    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}
