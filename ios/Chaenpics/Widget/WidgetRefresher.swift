import WidgetKit

/// 앱이 열리고 닫힐 때 위젯 목록을 다시 쓰고 위젯에 새로 그리라고 알린다. 쓰는 중이면 한 번 더 쓰지 않는다.
@MainActor
final class WidgetRefresher {
    private let supplier: WidgetSupplier?
    private var task: Task<Void, Never>?

    /// App Group을 쓸 수 없는 빌드면 아무것도 하지 않는다.
    init(repository: any PhotoRepository) {
        supplier = WidgetStore.shared().map { WidgetSupplier(repository: repository, store: $0) }
    }

    func refresh() {
        guard let supplier, task == nil else { return }
        task = Task(priority: .background) {
            // 실패해도 위젯은 전에 쓴 목록을 그대로 보여준다. 다음에 앱을 열 때 다시 쓴다.
            if (try? await supplier.refresh()) != nil { WidgetCenter.shared.reloadAllTimelines() }
            task = nil
        }
    }
}
