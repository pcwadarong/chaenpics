import Foundation

/// 검색이 읽는 값 전부. 한 번 읽어 두면 찾을 때는 저장소를 다시 부르지 않아서, 네트워크가 없어도 되고 늦게 온 옛 결과도 없다.
struct SearchLibrary: Sendable, PhotoEditable {
    /// 저장소에서 읽은 그대로의 값.
    private struct Source {
        var folders: [Folder]
        var photos: [Photo]
        var tags: [Tag]
        var tagIdsByPhoto: [Photo.ID: Set<Tag.ID>]
        var memos: [Memo]
        let hiddenPersonIds: Set<Tag.ID>
        let inboxId: Folder.ID
    }

    /// 칩이 될 수 있는 이름.
    private struct Name {
        let kind: SearchMeaning.Kind
        let target: String
        let text: String
        let key: String
        /// 이름의 낱말. 낱말 하나만 맞아도 되는 종류에서 쓴다. "부산 (2)"의 번호는 혼자서 이름이 되지 않아 뺀다.
        let pieces: [String]
        /// 칩에는 나오지만 먼저 권하지는 않는다.
        var isHidden = false
        /// 사진에 쓰인 이름. 아니면 골라도 결과가 없어 권하지 않는다.
        var isUsed = true

        init(_ kind: SearchMeaning.Kind, target: String, text: String, isHidden: Bool = false, isUsed: Bool = true) {
            self.kind = kind
            self.target = target
            self.text = text
            key = text.searchKey
            pieces = text.lowercased().searchWords.filter { $0.wholeMatch(of: /\([0-9]+\)/) == nil }
            self.isHidden = isHidden
            self.isUsed = isUsed
        }
    }

    private struct SearchableMemo {
        let entry: MemoEntry
        let letters: [String]
    }

    private var source: Source
    let tree: FolderTree
    private let names: [Name]
    private let memos: [SearchableMemo]
    private let photosByDay: [Date: [Photo]]

    var inboxId: Folder.ID { source.inboxId }
    var allTags: [Tag] { source.tags.inChipOrder }

    func tagIds(of photos: [Photo]) -> [Photo.ID: Set<Tag.ID>] {
        Dictionary(uniqueKeysWithValues: photos.map { ($0.id, source.tagIdsByPhoto[$0.id] ?? []) })
    }

    init(
        folders: [Folder], photos: [Photo], tags: [Tag], photoTags: [PhotoTag], memos: [Memo],
        dismissed: [DismissedSuggestion], inboxId: Folder.ID
    ) {
        self.init(source: Source(
            folders: folders, photos: photos, tags: tags,
            tagIdsByPhoto: Dictionary(grouping: photoTags, by: \.photoId).mapValues { Set($0.map(\.tagId)) },
            memos: memos, hiddenPersonIds: Set(dismissed.filter { $0.kind == .hiddenPerson }.map(\.targetId)),
            inboxId: inboxId
        ))
    }

    private init(source: Source) {
        self.source = source
        tree = FolderTree(folders: source.folders, photos: source.photos)
        names = Self.names(in: source)
        memos = MemoEntry.newestFirst(photos: source.photos, memos: source.memos)
            .map { SearchableMemo(entry: $0, letters: $0.memo.body.searchLetters) }
        photosByDay = Dictionary(
            uniqueKeysWithValues: PhotoDays(photos: source.photos, memos: []).days.map { ($0.date, $0.photos) }
        )
    }

