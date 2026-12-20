import Foundation

/// 날짜별 보기가 한 번에 보여주는 기간. 날짜는 모두 `Photo.localDay(of:)`를 GMT로 읽은 값이라 기기 시간대와 상관없다.
struct DayPeriod: Hashable, Sendable {
    enum Unit: Sendable {
        case year, month, week

        fileprivate var component: Calendar.Component {
            switch self {
            case .year: .year
            case .month: .month
            case .week: .weekOfYear
            }
        }

        var name: String {
            switch self {
            case .year: "해"
            case .month: "달"
            case .week: "주"
            }
        }
    }

    let unit: Unit
    private let interval: DateInterval

    /// `day`가 든 기간. 한 주는 해나 달이 바뀌어도 일요일부터 토요일까지 이레다.
    init(_ unit: Unit, containing day: Date) {
        self.unit = unit
        interval = Calendar.gmtDays.dateInterval(of: unit.component, for: day)!
    }

    var start: Date { interval.start }
    /// 다음 기간의 첫날. 이 기간에는 들지 않는다.
    var end: Date { interval.end }

    var next: DayPeriod { DayPeriod(unit, containing: end) }
    var previous: DayPeriod { DayPeriod(unit, containing: start.addingTimeInterval(-1)) }

    func contains(_ day: Date) -> Bool { start <= day && day < end }

    var days: [Date] {
        Array(sequence(first: start) { Calendar.gmtDays.date(byAdding: .day, value: 1, to: $0) }.prefix { $0 < end })
    }

    /// 달력의 첫 줄에서 첫날 앞에 비는 칸.
    var leadingBlankCount: Int { Calendar.gmtDays.component(.weekday, from: start) - 1 }

    /// "2026", "2026.10", "2026.09.27 ~ 10.03". 한 주가 두 해에 걸치면 뒤에도 해를 적는다.
    var title: String {
        let first = DayText.dotted(start.gmtDay)
        switch unit {
        case .year: return String(first.prefix(4))
        case .month: return String(first.prefix(7))
        case .week:
            let last = DayText.dotted(end.addingTimeInterval(-1).gmtDay)
            return "\(first) ~ \(first.prefix(4) == last.prefix(4) ? String(last.dropFirst(5)) : last)"
        }
    }
}
