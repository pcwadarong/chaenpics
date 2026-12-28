import Foundation
import Network
import os

/// 계산하려고 작은 썸네일을 뒤에서 받는 곳. 서버 빌드의 저장소(`HTTPPhotoRepository`)가 맡는다. 목데이터는 받을 것이 없어 없다.
protocol AnalysisThumbnailFetcher: Sendable {
    /// 한 장을 받아 `PhotoFileCache.kept`에 둔다. 화면이 받는 파일이 있으면 그것이 끝난 뒤에 받는다.
    func fetchForAnalysis(_ photoId: Photo.ID) async -> ThumbnailFetch
}

enum ThumbnailFetch: Equatable, Sendable {
    /// 받아 두었다(이미 있었던 것도).
    case saved
    /// 서버에 파일이나 사진이 없다. 다시 물어도 같아서 장부에 계산할 수 없는 사진으로 적는다.
    case missing
    /// 받아 둔 목록에 없는 사진이라 어느 파일인지 모른다. 이번에만 건너뛴다.
    case unknown
    /// 서버에 닿지 못했거나 취소됐다. 이번 차례의 받기를 멈춘다.
    case stopped
}

/// 지금 뒤에서 썸네일을 받아도 되는지. 화면이 쓰는 네트워크와 배터리, 열을 빼앗지 않을 때만 받는다.
protocol AnalysisFetchGate: Sendable {
    func allowsFetching() -> Bool
}

/// 네트워크와 폰의 상태로 정한다. 셀룰러가 아니고, 데이터 요금이 드는 길(핫스팟)이나 저데이터 모드가 아니고,
/// 저전력 모드가 아니고, 폰이 뜨겁지 않고(`fair`까지), 남은 공간이 `minimumFreeBytes` 이상일 때만 받는다.
/// Wi-Fi인지를 묻지 않고 셀룰러가 아닌지를 묻는다. VPN을 켜면 경로가 터널(`other`)로만 보여 Wi-Fi 위에서도 받지 못한다.
/// 셀룰러 위의 VPN과 핫스팟은 `isExpensive`가 걸러 낸다.
final class DeviceFetchGate: AnalysisFetchGate, @unchecked Sendable {
    struct Conditions: Equatable, Sendable {
        var isOffCellular: Bool
        var isExpensive: Bool
        var isConstrained: Bool
        var isLowPower: Bool
        var thermal: ProcessInfo.ThermalState
        /// 폰에 남은 공간(바이트). 읽지 못하면 nil이고 받지 않는다.
        var freeBytes: Int64?
    }

    /// 남은 공간이 이보다 적으면 받지 않는다. 원본을 올리려고 만드는 사본(한 장에 수 MB, 동영상은 수백 MB)과 자리를 다투지 않게 넉넉히 둔다.
    static let minimumFreeBytes: Int64 = 5_000_000_000
    /// 남은 공간을 다시 재는 간격. 받을 때마다(0.5초) 파일 시스템에 묻지 않는다.
    private static let freeSpaceCheckEvery: TimeInterval = 60

    private let monitor = NWPathMonitor()
    /// 처음 경로를 받기 전에는 nil이고 받지 않는다.
    private let path = OSAllocatedUnfairLock<Conditions?>(initialState: nil)
    private let freeSpace = OSAllocatedUnfairLock<(bytes: Int64?, checkedAt: Date)?>(initialState: nil)

    init() {
        monitor.pathUpdateHandler = { [path] update in
            path.withLock {
                $0 = Conditions(
                    isOffCellular: update.status == .satisfied && !update.usesInterfaceType(.cellular),
                    isExpensive: update.isExpensive, isConstrained: update.isConstrained, isLowPower: false, thermal: .nominal, freeBytes: nil
                )
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.chaenpics.analysis.path", qos: .utility))
    }

    deinit { monitor.cancel() }

    func allowsFetching() -> Bool {
        guard var conditions = path.withLock({ $0 }) else { return false }
        conditions.isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        conditions.thermal = ProcessInfo.processInfo.thermalState
        conditions.freeBytes = freeBytes()
        return Self.allows(conditions)
    }

    /// 시스템이 중요한 파일에 내줄 수 있다고 답하는 공간. 설정 앱의 남은 공간과 같은 값이다.
    private func freeBytes() -> Int64? {
        freeSpace.withLock { cached in
            if let cached, Date.now.timeIntervalSince(cached.checkedAt) < Self.freeSpaceCheckEvery { return cached.bytes }
            let bytes = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                .volumeAvailableCapacityForImportantUsage
            cached = (bytes, .now)
            return bytes
        }
    }

    static func allows(_ conditions: Conditions) -> Bool {
        conditions.isOffCellular && !conditions.isExpensive && !conditions.isConstrained && !conditions.isLowPower
            && [.nominal, .fair].contains(conditions.thermal) && (conditions.freeBytes ?? 0) >= minimumFreeBytes
    }
}

/// 하루에 쓸 수 있는 양. 날짜는 UTC로 센다. Cloudflare의 하루 한도(D1 행, Worker 요청)가 UTC 0시에 다시 차서다.
/// 이 폰에만 적는다. 다른 기기가 같은 날 쓰는 양은 모른다.
final class DailyAllowance: @unchecked Sendable {
    let limit: Int
    private let key: String
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock()

    init(key: String, limit: Int, defaults: UserDefaults = .standard, now: @escaping @Sendable () -> Date = { .now }) {
        self.key = key
        self.limit = limit
        self.defaults = defaults
        self.now = now
    }

    /// 오늘 남은 양.
    var remaining: Int {
        lock.withLock { max(0, limit - used(on: today)) }
    }

    /// 오늘 쓴 양에 더한다.
    func use(_ amount: Int) {
        lock.withLock {
            let day = today
            defaults.set([day, used(on: day) + amount], forKey: key)
        }
    }

    private var today: String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: now())
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// `[날짜, 쓴 양]`. 다른 날 적은 것이면 0이다.
    private func used(on day: String) -> Int {
        guard let saved = defaults.array(forKey: key), saved.count == 2, saved[0] as? String == day else { return 0 }
        return saved[1] as? Int ?? 0
    }
}
