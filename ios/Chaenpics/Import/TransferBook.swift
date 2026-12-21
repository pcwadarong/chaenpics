import Foundation

/// 백그라운드 세션의 PUT을 R2 키로 묶어 둔 장부. 같은 키의 파일을 두 번 보내지 않고, 앱이 없는 동안 끝난 결과를 들고 있다.
///
/// 키는 서명된 주소의 경로(`/original/{sha}.heic` 같은)다. 쿼리의 서명은 담지 않는다.
/// `Waiter`는 결과를 기다리는 쪽이다. 앱은 continuation을, 테스트는 아무 값이나 쓴다.
struct TransferBook<Waiter> {
    enum Claim: Equatable {
        /// 앱이 없는 동안 이 키의 PUT이 성공했다. 다시 보내지 않는다.
        case finished(status: Int)
        /// 같은 키의 PUT이 아직 가는 중이다. 기다리는 쪽에 더했다.
        case joined
        /// 새로 보내야 한다. 보낸 뒤 `started`를 부른다.
        case start
    }

    /// 키마다 지금 가는 PUT(세션의 task id)과 기다리는 쪽.
    private var running: [String: Int] = [:]
    private var waiters: [String: [(id: UUID, waiter: Waiter)]] = [:]
    /// 기다리는 쪽 없이 성공한 PUT. 다음에 같은 키를 요청하면 내준다.
    private var finished: [String: Int] = [:]

    /// 412는 같은 키가 이미 있다는 뜻이라 성공과 같다(`UploadQueue.upload`).
    static func isSuccess(_ status: Int) -> Bool { (200..<300).contains(status) || status == 412 }

    var isEmpty: Bool { running.isEmpty && waiters.isEmpty }

    /// `key`를 올리려 한다. `.start`면 같은 잠금 안에서 task를 만들고 `started`로 알린다.
    mutating func claim(_ key: String, id: UUID, waiter: Waiter) -> Claim {
        if let status = finished.removeValue(forKey: key) { return .finished(status: status) }
        let isRunning = waiters[key] != nil || running[key] != nil
        waiters[key, default: []].append((id, waiter))
        return isRunning ? .joined : .start
    }

    mutating func started(_ key: String, taskId: Int) {
        running[key] = taskId
    }

    /// 앱을 다시 열었을 때 세션에 남아 있던 PUT. 기다리는 쪽은 아직 없다.
    mutating func adopt(_ key: String, taskId: Int) {
        guard running[key] == nil, waiters[key] == nil else { return }
        running[key] = taskId
    }

    /// 세션이 task를 끝냈다. 그 키를 기다리던 쪽을 돌려준다. 지금 가는 task가 아니면(취소하고 다시 보낸 뒤의 옛 task) 무시한다.
    mutating func complete(_ key: String, taskId: Int, status: Int?) -> [Waiter] {
        guard running[key] == taskId else {
            // 앱이 없는 동안 끝나 장부에 없던 task. 성공만 남긴다. 실패는 다시 보내면 된다.
            if running[key] == nil, waiters[key] == nil, let status, Self.isSuccess(status) { finished[key] = status }
            return []
        }
        running[key] = nil
        let done = waiters.removeValue(forKey: key) ?? []
        if done.isEmpty, let status, Self.isSuccess(status) { finished[key] = status }
        return done.map(\.waiter)
    }

    /// 기다리던 쪽이 그만 기다린다(취소). PUT은 그대로 가고, 성공하면 `finished`에 남는다.
    mutating func leave(_ key: String, id: UUID) -> Waiter? {
        guard var list = waiters[key], let index = list.firstIndex(where: { $0.id == id }) else { return nil }
        let waiter = list.remove(at: index).waiter
        waiters[key] = list.isEmpty ? nil : list
        return waiter
    }

    /// 가는 PUT을 모두 잊는다(와이파이 설정이 바뀌어 다시 보낸다). 기다리던 쪽을 돌려준다. 옛 task의 끝은 `complete`가 무시한다.
    mutating func forgetRunning() -> [Waiter] {
        running = [:]
        let all = waiters.values.flatMap { $0.map(\.waiter) }
        waiters = [:]
        return all
    }
}
