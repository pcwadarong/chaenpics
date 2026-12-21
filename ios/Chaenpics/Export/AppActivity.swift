import Foundation

/// 앱이 앞에 있는지. 하드웨어 인코더는 앱이 뒤로 가면 쓸 수 없어서, 영상을 줄이는 동안 뒤로 가면 그 영상을 멈춘다.
@MainActor
final class AppActivity {
    private(set) var isActive = true
    private var running: [UUID: Task<Void, any Error>] = [:]
    private var interrupted: Set<UUID> = []

    func set(isActive: Bool) {
        guard isActive != self.isActive else { return }
        self.isActive = isActive
        guard !isActive else { return }
        for (id, task) in running {
            interrupted.insert(id)
            task.cancel()
        }
    }

    /// 앱이 앞에 올 때까지 기다렸다가 `work`를 돌린다. 도는 중에 뒤로 가면 멈추고 `VideoInterrupted`를 던진다.
    func whileActive(_ work: @escaping @Sendable () async throws -> Void) async throws {
        while !isActive { try await Task.sleep(for: .milliseconds(200)) }
        let id = UUID()
        let task = Task.detached(operation: work)
        running[id] = task
        defer {
            running[id] = nil
            interrupted.remove(id)
        }
        let result = await withTaskCancellationHandler { await task.result } onCancel: { task.cancel() }
        if case .success = result { return }
        try Task.checkCancellation()
        // 뒤로 간 소식보다 인코더의 실패가 먼저 올 수 있다.
        if interrupted.contains(id) || !isActive { throw VideoInterrupted() }
        try result.get()
    }
}
