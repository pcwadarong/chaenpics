#if LOCAL
import Foundation

/// 로컬 서버용 가짜 로그인. 로컬 서버는 로그인을 보지 않고 localhost로 온 요청만 받는다(api/README 첫 문단).
/// Local 설정 빌드에만 들어간다. 다른 빌드에 들어가면 `scripts/check-local-only.sh`가 빌드를 멈춘다.
/// 헤더를 붙이는 까닭은 #18의 진짜 로그인과 같은 길(요청마다 넣고, R2로 넘어갈 때 빠지는지)을 로컬에서 먼저 지나게 하려는 것이다.
struct LocalLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer local", forHTTPHeaderField: "Authorization")
    }
}
#endif
