import Observation
import SwiftUI

/// 서버 저장소만 있는 것. 목데이터 저장소는 서버에 닿지 못하는 일도, 보내지 못한 변경도 없어 따르지 않는다.
protocol ServerConnection: Sendable {
    func state() async -> ServerState
    /// 서버에서 목록을 다시 받는다. 닿지 못하면 던진다. 당겨서 새로 고칠 때도 쓴다.
    func reconnect() async throws
    /// 앱이 앞에 왔거나 뒤로 갔다. 앞에 있는 동안만 뒤에서 목록을 다시 받는다(`HTTPLibrarySync.setActive`).
    func setActive(_ active: Bool) async
    /// 화면을 모두 새로 읽게 했으니 막아 둔 쓰기를 연다(`HTTPLibrarySync.acknowledgeReread`).
    func acknowledgeReread() async
    /// 로그아웃하거나 로그인이 풀려 화면을 버렸다. 받아 둔 목록을 메모리에서 버린다(`HTTPLibrarySync.endSession`).
    func endSession() async
    func dropApplied() async throws
    func resend(_ changeId: PhotoChange.ID) async throws
    func discard(_ changeId: PhotoChange.ID) async throws -> DiscardedChange?
    func keep(_ discarded: DiscardedChange) async throws
    func setAsideUnreadable(fileName: String) async throws
    func setAsideBrokenServerMarker() async throws
}

struct ServerState: Equatable, Sendable {
    /// 서버에 닿지 못해 폰에 받아 둔 목록을 보이는 중이다.
    var isShowingSaved = false
    /// 서버에 닿았는데 목록 요청을 거절했다. 연결을 확인하라고 하면 틀린 안내다.
    var isRefused = false
    /// 폰에 받아 둔 값을 본 사이 서버의 값이 바뀌어, 화면을 새로 읽기 전에는 쓰기를 보내지 않는다.
    var mustReread = false
    /// 켠 뒤 폰에 받아 둔 목록을 먼저 보였는데 서버의 값이 달랐다. 알리지 않고 바로 화면을 모두 다시 읽는다.
    var rereadsQuietly = false
    var unsent: [PendingChange] = []
    /// 읽지 못한 변경 파일. 이것이 있으면 어떤 쓰기도 보내지 않는다.
    var unreadableFile: String?
    /// 남은 변경이 어느 서버의 것인지 확인하지 못했다. 이것이 있으면 어떤 쓰기도 보내지 않는다.
    var isServerUnconfirmed = false
    /// 적어 둔 서버 주소의 글자가 깨졌다. 치울 때 함께 옆에 둘 남은 변경 수다. 이것이 있으면 어떤 쓰기도 보내지 않는다.
    var brokenServerMarker: Int?
    /// 뒤에서 목록을 다시 받은 수. 늘면 떠 있는 화면이 받아 둔 값을 다시 읽는다.
    var backgroundSyncs = 0

    /// 쓰기를 모두 막는 상태. 아래 알림과 시트가 따로 보여준다.
    var isBlocked: Bool { unreadableFile != nil || isServerUnconfirmed || brokenServerMarker != nil }
}

/// 화면 아래 알림과 보내지 못한 변경 시트가 같이 보는 상태. 저장소가 상태가 바뀌었다고 알리면(`ServerConnectionNotice`) 다시 묻는다.
@MainActor @Observable
final class ServerStatusModel {
    let connection: any ServerConnection
    private(set) var state = ServerState()
    /// 늘면 떠 있는 화면이 모두 다시 읽는다(`loads(_:)`). 다시 연결했거나, 다른 읽기가 서버에 닿아 저절로 돌아왔거나, 새로 읽기로 했을 때 늘린다.
    private(set) var reloads = 0
    private(set) var isReconnecting = false
    /// 다시 연결하지 못했다. 다음에 상태가 바뀌거나 다시 누르면 지운다.
    private(set) var reconnectFailed = false

    init(connection: any ServerConnection) {
        self.connection = connection
    }

    func refresh() async {
        var next = await connection.state()
        // 켠 직후라 사용자가 옛 값을 보고 한 일이 거의 없다. 알림 없이 "새로 불러오기"를 누른 것처럼 한다.
        // 그사이 보낸 쓰기는 `confirmCurrent`가 이미 막았다.
        let rereadsQuietly = next.mustReread && next.rereadsQuietly
        if rereadsQuietly {
            await connection.acknowledgeReread()
            next.mustReread = false
            next.rereadsQuietly = false
        }
        // 앱으로 돌아올 때 같은 다른 읽기가 서버에 닿으면 "다시 연결" 없이 알림이 사라진다.
        // 이때도 화면을 다시 읽게 해야 닿지 못하는 동안 비워 둔 썸네일 칸이 채워진다. 다시 연결은 스스로 늘린다.
        let recovered = state.isShowingSaved && !next.isShowingSaved && !isReconnecting
        // 뒤에서 받은 값은 화면이 다시 읽어야 보인다. 받아 둔 값을 읽을 뿐이라 서버에 다시 묻지 않는다.
        let synced = next.backgroundSyncs != state.backgroundSyncs
        state = next
        if recovered || synced || rereadsQuietly { reloads += 1 }
    }

