import Foundation

/// 사진 한 장을 여는 주소. `chaenpics://photo/<사진 id>`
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

    static func url(photoId: String) -> URL? {
        guard isPhotoId(photoId) else { return nil }
        return URL(string: "\(scheme)://\(host)/\(photoId)")
    }

    /// 사진 주소가 아니거나 id 모양이 맞지 않으면 nil이다. 쿼리, 조각, 계정, 포트, 하위 경로가 붙어도 nil이다.
    static func photoId(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == scheme,
              components.host == host,
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil
        else { return nil }
        // 퍼센트 인코딩을 풀지 않은 경로라 `%2F` 같은 글자는 아래 모양 검사에서 걸러진다.
        let path = components.percentEncodedPath
        guard path.hasPrefix("/") else { return nil }
        let id = String(path.dropFirst())
        return isPhotoId(id) ? id : nil
    }
}
