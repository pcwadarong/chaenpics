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
    let similarGroups: [SimilarGroup]
    let similarMembers: [SimilarMember]

    static func load() throws -> MockLibrary {
        guard let url = Bundle.main.url(forResource: "library", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(MockLibrary.self, from: Data(contentsOf: url))
    }
}
