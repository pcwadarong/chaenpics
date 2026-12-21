import Foundation
import Testing
@testable import Chaenpics

struct AppBackendTests {
    @Test func defaultsToMock() throws {
        #expect(try AppBackend(info: [:]) == .mock)
        #expect(try AppBackend(info: [AppBackend.repositoryKey: "mock", AppBackend.baseURLKey: ""]) == .mock)
    }

    @Test func httpNeedsAServerAddress() throws {
        let info = [AppBackend.repositoryKey: "http", AppBackend.baseURLKey: "http://localhost:8787"]
        #expect(try AppBackend(info: info) == .http(baseURL: URL(string: "http://localhost:8787")!))

        for address in ["", "localhost:8787", "ftp://localhost"] {
            #expect(throws: AppBackend.ConfigurationError.invalidBaseURL(address)) {
                try AppBackend(info: [AppBackend.repositoryKey: "http", AppBackend.baseURLKey: address])
            }
        }
    }

    @Test func unknownRepositoryStopsTheApp() {
        #expect(throws: AppBackend.ConfigurationError.unknownRepository("prod")) {
            try AppBackend(info: [AppBackend.repositoryKey: "prod"])
        }
    }

    /// 테스트는 Debug 빌드의 앱 위에서 돈다. Debug는 지금처럼 목데이터를 쓰고 평문 HTTP 예외가 없어야 한다.
    @Test func debugBuildStaysOnMock() throws {
        #expect(try AppBackend(info: Bundle.main.infoDictionary ?? [:]) == .mock)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSAppTransportSecurity") == nil)
        #expect(Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") == nil)
    }
}
