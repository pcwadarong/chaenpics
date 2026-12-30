import Foundation

/// 사진 한 장을 여는 주소. `chaenpics://photo/<사진 id>?from=<고른 곳>`
/// `from`은 위젯이 사진을 고른 곳(`WidgetSource.key`)이고, 앱은 그 목록 안에서 사진을 연다. `from`이 없는 옛 주소도 읽는다.
/// 위젯이 만들고 앱이 읽는다. 앱 밖에서 누구나 이 주소로 앱을 열 수 있어서, 읽을 때는 모양을 엄격하게 본다.
enum PhotoDeepLink {
    static let scheme = "chaenpics"
    static let host = "photo"

    /// 서버 id(UUID 36자)와 목데이터 id("photo-01")가 모두 들어가는 모양. 영문, 숫자, `-`, `_`로 된 64자 이하다.
    /// 그 밖의 글자는 저장소에 묻지 않는다.
    static func isPhotoId(_ id: some StringProtocol) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): true
            default: false
            }
        }
    }

    static let sourceQuery = "from"

    /// 읽은 주소. `source`가 nil이면 고른 곳이 없는 옛 주소다.
    struct Link: Equatable {
        let photoId: String
        var source: WidgetSource?
    }

    static func url(photoId: String, source: WidgetSource? = nil) -> URL? {
        guard isPhotoId(photoId), source.map(isSource) != false else { return nil }
        let query = source.map { "?\(sourceQuery)=\($0.key)" } ?? ""
        return URL(string: "\(scheme)://\(host)/\(photoId)\(query)")
    }

    /// 사진 주소가 아니거나 id 모양이 맞지 않으면 nil이다. 조각, 계정, 포트, 하위 경로가 붙거나
    /// `from` 하나가 아닌 쿼리가 붙거나 `from`을 읽지 못해도 nil이다. 모르는 글을 받아 엉뚱한 목록을 열지 않는다.
    static func link(from url: URL) -> Link? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == host,
              components.user == nil, components.password == nil, components.port == nil,
              components.fragment == nil
        else { return nil }
        // 퍼센트 인코딩을 풀지 않은 경로라 `%2F` 같은 글자는 아래 모양 검사에서 걸러진다.
        let path = components.percentEncodedPath
        guard path.hasPrefix("/") else { return nil }
        let id = String(path.dropFirst())
        guard isPhotoId(id) else { return nil }
        guard let query = components.percentEncodedQuery else { return Link(photoId: id) }
        let prefix = "\(sourceQuery)="
        guard query.hasPrefix(prefix), let source = WidgetSource(key: String(query.dropFirst(prefix.count))), isSource(source)
        else { return nil }
        return Link(photoId: id, source: source)
    }

    static func photoId(from url: URL) -> String? { link(from: url)?.photoId }

    /// 폴더와 태그 id도 사진 id와 같은 모양이어야 한다. 쿼리에 `&`나 `/` 같은 글자가 섞이지 않는다.
    private static func isSource(_ source: WidgetSource) -> Bool {
        switch source {
        case .favorites: true
        case .folder(let id), .tag(let id): isPhotoId(id)
        }
    }
}
