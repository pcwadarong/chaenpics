import Foundation
import os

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

    /// 오늘 쓴 양에 더한다. 음수면 돌려받는다. 0 밑으로는 내려가지 않는다.
    func use(_ amount: Int) {
        lock.withLock {
            let day = today
            defaults.set([day, max(0, used(on: day) + amount)], forKey: key)
        }
    }

    /// `amount`를 쓰고 `reserve`를 남길 수 있으면 오늘 쓴 양에 먼저 더하고 true다. 모자라면 아무것도 더하지 않는다.
    /// 오늘 아직 쓴 것이 없으면 크기와 상관없이 쓴다. 남은 양보다 큰 한 번이 다음 날에도 영영 들어가지 못하는 일을 막는다.
    func take(_ amount: Int, keeping reserve: Int = 0) -> Bool {
        lock.withLock {
            let day = today
            let used = used(on: day)
            guard used == 0 || used + amount <= limit - reserve else { return false }
            defaults.set([day, used + amount], forKey: key)
            return true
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

/// 뒤에서 하는 분석의 올리기(얼굴, 흐림, 비슷한 묶음, 사본 짝)가 함께 쓰는 하루 D1 쓰기 예산. 행으로 센다.
/// D1은 하루 쓰기 한도(10만 행)가 차면 읽기까지 막혀 소유자의 정리가 멈춘다. 분석은 4분의 1만 쓰고 나머지를 소유자에게 남긴다.
/// 행 수는 로컬 workerd에서 잰 값(2026-12-29, d474d0c 서버)보다 조금 넉넉히 잡는다. 덜 세면 예산을 넘는다.
/// 바뀌지 않은 것을 다시 쓰지 않는 서버(#269)에서는 비슷한 묶음, 흐림, 사본 짝을 실제보다 많이 센다. 앱은 붙은 서버가 어느 쪽인지 몰라 큰 쪽으로 센다.
enum WriteBudget {
    static let key = "analysis.writeRows"
    static let dailyRows = 25_000
    /// 비슷한 묶음만 쓸 수 있는 몫. 얼굴, 흐림, 사본 짝은 이만큼을 남기고 멈춘다.
    /// 소유자가 사진을 지우면 그 덩어리의 묶음을 다시 올려야 하는데, 처음 분석의 얼굴과 흐림이 매일 예산을 먼저 채우면 며칠씩 밀린다.
    /// 흩어진 100장을 지운 뒤 다시 올리기를 이 셈으로 세면 7천 행쯤이다.
    static let similarReserve = 6_000
    /// 요청마다 붙는 기록(`request:` 줄)과 변경 기록. 잰 값은 2~6행이다.
    static let perRequest = 10

    /// 얼굴 하나가 줄과 색인 셋으로 4행이다.
    static func faces(_ count: Int) -> Int { perRequest + 4 * count }

    /// 같은 점수여도 사진마다 1행을 쓴다.
    static func blur(_ count: Int) -> Int { perRequest + count }

    /// 옛 서버는 보낸 사진이 든 자동 묶음을 같아도 지우고 새로 쓴다. 지우는 구성원과 쓰는 구성원이 저마다 3행 안쪽이다(잰 값은 둘을 합쳐 5행).
    static func similar(members: Int, replacing: Int) -> Int { perRequest + 3 * (members + replacing) }

    /// 짝 하나가 줄과 색인으로 3행이다.
    static func copies(_ count: Int) -> Int { perRequest + 3 * count }

    /// 보낸 요청이 아무것도 쓰지 않았다고 서버가 답했다(4xx). 답을 받지 못했거나 5xx면 썼을 수 있어 쓴 것으로 둔다.
    static func wroteNothing(_ error: any Error) -> Bool {
        switch error {
        case is PhotoRepositoryError: true
        case APIError.server(let status, _): (400..<500).contains(status)
        default: false
        }
    }
}
