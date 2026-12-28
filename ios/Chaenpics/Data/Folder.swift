import Foundation

struct Folder: Identifiable, Hashable, Sendable, Codable {
    let id: String
    /// 맨 위 폴더는 nil.
    let parentId: String?
    let name: String
    let sortOrder: Int
    let coverPhotoId: String?
    let offlinePinned: Bool
    /// 만들거나, 이름을 바꾸거나, 사진이 들어오고 나간 마지막 시각. 하위 폴더의 변화는 들어 있지 않다.
    var updatedAt: Date
    /// 여행 폴더에 붙인 블로그 글 주소. 여행 밖으로 나간 폴더에도 남아 있을 수 있다(api/README "여행 폴더의 블로그 글 주소").
    var blogUrl: String? = nil
}

extension Folder {
    /// 이름만 바꾼 값. 서버에 쓰기 전에 화면에 먼저 보일 때 쓴다.
    func renamed(to name: String) -> Folder {
        Folder(
            id: id, parentId: parentId, name: name, sortOrder: sortOrder, coverPhotoId: coverPhotoId,
            offlinePinned: offlinePinned, updatedAt: updatedAt, blogUrl: blogUrl
        )
    }

    /// 블로그 글 주소만 바꾼 값. 서버에 쓰기 전에 화면에 먼저 보일 때 쓴다.
    func linkingBlog(_ url: String?) -> Folder {
        var folder = self
        folder.blogUrl = url
        return folder
    }

    /// 누르면 여는 블로그 글. 앱이 여는 것은 http와 https뿐이라, 그 밖의 주소는 남아 있어도 열지 않는다.
    var blogLink: URL? {
        blogUrl.flatMap(URL.init(string:)).flatMap { $0.isWebAddress ? $0 : nil }
    }

    /// 저장하고 비교할 때 쓰는 이름. 맥에서 온 한글은 자모가 풀려 있어 완성형으로 맞춘다.
    static func normalizedName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }
}