    private static func names(in source: Source) -> [Name] {
        let usedTagIds = Set(source.photos.flatMap { source.tagIdsByPhoto[$0.id] ?? [] })
        let tags = source.tags.inChipOrder.map { tag in
            let kind: SearchMeaning.Kind = switch tag.kind {
            case .person: .person
            case .pet: .pet
            case .topic, .occasion, .mood: .tag
            }
            return Name(
                kind, target: tag.id, text: tag.name,
                isHidden: source.hiddenPersonIds.contains(tag.id), isUsed: usedTagIds.contains(tag.id)
            )
        }
        let places = Set(source.photos.compactMap(\.placeName)).sorted()
        let films = Set(source.photos.compactMap(\.filmStock)).sorted()
        return places.map { Name(.place, target: $0, text: $0) } + tags
            + source.folders.map { Name(.folder, target: $0.id, text: $0.name) }
            + films.map { Name(.film, target: $0, text: $0) }
    }

    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !source.folders.contains(where: { $0.id == folder.id }) else { return }
        source.folders.append(folder)
        self = SearchLibrary(source: source)
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        source.photos.apply(savedEdits)
        source.memos.apply(savedEdits)
        for saved in savedEdits {
            switch saved {
            case .photo, .trashed, .restored, .memos, .links, .faces: break
            case .tags(let photoId, let choices): source.tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag):
                if let index = source.tags.firstIndex(where: { $0.id == tag.id }) {
                    source.tags[index] = tag
                } else {
                    source.tags.append(tag)
                }
            case .removedTag(let tagId): source.tags.removeAll { $0.id == tagId }
            }
        }
        self = SearchLibrary(source: source)
    }
}

// MARK: - 검색어 읽기

extension SearchLibrary {
    /// 검색어를 아는 이름으로 나눈다. 띄어 쓴 이름이 먼저 잡히게 긴 것부터 맞춰 본다.
    func words(in text: String) -> [SearchWord] {
        let pieces = text.searchWords
        // "이나무(2)"를 "이나무 (2)"로 쓸 수 있어 하나 더 길게 본다.
        let longestName = (names.map(\.pieces.count).max() ?? 1) + 1
        var words: [SearchWord] = []
        var start = 0
        while start < pieces.count {
            var length = min(longestName, pieces.count - start)
            var parts = parts(of: pieces[start..<start + length])
            while length > 1, parts.isEmpty {
                length -= 1
                parts = self.parts(of: pieces[start..<start + length])
            }
            let phrase = pieces[start..<start + length]
            let splits = parts.isEmpty ? [] : self.splits(of: phrase, excluding: parts)
            words.append(SearchWord(
                text: phrase.joined(separator: " "), meanings: (parts.map { [$0] } + splits).map(SearchMeaning.init)
            ))
            start += length
        }
        return words
    }

    /// 통째로 읽은 이름. 종류마다 하나다. `whole`은 더 긴 말로 이미 찾은 이름이라 뺀다.
    private func parts(of pieces: ArraySlice<String>, excluding whole: [SearchMeaning.Part] = []) -> [SearchMeaning.Part] {
        let text = pieces.joined(separator: " ")
        let key = text.searchKey
        let found = names.filter { name in
            // 장소, 폴더, 필름은 낱말 하나만 맞아도 된다. "제주"는 "2026.10 제주"를, "portra"는 "Portra 400"을 찾는다.
            // 사람과 태그는 "이나무"와 "이나무 회사"가 다른 것이라 전부 맞아야 한다.
            let isPartial = pieces.count == 1 && [.place, .folder, .film].contains(name.kind) && name.pieces.contains(key)
            return (name.key == key || isPartial) && !whole.contains { $0.kind == name.kind && $0.targets.contains(name.target) }
        }
        return Dictionary(grouping: found, by: \.kind).sorted { $0.key.rawValue < $1.key.rawValue }.map { kind, names in
            SearchMeaning.Part(
                key: text.lowercased(), kind: kind, targets: Set(names.map(\.target)),
                title: Self.title(of: names, kind: kind, text: text)
            )
        }
    }

