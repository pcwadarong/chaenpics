import Foundation

/// `GET /copy-groups`의 답. 찍은 날이 달라진 똑같은 사진(사본)의 짝이다. 정리 탭이 짝을 이어 묶음으로 보인다(`CleanupContents`).
/// 서버가 준 묶음을 그대로 쓰지 않고 짝으로 펼쳐 둔다. 휴지통으로 보내거나 다시 추천 안 함으로 한 짝을 빼고 앱이 다시 이어야
/// 다시 읽기 전에도 묶음과 장 수가 맞는다.
struct CopyGroups: Sendable, Equatable {
    var pairs: [CopyPair]
    /// 짝이 많아 서버가 앞의 것만 이었다(`MAX_LISTED_PAIRS`). 정리하면 나머지가 나온다.
    var truncated: Bool

    /// 읽을 짝의 가장 옛 방법 번호. 찾는 방법을 바꾸면 새 번호로 모두 다시 올린 뒤에 올린다(api/README "사본 짝").
    static let minMethod = 1
}

extension CopyPair {
    /// 다시 추천 안 함의 이름(`dismissed_suggestions.target_id`). 작은 id가 앞이고 빈칸으로 잇는다. 서버의 `target_id`와 같다.
    var targetId: String { "\(photoA) \(photoB)" }

    /// 이름에서 두 사진 id를 읽는다. 모양이 다르면 nil이다.
    static func photoIds(in targetId: String) -> (Photo.ID, Photo.ID)? {
        let ids = targetId.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard ids.count == 2, !ids[0].isEmpty, ids[0] < ids[1] else { return nil }
        return (ids[0], ids[1])
    }
}

/// 목데이터(`library.json`의 `copy_pairs`)와 서버 답의 짝 한 줄.
extension CopyPair: Decodable {
    private enum CodingKeys: String, CodingKey { case photoA, photoB, distance, method }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            try container.decode(Photo.ID.self, forKey: .photoA), try container.decode(Photo.ID.self, forKey: .photoB),
            distance: try container.decode(Double.self, forKey: .distance), method: try container.decode(Int.self, forKey: .method)
        )
    }
}
