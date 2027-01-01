import AuthenticationServices
import SwiftUI

/// 로그인해야 쓰는 서버에 붙은 빌드에서 앱 화면을 감싼다. 로그아웃돼 있으면 로그인 화면만 보인다.
/// 로그인하면 `content`를 새로 만들어서, 로그아웃 전 화면의 상태를 이어 받지 않는다.
struct LoginGate<Content: View>: View {
    let model: LoginModel
    @ViewBuilder let content: () -> Content
    @State private var session = SessionEnding()

    var body: some View {
        // Group이면 `.task`가 갈래마다 붙어 화면이 바뀔 때 끝나고, 끝나면 세션의 알림 흐름도 닫혀 다음 401을 놓친다.
        // ZStack 하나에 붙여 게이트가 떠 있는 동안 한 번만 돈다.
        ZStack {
            if model.isSignedIn {
                content()
                    .environment(\.signOut) { Task { await model.signOut() } }
                    .environment(\.sessionEnding, session)
            } else {
                LoginScreen(model: model)
            }
        }
        // 로그아웃하거나 401로 로그인이 풀려 안의 화면을 버리는 곳은 여기 하나다.
        .onChange(of: model.isSignedIn) { _, isSignedIn in
            if !isSignedIn { session.end() }
        }
        .task { await model.watch() }
    }
}

/// 로그인 하나가 끝날 때 할 일. 안의 화면(`RootView`)이 등록하고 `LoginGate`가 로그인이 끝날 때 부른다.
/// 화면의 `onDisappear`는 로그인이 끝날 때만 불린다는 약속이 없다. 위에 화면이 덮일 때 불리면 그 뒤 옮기기가 알림 없이 버려진다.
@MainActor
final class SessionEnding {
    private var works: [ObjectIdentifier: @MainActor () -> Void] = [:]

    /// 같은 주인이 다시 등록하면 앞의 것을 바꾼다. 화면은 나타날 때마다 등록해도 된다.
    func onEnd(of owner: AnyObject, _ work: @escaping @MainActor () -> Void) { works[ObjectIdentifier(owner)] = work }

    func end() {
        let ending = works
        works = [:]
        for work in ending.values { work() }
    }
}

extension EnvironmentValues {
    /// 로그인해야 쓰는 빌드에서만 있다. 설정 탭이 로그아웃 줄을 보일지 정한다.
    @Entry var signOut: (@MainActor () -> Void)?
    /// 로그인해야 쓰는 빌드에서만 있다. Local 빌드와 목데이터는 로그인이 끝나지 않는다.
    @Entry var sessionEnding: SessionEnding?
}

/// 시안 Login.dc.html. 가운데 앱 이름, 아래에 안내 한 칸과 Apple 버튼.
struct LoginScreen: View {
    let model: LoginModel
    /// 애플 로그인 버튼은 색을 고를 수 없고 흰색과 검정 중 하나다. 어두운 바탕에서는 흰색을 쓴다(애플 HIG).
    @Environment(\.colorScheme) private var colorScheme

    /// 안내 칸의 높이(시안 64pt)와 버튼과의 간격(12pt). 안내가 없어도 자리를 비워 둬서 버튼이 움직이지 않는다.
    static let noticeHeight: CGFloat = 64
    static let noticeGap: CGFloat = 12
    static let buttonHeight: CGFloat = 50
    static let margin: CGFloat = 24

    var body: some View {
        VStack(spacing: 0) {
            Text("Chaenpics")
                .font(.custom(Theme.FontName.title, size: 40, relativeTo: .largeTitle))
                .foregroundStyle(Theme.Colors.ink)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            // 큰 글자에서 안내가 길어지면 위로 자란다. 버튼은 그대로다.
            ZStack(alignment: .bottom) {
                Color.clear
                if let notice = model.notice { LoginNoticeBox(notice: notice).id(notice) }
            }
            .frame(minHeight: Self.noticeHeight)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, Self.noticeGap)
            appleButton
        }
        .padding(.horizontal, Self.margin)
        .padding(.bottom, Self.margin)
        .background(Theme.Colors.paper)
    }

    private var isDark: Bool { colorScheme == .dark }

    private var appleButton: some View {
        SignInWithAppleButton(.signIn) { request in
            // 이름과 메일은 받지 않는다. 그래야 identity token에도 메일이 없다(docs/APPLE.md 8번).
            request.requestedScopes = []
            request.nonce = model.startSignIn()
        } onCompletion: { result in
            Task { await model.finish(AppleSignInOutcome(result)) }
        }
        .signInWithAppleButtonStyle(isDark ? .white : .black)
        // 버튼 모양은 처음 만들 때만 정해져, 테마가 바뀌면 새로 만든다.
        .id(isDark)
        .frame(height: Self.buttonHeight)
        // 시스템 버튼은 모서리 반경을 바꿀 수 없다. 둥근 모서리 밖의 빈 곳을 같은 색으로 채워 각진 모서리로 보이게 한다.
        .background(isDark ? Color.white : Color.black)
        .disabled(model.isSigningIn)
        .overlay {
            if model.isSigningIn { ProgressView().tint(isDark ? .black : .white) }
        }
    }
}

/// 버튼 위의 안내 한 칸. 흰 박스에 굵은 결과와 pencil 이유.
struct LoginNoticeBox: View {
    let notice: LoginModel.Notice

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(notice.title)
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
            Text(notice.detail)
                .font(.caption)
                .foregroundStyle(Theme.Colors.pencil)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, minHeight: LoginScreen.noticeHeight - 24, alignment: .topLeading)
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .card()
        .accessibilityElement(children: .combine)
        .onAppear { AccessibilityNotification.Announcement("\(notice.title). \(notice.detail)").post() }
    }
}

extension AppleSignInOutcome {
    init(_ result: Result<ASAuthorization, any Error>) {
        switch result {
        case .success(let authorization):
            let token = (authorization.credential as? ASAuthorizationAppleIDCredential)?.identityToken
                .flatMap { String(data: $0, encoding: .utf8) }
            self = token.map(Self.identityToken) ?? .failed
        case .failure(let error as ASAuthorizationError) where error.code == .canceled:
            self = .canceled
        case .failure:
            self = .failed
        }
    }
}
