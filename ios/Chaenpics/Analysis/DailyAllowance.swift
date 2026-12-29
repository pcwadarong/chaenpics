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

    /// 떼어 둔 양과 그 날. 돌려받을 때 같은 날에만 돌려받는다.
    struct Ticket: Sendable, Equatable {
        let amount: Int
        let day: String
    }

    /// `amount`를 쓰고 `reserve`를 남길 수 있으면 오늘 쓴 양에 먼저 더하고 표를 준다. 모자라면 아무것도 더하지 않고 nil이다.
    /// 오늘 아직 쓴 것이 없으면 크기와 상관없이 쓴다. 남은 양보다 큰 한 번이 다음 날에도 영영 들어가지 못하는 일을 막는다.
    func take(_ amount: Int, keeping reserve: Int = 0) -> Ticket? {
        lock.withLock {
            let day = today
            let used = used(on: day)
            guard used == 0 || used + amount <= limit - reserve else { return nil }
            defaults.set([day, used + amount], forKey: key)
            return Ticket(amount: amount, day: day)
        }
    }

    /// 떼어 둔 양을 돌려받는다. 그사이 UTC 0시가 지났으면 돌려받지 않는다. 새 날의 예산은 그 요청에서 쓰지 않았다.
    func giveBack(_ ticket: Ticket) {
        lock.withLock {
            let day = today
            guard day == ticket.day else { return }
            defaults.set([day, max(0, used(on: day) - ticket.amount)], forKey: key)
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
    /// 묶음 줄(쓰는 묶음과 지우는 묶음)도 하나에 2행으로 센다.
    static func similar(members: Int, replacing: Int, groups: Int) -> Int { perRequest + 3 * (members + replacing) + 2 * groups }

    /// 짝 하나가 줄과 색인으로 3행이다.
    static func copies(_ count: Int) -> Int { perRequest + 3 * count }

    /// 예산에서 떼어 둔다. 예산이 없으면(시험, 목데이터) 늘 보내고, 돌려받아도 아무것도 하지 않는 표를 준다. 모자라면 nil이다.
    static func take(_ budget: DailyAllowance?, _ cost: Int, keeping reserve: Int = 0) -> DailyAllowance.Ticket? {
        guard let budget else { return DailyAllowance.Ticket(amount: 0, day: "") }
        return budget.take(cost, keeping: reserve)
    }

    /// 요청이 아무것도 쓰지 않았다. 서버가 4xx로 답했거나, 서버에 닿기 전에 실패했거나(인터넷 없음, 주소를 못 찾음, 연결을 못 엶),
    /// 보내기 전에 앱이 멈췄다(받아 둔 목록이 낡음). 시간 초과와 연결 끊김, 5xx는 서버가 썼을 수 있어 쓴 것으로 둔다.
    static func wroteNothing(_ error: any Error) -> Bool {
        switch error {
        case is PhotoRepositoryError, is LibraryOutdated, is ListChanged: true
        case APIError.server(let status, _): (400..<500).contains(status)
        // 본문을 읽지 못한 답. 4xx면 거절이고, 2xx(쓴 뒤 해석 실패)와 5xx는 썼을 수 있다.
        case APIError.invalidResponse(let status): (400..<500).contains(status)
        case APIError.unreachable(let code): neverReached.contains(code)
        case let error as URLError: neverReached.contains(error.code)
        default: false
        }
    }

    private static let neverReached: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
}
