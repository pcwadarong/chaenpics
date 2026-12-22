import Network
import UIKit
import WidgetKit

/// 앱이 열리고 닫힐 때 위젯 목록을 다시 쓰고 위젯에 새로 그리라고 알린다.
/// 쓰는 중에 또 부르면 표시만 해 두고, 끝난 뒤 한 번 더 쓴다. 쓰는 중에 휴지통에 넣은 사진도 위젯에서 빠진다.
@MainActor
final class WidgetRefresher {
    private let supplier: WidgetSupplier?
    private var task: Task<Void, Never>?
    private var isPending = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    /// App Group을 쓸 수 없는 빌드면 아무것도 하지 않는다.
    init(repository: any PhotoRepository) {
        supplier = WidgetStore.shared().map { WidgetSupplier(repository: repository, store: $0) }
    }

    func refresh() {
        guard let supplier else { return }
        guard task == nil else {
            isPending = true
            return
        }
        // 앱이 닫힐 때 부른 몫도 끝까지 쓰게 시간을 받는다. 시간이 다 되면 멈추고, 위젯은 전에 쓴 목록을 그대로 쓴다.
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "위젯 목록") { [weak self] in
            self?.task?.cancel()
            self?.endBackgroundTask()
        }
        task = Task(priority: .background) {
            repeat {
                isPending = false
                var supplier = supplier
                supplier.fetchesNewThumbnails = await Self.fetchesNewThumbnails()
                // 실패해도 위젯은 전에 쓴 목록을 그대로 보여준다. 다음에 앱을 열 때 다시 쓴다.
                if (try? await supplier.refresh()) != nil { WidgetCenter.shared.reloadAllTimelines() }
            } while isPending && !Task.isCancelled
            task = nil
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    /// 업로드와 같은 기준이다. "와이파이에서만 올리기"가 켜져 있고 셀룰러로만 닿으면 새 썸네일을 받지 않는다.
    private static func fetchesNewThumbnails() async -> Bool {
        guard UploadSettings.wifiOnly else { return true }
        return await !currentPath().isCellularOnly
    }

    private static func currentPath() async -> NetworkPath {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            // 첫 값을 받으면 끊는다. 끊기 전에 값이 한 번 더 와도 한 번만 돌려준다.
            nonisolated(unsafe) var isResumed = false
            let queue = DispatchQueue(label: "widget-network-path")
            monitor.pathUpdateHandler = { path in
                guard !isResumed else { return }
                isResumed = true
                monitor.cancel()
                continuation.resume(returning: NetworkPath(path))
            }
            monitor.start(queue: queue)
        }
    }
}
