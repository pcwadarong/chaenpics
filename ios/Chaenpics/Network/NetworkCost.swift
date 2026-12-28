import Network
import os

/// 지금 망이 데이터 요금이 드는 망인지. 셀룰러, 개인용 핫스팟(`isExpensive`)과 저데이터 모드(`isConstrained`)다.
/// 하루 한 번 목록 전체 받기를 Wi-Fi일 때로 미루는 데만 쓴다. 바뀐 것 받기는 망과 상관없이 한다.
enum NetworkCost {
    private static let state = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            state.withLock { $0 = path.isExpensive || path.isConstrained }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkCost", qos: .utility))
        return monitor
    }()

    /// 망을 보기 시작한다. 처음 묻는 때가 바로 하루 한 번 전체를 받을지 정하는 때라, 그 전에 시작해 첫 값을 받아 둔다.
    static func startWatching() {
        _ = monitor
    }

    /// 첫 값이 오기 전에는 요금이 드는 망으로 본다. 셀룰러에서 전체를 받는 것보다 5분 뒤로 미루는 쪽이 싸다.
    static var isExpensive: Bool {
        startWatching()
        return state.withLock { $0 ?? true }
    }
}
