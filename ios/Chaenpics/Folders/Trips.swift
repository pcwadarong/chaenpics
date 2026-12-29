import Foundation

/// 여행 폴더 바로 아래 폴더 하나. 여행 목록의 한 줄이다.
struct Trip: Identifiable, Sendable {
    let card: FolderCard
    /// 찍은 날을 아는 사진이 없으면 nil이다.
    let period: TripPeriod?
    /// 목록의 순서와 연도를 정하는 값. "2026-10-01", "2026-10", "2026" 중 하나이고, 이름에도 사진에도 날짜가 없으면 nil이다.
    let sortKey: String?

    var id: Folder.ID { card.id }
    var year: Int? { sortKey.flatMap { Int($0.prefix(4)) } }

    /// 이름 앞의 연·월이 사진의 날짜보다 앞선다. 사람이 붙인 이름이라 사진 몇 장의 날짜가 틀려도 자리가 흔들리지 않는다.
    /// 다만 찍은 날이 이름의 연·월 안에 있으면 그 날로 정해, 같은 달의 여행끼리도 순서가 생긴다.
    init(card: FolderCard, period: TripPeriod?) {
        self.card = card
        self.period = period
        let named = TripName(card.folder.name)?.prefix
        sortKey = switch (named, period?.first) {
        case let (named?, first?) where first.hasPrefix(named): first
        case let (named?, _): named
        case let (nil, first): first
        }
    }
}

/// 연도 하나와 그해 여행. 날짜를 모르는 여행은 맨 아래 한 묶음이다.
struct TripYear: Identifiable, Sendable {
    let year: Int?
    let trips: [Trip]

    var id: Int { year ?? 0 }
    var title: String { year.map(String.init) ?? "날짜 없음" }
}

extension [Trip] {
    /// 최근 여행이 앞이다. 같은 자리면 이름순이고, 날짜를 모르는 여행은 맨 뒤다.
    var recentFirst: [Trip] {
        sorted { ($0.sortKey ?? "", $1.card.folder.name) > ($1.sortKey ?? "", $0.card.folder.name) }
    }

    /// 최근 여행이 위다.
    var byYear: [TripYear] {
        var years: [TripYear] = []
        for trip in recentFirst {
            if let last = years.last, last.year == trip.year {
                years[years.count - 1] = TripYear(year: last.year, trips: last.trips + [trip])
            } else {
                years.append(TripYear(year: trip.year, trips: [trip]))
            }
        }
        return years
    }
}

/// "2026.10 제주", "2025 도쿄"처럼 이름 앞에 쓴 연·월.
struct TripName {
    /// "2026-10" 또는 "2026". 사진의 날짜("2026-10-03")와 앞에서부터 비교할 수 있는 모양이다.
    let prefix: String

    init?(_ name: String) {
        guard let match = name.prefixMatch(of: /(\d{4})(?:\.(\d{1,2}))?/),
              // "20261003"처럼 숫자가 이어지면 연도가 아니다.
              name[match.range.upperBound...].first?.isNumber != true,
              let year = Int(match.1), (1900...2100).contains(year)
        else { return nil }
        if let month = match.2.flatMap({ Int($0) }), (1...12).contains(month) {
            prefix = String(format: "%04d-%02d", year, month)
        } else {
            prefix = String(format: "%04d", year)
        }
    }
}

/// 여행의 처음과 끝 날. 찍은 곳 기준의 날짜("2026-10-01")다.
struct TripPeriod: Equatable, Sendable {
    /// 찍은 날 사이가 이만큼 넘게 비면 거기서 끊는다. 여행 중에 일주일 내내 한 장도 안 찍는 일은 드물고,
    /// 카메라 날짜가 틀린 사진과 나중에 스캔한 필름은 대개 몇 주에서 몇 년 떨어져 있다.
    /// 더 짧게 끊으면 사진 없이 며칠 쉰 긴 여행이 잘리고, 더 길게 두면 여행이 끝나고 한두 주 뒤에 받은 스캔이 기간에 붙는다.
    static let gap = 7

    let first: String
    let last: String

    /// 사진마다의 찍은 날(같은 날이 여러 번 나와도 된다). 찍은 날 사이가 `gap`일 넘게 빈 곳에서 묶음을 나누고,
    /// 사진이 가장 많은 묶음의 처음과 끝을 쓴다. 날짜가 틀린 사진 몇 장 때문에 기간이 몇 년으로 벌어지지 않고,
    /// 사진이 이어지는 한 한 달이 넘는 여행도 잘리지 않는다. 뺀 사진도 장 수에는 그대로 들어간다.
    /// 사진 수가 같은 묶음이 둘이면 뒤의 것을 쓴다. 날짜가 초기화된 카메라의 사진은 대개 옛 날짜(2000-01-01 같은)로 찍힌다.
    init?(days: [String]) {
        let dated = days.compactMap { day in Self.ordinal(of: day).map { (ordinal: $0, day: day) } }
            .sorted { $0.ordinal < $1.ordinal }
        guard !dated.isEmpty else { return nil }
        var best = dated[0..<1]
        var start = 0
        for index in 1...dated.count where index == dated.count || dated[index].ordinal - dated[index - 1].ordinal > Self.gap {
            if index - start >= best.count { best = dated[start..<index] }
            start = index
        }
        first = best.first!.day
        last = best.last!.day
    }

    init(first: String, last: String) {
        self.first = first
        self.last = last
    }

    /// 연도 머리글과 같은 해면 연도를 빼고 쓴다. "10.01–10.04", 하루면 "10.01", 해가 다르면 "2025.12.30–2026.01.02".
    func text(in year: Int?) -> String {
        let isInYear = year.map { first.hasPrefix("\($0)-") && last.hasPrefix("\($0)-") } ?? false
        let days = (first == last ? [first] : [first, last]).map { isInYear ? String($0.dropFirst(5)) : $0 }
        return days.map(DayText.dotted).joined(separator: "–")
    }

    /// "2026-10-01"이 1970-01-01에서 며칠째인지. 사진마다 날짜 형식을 만들면 1만 장에서 느려 숫자로 바로 센다.
    static func ordinal(of day: String) -> Int? {
        let parts = day.split(separator: "-")
        guard parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        // 그레고리력 날짜를 날 수로 바꾸는 식(Howard Hinnant, days_from_civil).
        let year = m <= 2 ? y - 1 : y
        let era = (year >= 0 ? year : year - 399) / 400
        let yearOfEra = year - era * 400
        let dayOfYear = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }
}
