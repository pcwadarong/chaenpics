import Foundation

/// `library.json` 전체. 키 이름은 `docs/PLAN.md` 데이터 모델의 컬럼 이름과 같다.
struct MockLibrary: Sendable, Decodable {
    var folders: [Folder]
    var photos: [Photo]
    var tags: [Tag]
    var photoTags: [PhotoTag]
    var memos: [Memo]
    var links: [PhotoLink]
    var faces: [Face]
    var dismissedSuggestions: [DismissedSuggestion]
    var similarGroups: [SimilarGroup]
    var similarMembers: [SimilarMember]
    /// 폰이 찾아 올린 사본 짝(`copy_pairs`). 정리 탭의 "똑같아 보이는 사진"이 읽는다.
    var copyPairs: [CopyPair]

    static func load() throws -> MockLibrary {
        guard let url = Bundle.main.url(forResource: "library", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MockLibrary.self, from: Data(contentsOf: url))
    }

    /// 사진이 많은 서재를 흉내 낸다. 화면 시험이 1만 장에서 끌어 고르기가 끊기지 않는지 볼 때 쓴다.
    /// 지워지지 않은 첫 사진을 본떠 id만 바꾸고, 그 전날부터 하루에 30장씩 이전 날로 놓는다. 그림은 id로 정해지는 단색이다.
    mutating func addCopies(_ count: Int) throws {
        guard count > 0, let model = photos.first(where: { $0.deletedAt == nil }) else { return }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        guard var json = try JSONSerialization.jsonObject(with: encoder.encode(model)) as? [String: Any] else { return }
        json["takenAtOverride"] = nil
        json["bundleId"] = nil
        let start = model.takenAtOriginal.addingTimeInterval(-86_400)
        for index in 0..<count {
            json["id"] = "photo-many-\(index)"
            json["sha256"] = String(format: "%064x", index)
            json["takenAtOriginal"] = start.addingTimeInterval(-Double(index / 30) * 86_400 - Double(index % 30) * 60)
                .timeIntervalSinceReferenceDate
            photos.append(try decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)))
        }
    }
}