    /// 통째로 이름인 말을 나눠 읽은 뜻. 나눈 말이 모두 이름일 때만 있다.
    /// 없으면 "애월 콩이"라는 폴더를 만든 뒤로 애월에서 찍은 콩이 사진이 말없이 빠진다.
    private func splits(of pieces: ArraySlice<String>, excluding whole: [SearchMeaning.Part]) -> [[SearchMeaning.Part]] {
        (1..<max(pieces.count, 1)).flatMap { length in
            let first = parts(of: pieces.prefix(length), excluding: whole)
            guard !first.isEmpty else { return [[SearchMeaning.Part]]() }
            let rest = pieces.dropFirst(length)
            let others = parts(of: rest, excluding: whole).map { [$0] } + splits(of: rest, excluding: whole)
            return first.flatMap { part in
                others.filter { $0.allSatisfy { canMatchTogether(part, $0) } }.map { [part] + $0 }
            }
        }
    }

    /// 사진 한 장은 폴더도 장소도 필름도 하나뿐이다. "2026.10 제주"를 "2026.10 부산"과 "2025.05 제주"로 나눠 읽지 않게 한다.
    private func canMatchTogether(_ one: SearchMeaning.Part, _ other: SearchMeaning.Part) -> Bool {
        guard one.kind == other.kind, [.place, .folder, .film].contains(one.kind) else { return true }
        return !photoValues(of: one).isDisjoint(with: photoValues(of: other))
    }

    /// 사진에 적힌 값으로 바꾼 것. 폴더는 하위 폴더까지다.
    private func photoValues(of part: SearchMeaning.Part) -> Set<String> {
        part.kind == .folder ? Set(part.targets.flatMap(folderIds(under:))) : part.targets
    }

    private static func title(of names: [Name], kind: SearchMeaning.Kind, text: String) -> String {
        let name = names.count == 1 ? names[0].text : "\(text) \(names.count.countText)\(kind.counter)"
        return "\(kind.name) · \(name)" + (names.contains(where: \.isHidden) ? " · 숨김" : "")
    }

    /// 입력한 말과 비슷한 이름. "이나무"를 찾을 때 "이나무(2)"가 따로 있다는 것도 여기서 알린다.
    func suggestions(for words: [SearchWord]) -> [SearchSuggestion] {
        let searched = Set(words.map(\.text.searchKey))
        var seen = searched
        // 못 알아들은 말에 맞는 이름이 먼저 나와야 고쳐 쓸 수 있다.
        return words.sorted { $0.meanings.isEmpty && !$1.meanings.isEmpty }.flatMap { word in
            let letters = word.text.comparableLetters
            return names.filter { name in
                guard name.isUsed, !name.isHidden, !seen.contains(name.key) else { return false }
                let other = name.text.comparableLetters
                guard other.contains(letters) || letters.contains(other) else { return false }
                // 이미 이 낱말로 함께 찾고 있는 이름은 권하지 않는다.
                return !word.meanings.flatMap(\.parts).contains { $0.kind == name.kind && $0.targets.contains(name.target) }
            }
            .filter { seen.insert($0.key).inserted }
            .map { SearchSuggestion(key: word.key, name: $0.text) }
        }
        .prefix(Self.suggestionLimit).map(\.self)
    }

    private static let suggestionLimit = 5
}

private extension SearchMeaning.Kind {
    var name: String {
        switch self {
        case .place: "장소"
        case .person: "사람"
        case .pet: "반려동물"
        case .tag: "태그"
        case .folder: "폴더"
        case .film: "필름"
        }
    }

    var counter: String {
        switch self {
        case .place, .folder: "곳"
        case .person: "명"
        case .pet: "마리"
        case .tag: "개"
        case .film: "종"
        }
    }
}

// MARK: - 찾기

extension SearchLibrary {
    /// 검색어의 모든 낱말에 맞는 사진과 메모. 낱말 하나가 여러 뜻이면 그중 하나만 맞아도 된다.
    func result(for query: SearchQuery) -> SearchResult {
        let words = words(in: query.text)
        let filters = filters(for: words, off: query.offMeanings)
        let scope = query.scopeId.map(folderIds(under:))
        let found = find(filters, in: scope)
        return SearchResult(
            words: words, hasFilters: !filters.isEmpty, photos: found.photos, memos: found.memos,
            relaxations: found.isEmpty ? relaxations(of: query, words: words) : []
        )
    }

