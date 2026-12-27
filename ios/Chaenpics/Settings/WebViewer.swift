import Foundation

/// 이 빌드의 웹 뷰어 주소. 빌드 설정(`project.yml`의 `CHAENPICS_WEB_ENVIRONMENT`)이 Info.plist에 넣은 환경 이름으로 고른다.
/// 환경 이름만 설정에 두고 주소는 여기 한 곳에 둔 이유: 짝이 어긋나면(staging 빌드에 prod 주소) 단위 시험으로 막을 수 있어서다.
/// prod 웹 주소는 `AGENTS.md` 0번 1항 예외 기록이 이름을 든 공개 값이고, staging 웹 주소는 `docs/STAGING.md` 9번이 공개 값이라고 적은 것이다. api 주소는 여기에 두지 않는다.
enum WebViewer {
    static let environmentKey = "ChaenpicsWebEnvironment"

    static let staging = URL(string: "https://chaenpics-web-staging.pages.dev")!
    static let prod = URL(string: "https://chaenpics-web-prod.pages.dev")!

    /// 목데이터와 Local 빌드는 환경 이름이 비어 있어 nil이다. 그 빌드에는 열 웹이 없어 설정 줄을 숨긴다.
    static func url(info: [String: Any]) -> URL? {
        switch info[environmentKey] as? String {
        case "staging": staging
        case "prod": prod
        default: nil
        }
    }

    /// 이 빌드의 주소.
    static let current: URL? = url(info: Bundle.main.infoDictionary ?? [:])
}
