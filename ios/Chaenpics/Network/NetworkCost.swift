import Network
import os

/// 지금 망이 데이터 요금이 드는 망인지. 셀룰러, 개인용 핫스팟(`isExpensive`)과 저데이터 모드(`isConstrained`)다.
/// 하루 한 번 목록 전체 받기를 Wi-Fi일 때로 미루는 데만 쓴다. 바뀐 것 받기는 망과 상관없이 한다.
enum NetworkCost {
    private static let state = OSAllocatedUnfairLock(initialState: false)
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            state.withLock { $0 = path.isExpensive || path.isConstrained }
        }
        monitor.start(queue: DispatchQueue(label: "NetworkCost", qos: .utility))
        return monitor
    }()

    /// 처음 부를 때 망을 보기 시작한다. 첫 값이 오기 전에는 요금이 들지 않는 망으로 본다. 그때 받아도 하루 한 번이다.
    static var isExpensive: Bool {
        _ = monitor
        return state.withLock { $0 }
    }
}
