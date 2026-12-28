import Foundation
@testable import Chaenpics

/// 가짜 서버의 `GET /sync`. 토큰을 줄 때의 목록을 남겨 두고, 그 토큰으로 물으면 지금 목록과 견줘 바뀐 것을 준다.
/// 서버의 기록표 대신 두 시점의 목록을 견준다. 답의 모양과 넣는 규칙은 서버와 같다(docs/CACHING.md 5-2).
struct FakeSync {
    private var snapshots: [String: SeedServer] = [:]
    private var issued = 0
    /// `full_required`로 답할 이유. nil이면 바뀐 것을 준다.
    var fullRequired: String?

    /// `since` 없이 부르면 지금의 토큰을, 있으면 그 뒤에 바뀐 것을 준다. 모르는 토큰은 서버처럼 400 `invalid_token`이다.
    mutating func reply(_ request: URLRequest, seed: SeedServer) -> FakeServer.Reply {
        let since = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "since" }?.value
        issued += 1
        let token = "t\(issued)"
        snapshots[token] = seed
        guard let since else { return .json(200, #"{"token":"\#(token)"}"#) }
        guard let old = snapshots[since] else { return .json(400, #"{"error":"invalid_token"}"#) }
        if let fullRequired { return .json(200, #"{"full_required":"\#(fullRequired)","token":"\#(token)"}"#) }
        return .json(200, Self.changes(from: old, to: seed, token: token))
    }

    /// `POST /faces/embeddings`. 지금 목록의 벡터를 준다.
    static func embeddings(_ request: URLRequest, seed: SeedServer) -> FakeServer.Reply {
        let ids = request.json["ids"] as? [String] ?? []
        let faces = Dictionary(seed.library.faces.map { ($0.id, $0) }) { first, _ in first }
        let items: [[String: Any]] = ids.compactMap { id in
            faces[id].map { ["id": id, "embedding": $0.embedding ?? NSNull()] }
        }
        let missing = ids.filter { faces[$0] == nil }
        return .json(200, Self.text(["items": items, "missing": missing]))
    }

    private static func changes(from old: SeedServer, to new: SeedServer, token: String) -> String {
        let oldPhotos = old.allPhotos, newPhotos = new.allPhotos
        let changed = newPhotos.filter { photo in oldPhotos.first { $0.id == photo.id } != photo }
        let removed = oldPhotos.map(\.id).filter { id in !newPhotos.contains { $0.id == id } }
        var touched = Set(changed.map(\.id)).union(removed)
        // 딸린 것만 바뀐 사진도 사진째 준다. 서버는 그 사진의 `updated_at`을 올린다.
        func touch<Item: Equatable>(_ old: [Item], _ new: [Item], _ photoId: (Item) -> Photo.ID?) {
            for item in old + new where old.contains(item) != new.contains(item) {
                if let id = photoId(item) { touched.insert(id) }
            }
        }
        touch(old.library.photoTags, new.library.photoTags, \.photoId)
        touch(old.library.links, new.library.links, \.photoId)
        touch(old.library.memos, new.library.memos) { if case .photo(let id) = $0.owner { id } else { nil } }
        let dayMemos = { (seed: SeedServer) in seed.library.memos.filter { if case .day = $0.owner { true } else { false } } }
        let days = Set((dayMemos(old) + dayMemos(new)).filter { !dayMemos(old).contains($0) || !dayMemos(new).contains($0) }.map(\.targetId))
        let photos = newPhotos.filter { touched.contains($0.id) }
        let faces = new.library.faces.filter { face in old.library.faces.first { $0.id == face.id } != face }
        var body: [String: Any] = [
            "token": token,
            "photos": json(photos),
            "removed_photo_ids": removed,
            "days": days.sorted(),
            "photo_tags": json(new.library.photoTags.filter { touched.contains($0.photoId) }),
            "memos": json(new.library.memos.filter {
                switch $0.owner {
                case .photo(let id): touched.contains(id)
                case .day(let day): days.contains(day)
                }
            }),
            "links": json(new.library.links.filter { touched.contains($0.photoId) }),
            "faces": faces.map { face -> [String: Any] in
                [
                    "id": face.id, "photo_id": face.photoId, "tag_id": face.tagId ?? NSNull(),
                    "bbox": face.bbox.map { json($0) } ?? NSNull(), "has_embedding": !(face.embedding ?? []).isEmpty,
                ]
            },
            "similar": NSNull(), "tags": NSNull(), "folders": NSNull(), "dismissed_suggestions": NSNull(),
        ]
        if old.library.similarGroups != new.library.similarGroups || old.library.similarMembers != new.library.similarMembers {
            body["similar"] = [
                "full": true, "group_ids": [String](), "photo_ids": [String](),
                "groups": json(new.library.similarGroups), "members": json(new.library.similarMembers),
            ]
        }
        if old.library.tags != new.library.tags { body["tags"] = json(new.library.tags) }
        if old.library.folders != new.library.folders { body["folders"] = json(new.library.folders) }
        return text(body)
    }

    private static func json(_ value: some Encodable) -> Any {
        try! JSONSerialization.jsonObject(with: APIClient.encoder.encode(value), options: .fragmentsAllowed)
    }

    private static func text(_ value: Any) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }
}

extension SeedServer {
    /// 휴지통의 사진까지. `/sync`는 휴지통의 사진도 `photos`로 준다.
    var allPhotos: [Photo] { library.photos + trashed.map(\.photo) }
}