    /// 화면이 떠 있는 동안 상태가 바뀔 때마다 다시 묻는다.
    /// 처음 묻기 전에 듣기 시작한다. 앱을 켜자마자 받아 둔 목록을 꺼내며 알리면, 묻는 사이에 온 알림을 놓쳐 알림이 뜨지 않는다.
    func observe() async {
        let (changes, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = NotificationCenter.default.addObserver(
            forName: ServerConnectionNotice.name, object: nil, queue: nil
        ) { _ in continuation.yield() }
        defer { NotificationCenter.default.removeObserver(observer) }
        await refresh()
        for await _ in changes { await refresh() }
    }

    func reconnect() async {
        guard !isReconnecting else { return }
        isReconnecting = true
        reconnectFailed = false
        defer { isReconnecting = false }
        do {
            try await connection.reconnect()
            reloads += 1
        } catch {
            reconnectFailed = true
        }
        await refresh()
    }

    func reread() async {
        await connection.acknowledgeReread()
        reloads += 1
        await refresh()
    }

    /// 다시 보낸 변경이 저장됐으면 그 값을 보이게 화면을 다시 읽는다.
    func didResend() { reloads += 1 }

    /// 당겨서 새로 고침. 받아 둔 목록이 언제 받은 것이든 서버에서 다시 받고 떠 있는 화면을 모두 다시 읽는다.
    /// 닿지 못하면 화면은 그대로 두고 아래 알림이 알린다.
    func pullToRefresh() async {
        if (try? await connection.reconnect()) != nil { reloads += 1 }
        await refresh()
    }
}

/// 서버와의 상태를 탭 막대 위에 알린다. 시트에 가려지므로 시트의 오류 문구가 "닫고 아래 알림에서"라고 안내한다.
struct ServerNotices: View {
    let model: ServerStatusModel
    @State private var isShowingUnsent = false

    var body: some View {
        VStack(spacing: 0) {
            if model.state.mustReread {
                SaveNotice(message: Self.rereadMessage, buttonTitle: "새로 불러오기") {
                    Task { await model.reread() }
                }
            }
            if model.state.isBlocked || !model.state.unsent.isEmpty {
                SaveNotice(message: Self.unsentMessage(model.state), buttonTitle: "보기") { isShowingUnsent = true }
            }
            if model.state.isShowingSaved {
                SaveNotice(
                    message: Self.savedMessage(model.state, reconnectFailed: model.reconnectFailed),
                    buttonTitle: model.isReconnecting ? "연결하는 중" : "다시 연결"
                ) {
                    Task { await model.reconnect() }
                }
                .disabled(model.isReconnecting)
            }
        }
        .task { await model.observe() }
        .sheet(isPresented: $isShowingUnsent) { PendingChangesSheet(model: model) }
    }

    static let rereadMessage = "그사이 서버의 값이 바뀌었어요. 새로 불러온 뒤에 바꿀 수 있어요"
    static let offlineMessage = "서버에 닿지 못해 폰에 받아 둔 목록을 보여 줘요. 연결되면 바꿀 수 있어요"
    static let stillOfflineMessage = "아직 서버에 닿지 못했어요. 연결을 확인하고 다시 눌러 주세요"
    static let refusedMessage = "서버가 목록 요청을 받지 않아 폰에 받아 둔 목록을 보여 줘요. 잠시 뒤에 다시 연결해 주세요"
    static let stillRefusedMessage = "서버가 아직 요청을 받지 않아요. 잠시 뒤에 다시 눌러 주세요"

    static func savedMessage(_ state: ServerState, reconnectFailed: Bool) -> String {
        switch (state.isRefused, reconnectFailed) {
        case (true, false): refusedMessage
        case (true, true): stillRefusedMessage
        case (false, false): offlineMessage
        case (false, true): stillOfflineMessage
        }
    }

    static func unsentMessage(_ state: ServerState) -> String {
        if state.isServerUnconfirmed || state.brokenServerMarker != nil {
            return "남은 변경이 어느 서버의 것인지 확인하지 못해 저장을 멈췄어요"
        }
        if state.unreadableFile != nil { return "읽지 못한 변경 파일이 있어 저장을 멈췄어요" }
        return "보내지 못한 변경 \(state.unsent.count.countText)개가 있어요"
    }
}

extension View {
    /// 앱이 앞에 있는 동안 뒤에서 목록을 다시 받게 하고, 아래 화면에 당겨서 새로 고침을 건넨다. 목데이터 저장소면 아무것도 하지 않는다.
    func syncsLibrary(_ server: ServerStatusModel?) -> some View {
        modifier(LibrarySyncModifier(server: server))
    }
}

private struct LibrarySyncModifier: ViewModifier {
    let server: ServerStatusModel?
    @Environment(\.scenePhase) private var scenePhase

    private var pull: (@MainActor @Sendable () async -> Void)? {
        guard let server else { return nil }
        return { @MainActor in await server.pullToRefresh() }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.pullToRefresh, pull)
            // 앱을 자주 오가도 앞의 받기에서 30분이 지나지 않았으면 받지 않는다(`HTTPLibrarySync.syncInterval`).
            .onChange(of: scenePhase, initial: true) { _, phase in
                guard let server else { return }
                Task { await server.connection.setActive(phase == .active) }
            }
    }
}

extension EnvironmentValues {
    /// `ServerStatusModel.reloads`. 늘면 `loads(_:)`를 단 화면이 다시 읽는다.
    @Entry var serverReloads = 0
    /// `ServerStatusModel.pullToRefresh`. 목데이터 저장소는 받을 서버가 없어 nil이다.
    @Entry var pullToRefresh: (@MainActor @Sendable () async -> Void)?
}
