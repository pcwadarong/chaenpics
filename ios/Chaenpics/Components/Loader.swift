import Observation

/// 저장소에서 읽어 오는 값의 상태. 실패를 빈 값으로 보여주지 않으려고 따로 둔다.
enum Loadable<Value: Sendable>: Sendable {
    case loading
    case loaded(Value)
    case failed
}

/// 저장소에서 값을 읽고 마지막 결과를 들고 있는다. 읽기는 겹칠 수 있고 끝나는 순서는 시작한 순서와 다를 수 있다.
@MainActor @Observable
final class Loader<Value: Sendable> {
    private(set) var state = Loadable<Value>.loading
    private(set) var isLoading = false

    private let fetch: @Sendable () async throws -> Value
    private var latestRun = 0

    init(_ fetch: @escaping @Sendable () async throws -> Value) {
        self.fetch = fetch
    }

    var value: Value? {
        guard case .loaded(let value) = state else { return nil }
        return value
    }

    /// 가장 나중에 시작한 읽기만 반영한다. 먼저 시작한 읽기는 그 뒤에 바뀐 값을 모른다.
    func load() async {
        latestRun += 1
        let run = latestRun
        isLoading = true
        defer {
            if run == latestRun { isLoading = false }
        }

        do {
            let value = try await fetch()
            if run == latestRun { state = .loaded(value) }
        } catch {
            // 화면을 떠나며 취소된 읽기는 실패가 아니다. 에러 종류로 가르면, 화면에 있는데 요청만 끊겼을 때
            // 불러오는 중에서 멈춘다.
            guard run == latestRun, !Task.isCancelled else { return }
            // 이미 보이던 값이 있으면 다시 읽기에 실패해도 지우지 않는다.
            if value == nil { state = .failed }
        }
    }

    func retry() async {
        guard !isLoading else { return }
        await load()
    }

    /// 다시 읽기 전에 보이는 값을 먼저 바꾼다. 앞서 시작한 읽기는 이 변경을 모르므로 버린다.
    func update(_ change: (inout Value) -> Void) {
        guard var value else { return }
        change(&value)
        latestRun += 1
        isLoading = false
        state = .loaded(value)
    }
}
