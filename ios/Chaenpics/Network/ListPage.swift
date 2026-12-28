import Foundation

/// 서버가 나눠 주는 목록의 한 장(api/README "나눠 받기").
struct ListPage<Item: Decodable>: Decodable {
    let items: [Item]
    /// 값의 모양은 바뀔 수 있어서 앱이 만들거나 저장하지 않고 받은 그대로 다음 요청에 넣는다.
    let nextCursor: String?
    /// 목록이 어느 시점의 것인지. 목록끼리 비교해 같은 시점인지 본다.
    let revision: String
}

/// 끝까지 받은 목록 하나.
struct FullList<Item> {
    let items: [Item]
    let revision: String
}

/// 받는 사이에 목록이 바뀌었다. 받은 것을 버리고 처음부터 다시 받아야 한다.
struct ListChanged: Error, Equatable {}

extension APIClient {
    /// `next_cursor`가 nil이 될 때까지 받는다. 서버의 409 `list_changed`와, 장마다 `revision`이 다른 것을 모두 `ListChanged`로 알린다.
    /// 받은 적 있는 cursor가 다시 오거나 `maxPages`장을 넘으면 `APIError.listNeverEnds`로 멈춘다. 한 장이 1,000개라 기본값은 100만 개다.
    func fetchList<Item: Decodable>(
        _ path: String, as _: Item.Type = Item.self, query: [URLQueryItem] = [], maxPages: Int = 1_000
    ) async throws -> FullList<Item> {
        var items: [Item] = []
        var cursor: String?
        var revision: String?
        var seen: Set<String> = []
        var pages = 0
        repeat {
            if pages == maxPages { throw APIError.listNeverEnds }
            pages += 1
            let page: ListPage<Item>
            do {
                page = try await send(.get, path, query: query + (cursor.map { [URLQueryItem(name: "cursor", value: $0)] } ?? []))
            } catch APIError.server(status: 409, code: "list_changed") {
                throw ListChanged()
            }
            if let revision, revision != page.revision { throw ListChanged() }
            revision = page.revision
            items += page.items
            cursor = page.nextCursor
            if let cursor, !seen.insert(cursor).inserted { throw APIError.listNeverEnds }
        } while cursor != nil
        return FullList(items: items, revision: revision!)
    }
}
