import Foundation
import Testing
@testable import Chaenpics

struct WebViewerTests {
    private func info(_ environment: String) -> [String: Any] { [WebViewer.environmentKey: environment] }

    /// staging 빌드가 prod 웹을 열거나 그 반대가 되면 연습하다 진짜 웹을 건드린다.
    @Test func eachEnvironmentOpensItsOwnWeb() {
        #expect(WebViewer.url(info: info("staging")) == URL(string: "https://chaenpics-web-staging.pages.dev"))
        #expect(WebViewer.url(info: info("prod")) == URL(string: "https://chaenpics-web-prod.pages.dev"))
        #expect(WebViewer.staging != WebViewer.prod)
    }

    @Test func buildsWithoutAWebHideTheRow() {
        #expect(WebViewer.url(info: [:]) == nil)
        #expect(WebViewer.url(info: info("")) == nil)
        #expect(WebViewer.url(info: info("local")) == nil)
        #expect(WebViewer.url(info: info("PROD")) == nil)
    }

    /// 주소는 https 출처만이고 경로와 로그인 값이 붙지 않는다.
    @Test func addressesAreBareHTTPSOrigins() {
        for url in [WebViewer.staging, WebViewer.prod] {
            #expect(url.scheme == "https")
            #expect(url.path().isEmpty)
            #expect(url.query() == nil)
            #expect(url.user() == nil)
            #expect(url.absoluteString.hasSuffix(".pages.dev"))
        }
    }

    /// 테스트는 목데이터 Debug 빌드 위에서 돈다. 여기에는 웹 줄이 없다.
    @Test func debugBuildHasNoWebRow() {
        #expect(WebViewer.current == nil)
    }
}
