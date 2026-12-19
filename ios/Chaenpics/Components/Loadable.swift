/// 저장소에서 읽어 오는 값의 상태. 실패를 빈 값으로 보여주지 않으려고 따로 둔다.
enum Loadable<Value: Sendable>: Sendable {
    case loading
    case loaded(Value)
    case failed
}

extension Loadable {
    var value: Value? {
        guard case .loaded(let value) = self else { return nil }
        return value
    }

    init(_ load: @Sendable () async throws -> Value) async {
        do {
            self = .loaded(try await load())
        } catch {
            self = .failed
        }
    }
}
