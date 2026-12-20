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
        /// 칩에는 나오지만 먼저 권하지는 않는다.
        var isHidden = false
        /// 사진에 쓰인 이름. 아니면 골라도 결과가 없어 권하지 않는다.
        var isUsed = true

        init(_ kind: SearchMeaning.Kind, target: String, text: String, isHidden: Bool = false, isUsed: Bool = true) {
            self.kind = kind
            self.target = target
            self.text = text
            key = text.searchKey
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
            case .photo, .trashed, .restored, .memos, .links: break
            case .tags(let photoId, let choices): source.tagIdsByPhoto[photoId, default: []].apply(choices)
            case .newTag(let tag):
                if let index = source.tags.firstIndex(where: { $0.id == tag.id }) {
                    source.tags[index] = tag
                } else {
                    source.tags.append(tag)
                }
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
        let longestName = names.map { $0.key.count { $0 == " " } + 1 }.max() ?? 1
        var words: [SearchWord] = []
        var start = 0
        while start < pieces.count {
            var length = min(longestName, pieces.count - start)
            var word = word(pieces[start..<start + length])
            while length > 1, word.meanings.isEmpty {
                length -= 1
                word = self.word(pieces[start..<start + length])
            }
            words.append(word)
            start += length
        }
        return words
    }

    private func word(_ pieces: ArraySlice<String>) -> SearchWord {
        let text = pieces.joined(separator: " ")
        let key = text.lowercased()
        let exact = names.filter { $0.key == key }
        // 띄어 쓴 이름은 전부 맞을 때만 이름으로 본다. "제주"는 "2026.10 제주"를, "portra"는 "Portra 400"을 찾는다.
        // 사람과 태그는 "이나무"와 "이나무 회사"가 다른 것이라 전부 맞아야 한다.
        let partial = pieces.count > 1 ? [] : names.filter {
            [.place, .folder, .film].contains($0.kind) && $0.key.split(separator: " ").contains { $0 == key }
        }
        let exactKinds = Set(exact.map(\.kind))
        let found = Dictionary(grouping: exact + partial.filter { !exactKinds.contains($0.kind) }, by: \.kind)
        return SearchWord(
            text: text,
            meanings: found.sorted { $0.key.rawValue < $1.key.rawValue }.map { kind, names in
                SearchMeaning(
                    id: .init(key: key, kind: kind), targets: Set(names.map(\.target)),
                    title: Self.title(of: names, kind: kind, text: text)
                )
            }
        )
    }

    private static func title(of names: [Name], kind: SearchMeaning.Kind, text: String) -> String {
        let name = names.count == 1 ? names[0].text : "\(text) \(names.count.countText)\(kind.counter)"
        return "\(kind.name) · \(name)" + (names.contains(where: \.isHidden) ? " · 숨김" : "")
    }

    /// 입력한 말과 비슷한 이름. "이나무"를 찾을 때 "이나무(2)"가 따로 있다는 것도 여기서 알린다.
    func suggestions(for words: [SearchWord]) -> [SearchSuggestion] {
        let searched = Set(words.map(\.key))
        var seen = searched
        // 못 알아들은 말에 맞는 이름이 먼저 나와야 고쳐 쓸 수 있다.
        return words.sorted { $0.meanings.isEmpty && !$1.meanings.isEmpty }.flatMap { word in
            let letters = word.text.comparableLetters
            return names.filter { name in
                guard name.isUsed, !name.isHidden, !seen.contains(name.key) else { return false }
                let other = name.text.comparableLetters
                guard other.contains(letters) || letters.contains(other) else { return false }
                // 이미 이 낱말로 함께 찾고 있는 이름은 권하지 않는다.
                return !word.meanings.contains { $0.id.kind == name.kind && $0.targets.contains(name.target) }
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
            relaxations: found.isEmpty ? relaxations(of: filters, in: scope) : []
        )
    }

    /// 낱말 하나로 거르는 조건.
    private struct Filter {
        let word: SearchWord
        let letters: [String]
        private let targets: [SearchMeaning.Kind: Set<String>]
        private let memoPhotoIds: Set<Photo.ID>

        init(word: SearchWord, targets: [SearchMeaning.Kind: Set<String>], memoPhotoIds: Set<Photo.ID>) {
            self.word = word
            letters = word.key.searchLetters
            self.targets = targets
            self.memoPhotoIds = memoPhotoIds
        }

        func matches(_ photo: Photo, tagIds: Set<Tag.ID>) -> Bool {
            if word.meanings.isEmpty { return memoPhotoIds.contains(photo.id) }
            return targets.contains { kind, targets in
                switch kind {
                case .place: photo.placeName.map(targets.contains) ?? false
                case .person, .pet, .tag: !targets.isDisjoint(with: tagIds)
                case .folder: targets.contains(photo.folderId)
                case .film: photo.filmStock.map(targets.contains) ?? false
                }
            }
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
                return Filter(word: word, targets: [:], memoPhotoIds: Set(photoIds))
            }
            let meanings = word.meanings.filter { !off.contains($0.id) }
            guard !meanings.isEmpty else { return nil }
            return Filter(word: word, targets: Dictionary(uniqueKeysWithValues: meanings.map { meaning in
                let isFolder = meaning.id.kind == .folder
                return (meaning.id.kind, isFolder ? Set(meaning.targets.flatMap(folderIds(under:))) : meaning.targets)
            }), memoPhotoIds: [])
        }
    }

    private func folderIds(under id: Folder.ID) -> Set<Folder.ID> {
        guard let folder = tree.folder(id) else { return [id] }
        return Set(([folder] + tree.descendants(of: folder)).map(\.id))
    }

    private func find(_ filters: [Filter], in scope: Set<Folder.ID>?) -> Found {
        guard !filters.isEmpty else { return Found(photos: [], memos: []) }

        func matches(_ photo: Photo, _ filters: [Filter]) -> Bool {
            guard scope?.contains(photo.folderId) ?? true else { return false }
            let tagIds = source.tagIdsByPhoto[photo.id] ?? []
            return filters.allSatisfy { $0.matches(photo, tagIds: tagIds) }
        }

        let hits = memos.compactMap { memo -> MemoHit? in
            let inBody = filters.map { !memo.letters.ranges(ofLetters: $0.letters).isEmpty }
            guard inBody.contains(true) else { return nil }
            // 메모에 없는 낱말은 그 메모의 사진이 채운다. 하루 메모는 그날의 사진 한 장이 모두 채워야 한다.
            let rest = zip(filters, inBody).filter { !$1 }.map(\.0)
            let isFilled = if let day = memo.entry.day {
                (rest.isEmpty && scope == nil) || (photosByDay[day] ?? []).contains { matches($0, rest) }
            } else {
                memo.entry.photo.map { matches($0, rest) } ?? false
            }
            guard isFilled else { return nil }
            return MemoHit(entry: memo.entry, keys: zip(filters, inBody).filter(\.1).map(\.0.word.key))
        }
        return Found(photos: source.photos.filter { matches($0, filters) }, memos: hits)
    }

    /// 조건을 하나만 풀었을 때 결과가 생기는 것.
    private func relaxations(of filters: [Filter], in scope: Set<Folder.ID>?) -> [SearchRelaxation] {
        guard !filters.isEmpty else { return [] }
        var changes = filters.map { filter in
            (SearchRelaxation.Change.drop(filter.word), filters.filter { $0.word.key != filter.word.key }, scope)
        }
        if scope != nil { changes.append((.leaveFolder, filters, nil)) }
        return changes.compactMap { change, filters, scope in
            let found = find(filters, in: scope)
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
        case drop(SearchWord)
        case leaveFolder
    }

    let change: Change
    let photoCount: Int
    let memoCount: Int

    var id: Change { change }

    var title: String {
        let count = photoCount > 0 ? photoCount.photoCountText : "메모 \(memoCount.countText)개"
        return switch change {
        case .drop(let word): "‘\(word.text)’ 빼고 찾기 · \(count)"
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

    /// 찾은 사진 메모의 사진. 메모가 여러 개인 사진은 한 번만 있다.
    var memoPhotoIds: [Photo.ID] {
        var seen: Set<Photo.ID> = []
        return memos.filter { $0.entry.day == nil }.compactMap(\.entry.photo?.id).filter { seen.insert($0).inserted }
    }

    /// 낱말 하나를 빼거나 다른 이름으로 바꾼 검색어.
    func text(replacing key: String, with name: String? = nil) -> String {
        words.compactMap { $0.key == key ? name : $0.text }.joined(separator: " ")
    }
}