    /// 낱말 하나로 거르는 조건.
    private struct Filter {
        struct Part {
            let key: String
            let kind: SearchMeaning.Kind
            let values: Set<String>

            func matches(_ photo: Photo, tagIds: Set<Tag.ID>) -> Bool {
                switch kind {
                case .place: photo.placeName.map(values.contains) ?? false
                case .person, .pet, .tag: !values.isDisjoint(with: tagIds)
                case .folder: values.contains(photo.folderId)
                case .film: photo.filmStock.map(values.contains) ?? false
                }
            }
        }

        let key: String
        /// 켜 둔 뜻. 하나의 이름이 모두 맞으면 된다. 알아듣지 못한 말이면 비어 있다.
        let meanings: [[Part]]
        /// 알아듣지 못한 말이 메모에 있는 사진.
        let memoPhotoIds: Set<Photo.ID>

        var keys: [String] { [key] + meanings.flatMap { $0.map(\.key) } }

        /// `keys`는 메모에 있는 말이고, 나머지는 사진이 채운다. 맞으면 메모에서 쓰인 말을, 아니면 nil을 준다.
        func matchedKeys(_ photo: Photo?, tagIds: Set<Tag.ID>, inMemo keys: Set<String> = []) -> Set<String>? {
            var matched: [Set<String>] = keys.contains(key) ? [[key]] : []
            if meanings.isEmpty, let photo, memoPhotoIds.contains(photo.id) { matched.append([]) }
            for parts in meanings where parts.allSatisfy({ part in
                keys.contains(part.key) || photo.map { part.matches($0, tagIds: tagIds) } ?? false
            }) {
                matched.append(keys.intersection(parts.map(\.key)))
            }
            return matched.isEmpty ? nil : matched.reduce(into: []) { $0.formUnion($1) }
        }
    }

    private struct Found {
        let photos: [Photo]
        let memos: [MemoHit]

        var isEmpty: Bool { photos.isEmpty && memos.isEmpty }
    }

    /// 칩을 모두 끈 낱말은 빠진다.
    private func filters(for words: [SearchWord], off: Set<SearchMeaning.ID>) -> [Filter] {
        var seen: Set<String> = []
        return words.filter { seen.insert($0.key).inserted }.compactMap { word in
            if word.meanings.isEmpty {
                let letters = word.key.searchLetters
                let photoIds = memos.filter { $0.entry.day == nil && !$0.letters.ranges(ofLetters: letters).isEmpty }
                    .compactMap(\.entry.photo?.id)
                return Filter(key: word.key, meanings: [], memoPhotoIds: Set(photoIds))
            }
            let meanings = word.meanings.filter { !off.contains($0.id) }
            guard !meanings.isEmpty else { return nil }
            return Filter(key: word.key, meanings: meanings.map { meaning in
                meaning.parts.map { .init(key: $0.key, kind: $0.kind, values: photoValues(of: $0)) }
            }, memoPhotoIds: [])
        }
    }

    private func folderIds(under id: Folder.ID) -> Set<Folder.ID> {
        guard let folder = tree.folder(id) else { return [id] }
        return Set(([folder] + tree.descendants(of: folder)).map(\.id))
    }

