import Network
import SwiftUI

/// 앱이 켜져 있는 동안 장소 이름 채우기를 돌린다. 화면이 사라졌다 다시 나와도 하나만 돈다.
@MainActor
enum PlaceFilling {
    /// 채울 사진이 없어도 이만큼 지나면 다시 본다. 그사이에 올린 사진이 생겼을 수 있다.
    static let recheckInterval: Duration = .seconds(600)

    private static var task: Task<Void, Never>?

    /// 서버 저장소에서만 돈다. 목데이터는 화면 테스트가 정해 둔 값이라, 이름을 채우면 테스트가 네트워크에 따라 달라진다.
    static func start(for repository: any PhotoRepository) {
        guard task == nil, let server = repository as? HTTPPhotoRepository else { return }
        let network = NetworkWatch()
        let filler = PlaceFiller(
            repository: repository, lookup: AppleGeocoder(), misses: .standard, isOnline: { network.isOnline },
            resendUnsent: { try await server.resendUnsentPlaceFills() }
        )
        task = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                _ = await filler.run()
                await network.waitForChange(orAtMost: recheckInterval)
            }
        }
    }
}

extension View {
    /// 이 화면이 처음 나올 때 장소 이름 채우기를 시작한다.
    func fillsPlaceNames(in repository: any PhotoRepository) -> some View {
        onAppear { PlaceFilling.start(for: repository) }
    }
}

/// 네트워크가 있는지와 바뀌었는지. 셀룰러도 있는 것으로 본다. 묻는 것과 쓰는 것 모두 작은 요청이다.
final class NetworkWatch: Sendable {
    private let monitor = NWPathMonitor()
    private let state = Mutex()

    init() {
        let state = state
        monitor.pathUpdateHandler = { path in state.update(isOnline: path.status == .satisfied) }
        monitor.start(queue: DispatchQueue(label: "NetworkWatch"))
    }

    deinit { monitor.cancel() }

    var isOnline: Bool { state.isOnline }

    /// 네트워크가 있다가 없어지거나 없다가 생기면, 아니면 `limit`이 지나면 돌아온다.
    func waitForChange(orAtMost limit: Duration) async {
        let changes = state.changes()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in changes { return } }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }

    private final class Mutex: @unchecked Sendable {
        private let lock = NSLock()
        // 처음 알려 주기 전에는 있다고 본다. 없으면 묻기가 실패해 멈추고, 알려 주면 그때 다시 돈다.
        private var online = true
        private var waiting: [AsyncStream<Void>.Continuation] = []

        var isOnline: Bool { lock.withLock { online } }

        func update(isOnline: Bool) {
            let changed = lock.withLock {
                defer { online = isOnline }
                guard online != isOnline else { return [AsyncStream<Void>.Continuation]() }
                defer { waiting = [] }
                return waiting
            }
            changed.forEach { $0.yield(); $0.finish() }
        }

        func changes() -> AsyncStream<Void> {
            AsyncStream { continuation in lock.withLock { waiting.append(continuation) } }
        }
    }
}
