import Foundation

/// `links` 한 줄. SwiftUI의 `Link`와 이름이 겹치지 않게 했다.
struct PhotoLink: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let photoId: String
    let url: URL
    let label: String?
    /// stockroll처럼 알아볼 수 있는 내 앱일 때만 채운다.
    let app: String?
}
