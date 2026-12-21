/// 검색어의 한 낱말이 가리키는 것. 칩 하나가 된다.
struct SearchMeaning: Identifiable, Hashable, Sendable {
    /// 칩이 놓이는 순서.
    enum Kind: Int, Sendable {
        case place, person, pet, tag, folder, film
    }

    /// 이름 하나.
    struct Part: Hashable, Sendable {
        let key: String
        let kind: Kind
        /// 장소와 필름은 이름, 나머지는 id. 이름이 같은 폴더와 사람이 있어 이름만으로는 가를 수 없다.
        let targets: Set<String>
        let title: String
    }

    struct ID: Hashable, Sendable {
        let keys: [String]
        let kinds: [Kind]
    }

    /// 보통은 하나다. "애월 콩이"라는 폴더가 있을 때 장소 애월과 반려동물 콩이로 나눠 읽은 뜻은 둘이고, 모두 맞아야 한다.
    let parts: [Part]

    var id: ID { ID(keys: parts.map(\.key), kinds: parts.map(\.kind)) }

    /// "장소 · 애월 + 반려동물 · 콩이"
    var title: String { parts.map(\.title).joined(separator: " + ") }
}

/// 검색어에서 잘라낸 한 조각. "이나무 회사"처럼 띄어 쓴 이름은 통째로 하나다.
struct SearchWord: Identifiable, Hashable, Sendable {
    let text: String
    /// 통째로 읽은 뜻이 먼저, 나눠 읽은 뜻이 뒤에 온다. 알아듣지 못한 말이면 비어 있고, 메모에서만 찾는다.
    let meanings: [SearchMeaning]

    /// 대소문자를 가리지 않는 이름. 한글의 NFC와 NFD는 Swift의 `==`가 같은 글로 본다.
    var key: String { text.lowercased() }
    var id: String { key }
}

extension String {
    var searchWords: [String] { split(whereSeparator: \.isWhitespace).map(String.init) }

    /// 이름끼리 비교하는 글. 띄어쓰기의 수와 대소문자를 맞추고, "이나무 (2)"는 "이나무(2)"와 같게 본다.
    var searchKey: String {
        searchWords.joined(separator: " ").lowercased().replacing(/\s(\([0-9]+\))/) { $0.output.1 }
    }

    /// 글자마다 소문자로 바꾼 값. 글 전체를 바꾸면 글자 수가 달라질 수 있어, 찾은 자리가 원래 글과 어긋난다.
    var searchLetters: [String] { map { $0.isWhitespace ? " " : $0.lowercased() } }
}

extension [String] {
    /// 이 글자들 안에서 `word`가 나온 자리. 겹치는 자리는 앞의 것만 센다.
    func ranges(ofLetters word: [String]) -> [Range<Int>] {
        guard !word.isEmpty else { return [] }
        var found: [Range<Int>] = []
        var start = 0
        while start + word.count <= count {
            if self[start..<start + word.count].elementsEqual(word) {
                found.append(start..<start + word.count)
                start += word.count
            } else {
                start += 1
            }
        }
        return found
    }
}

/// 찾은 말을 강조할 수 있게 자른 메모.
struct MemoExcerpt: Equatable {
    struct Run: Equatable {
        var text: String
        let isMatch: Bool
    }

    let runs: [Run]

    /// 긴 메모의 뒤쪽에서 찾았으면 찾은 말이 보이게 앞을 줄인다.
    init(body: String, keys: [String]) {
        let letters = body.searchLetters
        let matched = Set(keys.flatMap { letters.ranges(ofLetters: $0.searchLetters) }.joined())
        let first = matched.min() ?? 0
        let start = first > Self.leadingLimit ? first - Self.leadingContext : 0

        var runs: [Run] = start > 0 ? [Run(text: "…", isMatch: false)] : []
        for (index, character) in body.enumerated().dropFirst(start) {
            // 줄을 바꾸면 카드 안에서 찾은 말이 아래로 밀려 보이지 않는다.
            let character = character.isNewline ? " " : character
            let isMatch = matched.contains(index)
            if runs.last?.isMatch == isMatch {
                runs[runs.count - 1].text.append(character)
            } else {
                runs.append(Run(text: String(character), isMatch: isMatch))
            }
        }
        self.runs = runs
    }

    private static let leadingLimit = 30
    private static let leadingContext = 12
}