    private func find(_ filters: [Filter], in scope: Set<Folder.ID>?) -> Found {
        guard !filters.isEmpty else { return Found(photos: [], memos: []) }

        /// 모든 낱말에 맞으면 메모에서 쓰인 말을, 아니면 nil을 준다.
        func matchedKeys(_ photo: Photo?, inMemo keys: Set<String> = []) -> Set<String>? {
            if let scope, !(photo.map { scope.contains($0.folderId) } ?? false) { return nil }
            let tagIds = photo.flatMap { source.tagIdsByPhoto[$0.id] } ?? []
            var matched: Set<String> = []
            for filter in filters {
                guard let keys = filter.matchedKeys(photo, tagIds: tagIds, inMemo: keys) else { return nil }
                matched.formUnion(keys)
            }
            return matched
        }

        var seen: Set<String> = []
        let keys = filters.flatMap(\.keys).filter { seen.insert($0).inserted }.map { (key: $0, letters: $0.searchLetters) }
        let hits = memos.compactMap { memo -> MemoHit? in
            let inMemo = Set(keys.filter { !memo.letters.ranges(ofLetters: $0.letters).isEmpty }.map(\.key))
            guard !inMemo.isEmpty else { return nil }
            // 메모에 없는 낱말은 그 메모의 사진이 채운다. 하루 메모는 그날의 사진 한 장이 모두 채워야 하고,
            // 모든 낱말이 메모에 있으면 사진이 없는 날이어도 된다.
            let photos = memo.entry.day.map { [nil] + (photosByDay[$0] ?? []) } ?? [memo.entry.photo]
            let matched = photos.compactMap { matchedKeys($0, inMemo: inMemo) }.reduce(into: Set<String>()) { $0.formUnion($1) }
            return matched.isEmpty ? nil : MemoHit(entry: memo.entry, keys: keys.map(\.key).filter(matched.contains))
        }
        return Found(photos: source.photos.filter { matchedKeys($0) != nil }, memos: hits)
    }

    /// 조건을 하나만 풀었을 때 결과가 생기는 것. 나눠 읽은 낱말은 나눈 말도 하나씩 빼 본다.
    private func relaxations(of query: SearchQuery, words: [SearchWord]) -> [SearchRelaxation] {
        var seen: Set<String> = []
        var changes = words.filter { seen.insert($0.key).inserted }.flatMap { word in
            let splits = word.meanings.map(\.parts).filter { $0.count > 1 && !query.offMeanings.contains(SearchMeaning(parts: $0).id) }
            let partial = splits.flatMap { parts in
                parts.indices.map { index in
                    (parts[index].key, parts.enumerated().filter { $0.offset != index }.map(\.element.key).joined(separator: " "))
                }
            }
            return ([(word.text, "")] + partial).map { dropped, rest in
                let text = words.compactMap { $0.key == word.key ? rest : $0.text }.filter { !$0.isEmpty }.joined(separator: " ")
                return SearchRelaxation.Change.drop(dropped, text: text)
            }
        }
        if query.scopeId != nil { changes.append(.leaveFolder) }

        var seenChanges: Set<SearchRelaxation.Change> = []
        return changes.filter { seenChanges.insert($0).inserted }.compactMap { change in
            let changed = change.applied(to: query)
            let filters = filters(for: self.words(in: changed.text), off: changed.offMeanings)
            let found = find(filters, in: changed.scopeId.map(folderIds(under:)))
            return found.isEmpty ? nil : SearchRelaxation(change: change, photoCount: found.photos.count, memoCount: found.memos.count)
        }
    }
}

/// 찾을 조건. 화면에 보이는 입력과 칩이 전부라, 같은 조건은 늘 같은 결과를 준다.
struct SearchQuery: Equatable, Sendable {
    var text = ""
    /// 눌러서 끈 칩.
    var offMeanings: Set<SearchMeaning.ID> = []
    /// 이 폴더와 하위 폴더에서만 찾는다.
    var scopeId: Folder.ID?
}

struct SearchSuggestion: Identifiable, Hashable, Sendable {
    /// 바꿔 쓸 낱말.
    let key: String
    let name: String

    var id: String { name }
}

