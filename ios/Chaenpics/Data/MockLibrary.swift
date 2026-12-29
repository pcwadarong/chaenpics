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

    /// 사진이 많은 서재를 흉내 낸다. 화면 시험이 1만 장에서 끌어 고르기와 지도가 끊기지 않는지 볼 때 쓴다.
    /// 지워지지 않은 첫 사진을 본떠 id만 바꾸고, 그 전날부터 하루에 30장씩 이전 날로 놓는다. 그림은 id로 정해지는 단색이다.
    /// 위치는 공개된 곳(`copyPlaces`) 둘레 10km 안에 고르게 흩는다. 공개 레포라 실제 사는 곳 같은 자리는 쓰지 않는다.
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
            let place = Self.copyPlaces[index % Self.copyPlaces.count]
            // 열면 늘 같은 자리에 놓이게 난수 대신 id 번호로 흩는다.
            json["lat"] = place.lat + Double(index * 7_919 % 1_000) / 10_000 - 0.05
            json["lng"] = place.lng + Double(index * 104_729 % 1_000) / 10_000 - 0.05
            json["locationOverride"] = nil
            json["placeName"] = place.name
            json["placeDetail"] = place.detail
            photos.append(try decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)))
        }
    }

    /// 서울시청, 부산역, 제주국제공항, 불국사, 에펠탑.
    private static let copyPlaces: [(lat: Double, lng: Double, name: String, detail: String)] = [
        (37.5663, 126.9779, "태평로1가", "태평로1가 · 서울"),
        (35.1151, 129.0422, "초량동", "초량동 · 부산"),
        (33.5104, 126.4914, "용담동", "용담2동 · 제주"),
        (35.7900, 129.3320, "진현동", "진현동 · 경상북도"),
        (48.8584, 2.2945, "파리", "7구 · 파리"),
    ]
}

