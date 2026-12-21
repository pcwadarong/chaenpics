import Foundation

/// 앱이 어느 저장소를 쓰는지. 빌드 설정(`project.yml`의 `CHAENPICS_REPOSITORY`, `CHAENPICS_API_BASE_URL`)이
/// Info.plist에 들어간 값으로 정한다. 주소를 코드에 적지 않아야 다른 환경의 주소가 레포에 남지 않는다.
enum AppBackend: Equatable {
    case mock
    case http(baseURL: URL)

    enum ConfigurationError: Error, Equatable {
        case unknownRepository(String)
        case invalidBaseURL(String)
    }

    static let repositoryKey = "ChaenpicsRepository"
    static let baseURLKey = "ChaenpicsAPIBaseURL"

    /// 값이 없으면 지금까지처럼 목데이터를 쓴다.
    init(info: [String: Any]) throws {
        switch info[Self.repositoryKey] as? String ?? "mock" {
        case "mock":
            self = .mock
        case "http":
            let text = info[Self.baseURLKey] as? String ?? ""
            guard let url = URL(string: text), url.scheme == "http" || url.scheme == "https", url.host() != nil else {
                throw ConfigurationError.invalidBaseURL(text)
            }
            self = .http(baseURL: url)
        case let other:
            throw ConfigurationError.unknownRepository(other)
        }
    }
}
