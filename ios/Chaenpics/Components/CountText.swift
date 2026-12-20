import Foundation

/// 화면에 보이는 개수와 용량. 기기 언어와 상관없이 같은 모양으로 쓴다.
extension Int {
    /// "1,842"
    var countText: String {
        formatted(.number.locale(.korean))
    }

    /// "1,842장"
    var photoCountText: String { "\(countText)장" }

    /// 앞뒤로 민 분. "+9시간", "−1시간 30분"
    var signedTimeText: String {
        let (hours, minutes) = abs(self).quotientAndRemainder(dividingBy: 60)
        let parts = [hours > 0 ? "\(hours)시간" : nil, minutes > 0 ? "\(minutes)분" : nil].compactMap(\.self)
        return (self < 0 ? "−" : "+") + parts.joined(separator: " ")
    }

    /// "186.4GB". 시스템 형식은 소수 자릿수를 정할 수 없어 직접 만든다.
    var byteText: String {
        var amount = Double(self) / 1_000
        var units = ["KB", "MB", "GB", "TB"][...]
        // 999.95부터는 반올림하면 "1,000.0"이 되므로 다음 단위로 넘긴다.
        while amount >= 999.95, units.count > 1 {
            amount /= 1_000
            units.removeFirst()
        }
        return amount.formatted(.number.precision(.fractionLength(1)).locale(.korean)) + units.first!
    }
}

/// 화면에 보이는 동영상 길이.
extension Duration {
    /// "0:21", "12:34", "1:02:03"
    var clockText: String {
        formatted(.time(pattern: self < .seconds(3600) ? .minuteSecond : .hourMinuteSecond).locale(.korean))
    }

    /// VoiceOver가 읽는 "12분 34초".
    var spokenText: String {
        formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(.korean))
    }
}

/// 화면에 보이는 날짜.
enum DayText {
    /// `Photo.localDay(of:)`의 "2026-10-03"을 "2026.10.03"으로 바꾼다.
    static func dotted(_ day: String) -> String { day.replacing("-", with: ".") }

    /// `Photo.localDay(of:)`의 "2026-10-03"을 "2026.10.03 토"로 바꾼다. 날짜만 있는 글이라 GMT로 읽고 쓴다.
    static func withWeekday(_ day: String) -> String {
        let dotted = dotted(day)
        guard let date = date(of: day) else { return dotted }
        let weekday = Date.FormatStyle(locale: .korean, calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
            .weekday(.abbreviated)
        return "\(dotted) \(date.formatted(weekday))"
    }

    /// "2026-10-03"의 GMT 자정. `Date.gmtDay`의 반대다. 날짜가 아닌 글이면 nil이다.
    static func date(of day: String) -> Date? {
        try? Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day().parse(day)
    }
}

extension Calendar {
    /// GMT로 읽는 날짜를 세는 달력. 한 주는 일요일에 시작한다. 기기의 시간대와 지역 설정을 따르지 않는다.
    static let gmtDays = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.firstWeekday = 1
        return calendar
    }()
}

extension Date {
    /// GMT로 읽은 날짜. "2026-10-02" 형식이다.
    var gmtDay: String { formatted(Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()) }

    /// GMT로 읽은 시각. "14:30"
    var gmtClock: String {
        formatted(.verbatim(
            "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            timeZone: .gmt, calendar: Calendar(identifier: .gregorian)
        ))
    }

    func shifted(byMinutes minutes: Int) -> Date { addingTimeInterval(TimeInterval(minutes * 60)) }
}

private extension Locale {
    static let korean = Locale(identifier: "ko_KR")
}
