import SwiftUI

/// 찍은 곳의 날짜를 고르는 달력. `day`는 `Photo.localClock`처럼 GMT로 읽는다.
struct TakenDayPicker: View {
    @Binding var day: Date

    var body: some View {
        DatePicker("찍은 날", selection: $day, displayedComponents: .date)
            .datePickerStyle(.graphical)
            .labelsHidden()
            .tint(Theme.Colors.ink)
            // 폰이 어느 나라에 있든 찍은 곳의 날짜를 고른다.
            .environment(\.timeZone, .gmt)
            .environment(\.calendar, Self.calendar)
            .environment(\.locale, Locale(identifier: "ko_KR"))
    }

    private static let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}
