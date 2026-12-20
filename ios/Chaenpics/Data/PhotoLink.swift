import Foundation

/// `links` 한 줄. SwiftUI의 `Link`와 이름이 겹치지 않게 했다.
struct PhotoLink: Identifiable, Hashable, Sendable, Codable {
    /// 서버가 받는 길이. 서버처럼 UTF-16으로 센다.
    static let maxAddressLength = 2_048
    static let maxLabelLength = 200

    let id: String
    let photoId: String
    let url: URL
    let label: String?
    /// stockroll처럼 알아볼 수 있는 내 앱일 때만 채운다.
    let app: String?
}

/// 보낼 링크. 서버가 주소를 다듬어 저장하므로 화면에는 응답의 `url`을 쓴다.
struct LinkContent: Hashable, Sendable {
    let address: String
    /// 비우면 nil이다. 빈 글은 서버가 거절한다.
    let label: String?
    let app: String?
}

extension PhotoLink: PhotoAttachment {
    var owner: AttachmentOwner { .photo(photoId) }

    /// 저장된 주소는 다듬은 것이라 보낸 주소와 다를 수 있어 비교하지 않는다.
    func isMade(from content: LinkContent) -> Bool { label == content.label && app == content.app }
}

extension URL {
    /// 서버의 `link_url_invalid`와 같은 규칙이다. 누르면 바로 여는 주소라 웹 주소만 받는다.
    /// `https://bank.example@evil.example`처럼 아이디가 든 주소는 보이는 것과 다른 곳을 연다.
    init?(webAddress: String) {
        guard webAddress.utf16.count <= PhotoLink.maxAddressLength,
              let url = URL(string: webAddress), url.isWebAddress
        else { return nil }
        self = url
    }

    /// 길이는 보지 않는다. 저장된 주소는 서버가 한글을 바꿔 보낼 수 있는 길이보다 길 수 있다.
    var isWebAddress: Bool {
        ["http", "https"].contains(scheme?.lowercased()) && host()?.isEmpty == false && user() == nil && password() == nil
    }

    /// 주소로 알아본 내 앱의 이름. 앱이 정해서 보내고 서버는 짐작하지 않는다.
    /// stockroll의 주소가 아직 정해지지 않아, 목데이터의 `stockroll.example`처럼 주소의 한 마디가 이름과 같으면 내 앱으로 본다.
    var myAppName: String? {
        let names = (host()?.lowercased() ?? "").split(separator: ".").map(String.init)
        return ["stockroll"].first(where: names.contains)
    }
}
