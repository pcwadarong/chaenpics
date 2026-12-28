import Foundation

/// 블로그 글 주소를 붙이거나 바꾸거나 뺀 답. `blogUrl`은 서버가 다듬어 저장한 주소이고, 뺐으면 nil이다.
struct FolderBlogChange: Identifiable, Hashable, Sendable {
    let id: PhotoChange.ID
    let folderId: Folder.ID
    let blogUrl: String?
}

/// 시트에 적은 블로그 글 주소. 서버의 `blog_url_invalid`와 같은 규칙으로 보내기 전에 막는다(api/README "여행 폴더의 블로그 글 주소").
struct FolderBlogAddress: Equatable {
    /// 서버가 받는 길이. 서버처럼 UTF-16으로, 적은 그대로와 한글과 기호를 %로 바꾼 주소를 둘 다 센다.
    static let maxLength = 2_000

    enum Problem: Equatable {
        case tooLong
        case hasSpace
        /// http나 https가 아닌 주소. `ftp://`, `mailto:` 같은 것.
        case notWeb
        /// 아이디나 비밀번호가 든 주소. 보이는 것과 다른 곳을 연다.
        case hasAccount
        case malformed
    }

    /// 보낼 주소. 앞뒤 공백을 빼고, `https://`를 빼고 적었으면 붙인다.
    let text: String

    init(_ typed: String) {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        text = trimmed.isEmpty || Self.hasScheme(trimmed) ? trimmed : "https://" + trimmed
    }

    var isEmpty: Bool { text.isEmpty }

    var problem: Problem? {
        if text.utf16.count > Self.maxLength { return .tooLong }
        // URL은 가운데 줄바꿈과 탭을 조용히 빼서, 붙여 넣다 섞인 글자가 다른 주소로 저장된다.
        if text.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) {
            return .hasSpace
        }
        guard let url = URL(string: text) else { return .malformed }
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return .notWeb }
        if url.user() != nil || url.password() != nil { return .hasAccount }
        guard url.isWebAddress else { return .malformed }
        // 한글 한 글자가 %로 9자가 된다. 서버도 저장할 모양(%로 바꾼 주소)으로 한 번 더 잰다.
        return url.absoluteString.utf16.count > Self.maxLength ? .tooLong : nil
    }

    /// "naver.com:8080/x"처럼 쌍점 뒤가 숫자면 포트라 주소의 앞머리(`https:`)로 보지 않는다.
    private static func hasScheme(_ text: String) -> Bool {
        guard let match = text.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) else { return false }
        return text[match.range.upperBound...].first?.isNumber != true
    }
}

extension FolderBlogAddress.Problem {
    var message: String {
        switch self {
        // 센 길이는 %로 바꾼 주소라 화면에 보이는 글자 수와 달라 숫자를 쓰지 않는다.
        case .tooLong: "주소가 너무 길어요"
        case .hasSpace: "띄어쓰기나 줄바꿈 없이 주소만 넣어 주세요"
        case .notWeb: "http나 https로 시작하는 주소만 넣을 수 있어요"
        case .hasAccount: "아이디나 비밀번호가 든 주소는 넣을 수 없어요"
        case .malformed: "주소를 읽지 못했어요. 글 주소를 그대로 붙여 넣어 주세요"
        }
    }
}

extension FolderTree {
    /// 맨 위 `여행` 바로 아래 폴더. 블로그 글을 붙일 수 있는 폴더다(서버의 `folder_not_trip`과 같은 기준).
    func isTrip(_ folder: Folder) -> Bool {
        guard let travel = topFolder(named: "여행") else { return false }
        return folder.parentId == travel.id
    }
}
