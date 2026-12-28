import SwiftUI

/// 다른 탭에서 "날짜별에서 보기"를 누른 사진. 같은 사진을 다시 눌러도 다시 가게 누를 때마다 다른 값이다.
struct DaysReveal: Equatable {
    let photoId: Photo.ID
    let id = UUID()
}

/// 그리드가 화면 가운데로 스크롤해 보여 줄 사진. 누를 때마다 다른 값이다.
struct GridReveal: Equatable {
    let photoId: Photo.ID
    let id = UUID()

    /// `scrollTo`는 날짜와 보이는 영역에서 같은 비율의 자리를 맞춘다. 칸의 가운데가 보이는 영역의 가운데에 오는 비율을 거꾸로 구한다.
    /// `cellMidY`는 날짜의 위 끝에서 잰 칸의 가운데다. 날짜가 보이는 영역보다 길면 비율이 0~1 밖으로 나간다.
    static func anchor(cellMidY: CGFloat, sectionHeight: CGFloat, viewportHeight: CGFloat) -> UnitPoint {
        let room = viewportHeight - sectionHeight
        guard abs(room) >= 1 else { return .top }
        return UnitPoint(x: 0, y: (viewportHeight / 2 - cellMidY) / room)
    }
}

extension PhotoDays {
    /// 날짜별 보기에서 그 사진이 놓이는 날. 목록에 없으면(휴지통에 갔거나 아직 읽지 않음) nil이다.
    func date(of photoId: Photo.ID) -> Date? {
        photos.first { $0.id == photoId }.map { Calendar.gmtDays.startOfDay(for: $0.localClock) }
    }
}

extension DaysScreen.Mode {
    /// 다른 탭에서 사진을 보러 왔을 때의 보기. 달력은 고른 하루만 보여 앞뒤 날의 사진과 견줄 수 없어 월로 바꾼다.
    var revealing: Self { self == .calendar ? .month : self }
}

extension [PhotoGridSection] {
    /// 그 사진이 든 칸의 자리. RAW와 함께 찍은 칸은 RAW로도 찾는다.
    func position(of photoId: Photo.ID) -> (section: Int, cell: Int)? {
        for (section, value) in enumerated() {
            if let cell = value.cells.firstIndex(where: { $0.photos.contains { $0.id == photoId } }) { return (section, cell) }
        }
        return nil
    }
}

extension EnvironmentValues {
    /// 날짜별 탭으로 가서 그 사진을 보여 준다. 날짜별 탭 안에서는 nil이라 버튼이 없다.
    @Entry var showInDays: ((Photo.ID) -> Void)?
}