/// 결과가 없을 때 바꿔볼 것.
struct SearchRelaxation: Identifiable, Hashable, Sendable {
    enum Change: Hashable, Sendable {
        /// `text`는 이 말을 뺀 검색어다.
        case drop(String, text: String)
        case leaveFolder

        func applied(to query: SearchQuery) -> SearchQuery {
            var query = query
            switch self {
            case .drop(_, let text): query.text = text
            case .leaveFolder: query.scopeId = nil
            }
            return query
        }
    }

    let change: Change
    let photoCount: Int
    let memoCount: Int

    var id: Change { change }

    var title: String {
        let count = photoCount > 0 ? photoCount.photoCountText : "메모 \(memoCount.countText)개"
        return switch change {
        case .drop(let word, _): "‘\(word)’ 빼고 찾기 · \(count)"
        case .leaveFolder: "모든 폴더에서 찾기 · \(count)"
        }
    }
}

struct MemoHit: Identifiable, Sendable {
    let entry: MemoEntry
    /// 이 메모에 들어 있는 낱말.
    let keys: [String]

    var id: Memo.ID { entry.id }

    var excerpt: MemoExcerpt { MemoExcerpt(body: entry.memo.body, keys: keys) }
}

struct SearchResult: Sendable {
    let words: [SearchWord]
    /// 켜진 조건이 하나라도 있는지. 없으면 아직 찾지 않은 것이다.
    let hasFilters: Bool
    let photoCount: Int
    let days: [PhotoDays.Day]
    let memos: [MemoHit]
    let relaxations: [SearchRelaxation]

    init(words: [SearchWord], hasFilters: Bool, photos: [Photo], memos: [MemoHit], relaxations: [SearchRelaxation]) {
        self.words = words
        self.hasFilters = hasFilters
        photoCount = photos.count
        days = PhotoDays(photos: photos, memos: []).days
        self.memos = memos
        self.relaxations = relaxations
    }

    var isEmpty: Bool { photoCount == 0 && memos.isEmpty }

    /// 같은 낱말을 두 번 써도 칩은 하나다.
    var meanings: [SearchMeaning] {
        var seen: Set<SearchMeaning.ID> = []
        return words.flatMap(\.meanings).filter { seen.insert($0.id).inserted }
    }

    var sections: [PhotoGridSection] { days.map(\.section) }

    /// `hiding`은 옮기거나 지우려고 보내는 중인 사진이다(`BatchSender`). 사진이 모두 빠진 날은 머리글도 뺀다.
    func sections(hiding: Set<Photo.ID>) -> [PhotoGridSection] {
        days.map { $0.hiding(hiding) }.filter { !$0.photos.isEmpty }.map(\.section)
    }

    /// 찾은 사진 전부. 그리드와 같은 순서다. 지도도 이 사진으로 핀을 만든다.
    var photos: [Photo] { days.flatMap(\.photos) }

    /// `photoIds`에 든 사진만 남긴 그리드. 지도에 보이는 범위의 사진을 보여 줄 때 쓴다.
    func sections(onlyIn photoIds: Set<Photo.ID>, hiding: Set<Photo.ID> = []) -> [PhotoGridSection] {
        days.compactMap { day in
            let photos = day.photos.hiding(hiding).filter { photoIds.contains($0.id) }
            return photos.isEmpty ? nil : PhotoDays.Day(date: day.date, photos: photos, memos: day.memos).section
        }
    }

    /// 찾은 사진 메모의 사진. 메모가 여러 개인 사진은 한 번만 있다.
    var memoPhotoIds: [Photo.ID] {
        var seen: Set<Photo.ID> = []
        return memos.filter { $0.entry.day == nil }.compactMap(\.entry.photo?.id).filter { seen.insert($0).inserted }
    }

    /// 낱말 하나를 다른 이름으로 바꾼 검색어.
    func text(replacing key: String, with name: String) -> String {
        words.map { $0.key == key ? name : $0.text }.joined(separator: " ")
    }
}
