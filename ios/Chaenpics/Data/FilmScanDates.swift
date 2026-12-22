import Foundation

/// 필름 스캔에 넣을 찍은 날. 하루면 모두 그날, 기간이면 파일 순서대로 날마다 고르게 나눈다.
/// 나누어떨어지지 않으면 남는 장은 기간에 고르게 흩어진다(10장을 3일에 넣으면 4, 3, 3장, 6장을 4일에 넣으면 2, 1, 2, 1장).
enum FilmScanDates {
    /// 하루 안에서 첫 장의 시각(찍은 곳 기준 12:00). 자정 가까이 두면 시차를 잘못 읽었을 때 날짜가 넘어간다.
    static let firstFrameClock: TimeInterval = 12 * 60 * 60
    /// 같은 날 사진끼리 파일 순서를 지키려고 1초씩 띄운다. 보이는 시각은 모두 12:00이다.
    static let frameStep: TimeInterval = 1

    /// 사진마다의 날짜. "2026-10-01"처럼 찍은 곳 기준이다. 날짜가 아닌 글이거나 끝이 시작보다 이르면 nil이다.
    static func days(count: Int, from first: String, through last: String) -> [String]? {
        guard let start = DayText.date(of: first), let end = DayText.date(of: last), start <= end,
              let dayCount = Calendar.gmtDays.dateComponents([.day], from: start, to: end).day.map({ $0 + 1 })
        else { return nil }
        return (0..<max(0, count)).map { index in
            let offset = index * dayCount / count
            return (Calendar.gmtDays.date(byAdding: .day, value: offset, to: start) ?? start).gmtDay
        }
    }

    /// 사진마다 `taken_at_override`에 넣을 시각. `tzOffset`은 `Photo.tzOffset`처럼 UTC 기준 시차(분)다.
    /// 파일 순서와 찍은 시각의 순서가 같다.
    static func takenAts(count: Int, from first: String, through last: String, tzOffset: Int) -> [Date]? {
        guard let days = days(count: count, from: first, through: last) else { return nil }
        return zip(days, framesInDay(days)).compactMap { takenAt(day: $0, frameInDay: $1, tzOffset: tzOffset) }
    }

    /// 사진마다 그날의 몇 번째 장인지. `days`는 `days(count:from:through:)`의 답이라 같은 날이 이어 붙어 있다.
    static func framesInDay(_ days: [String]) -> [Int] {
        days.indices.map { index in index - (days.firstIndex(of: days[index]) ?? index) }
    }

    /// 그날 `frameInDay`번째 장의 `taken_at_override`. 시차는 올릴 때 정해져서, 가져오기를 누를 때는 날과 순서만 남긴다.
    static func takenAt(day: String, frameInDay: Int, tzOffset: Int) -> Date? {
        guard let midnight = DayText.date(of: day) else { return nil }
        let localClock = midnight.addingTimeInterval(firstFrameClock + TimeInterval(frameInDay) * frameStep)
        return localClock.addingTimeInterval(-TimeInterval(tzOffset * 60))
    }
}
