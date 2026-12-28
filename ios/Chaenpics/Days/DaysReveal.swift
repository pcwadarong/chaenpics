import SwiftUI

/// 다른 탭에서 "날짜별에서 보기"를 누른 사진. 같은 사진을 다시 눌러도 다시 가게 누를 때마다 다른 값이다.
struct DaysReveal: Equatable {
    let photoId: Photo.ID
    let id = UUID()
}

/// 다른 탭에서 보러 온 사진을 날짜별 목록에서 찾는다. 받아 둔 목록에 없으면 새로 읽은 뒤 한 번 더 찾고, 그래도 없으면(휴지통에 갔으면) 버린다.
/// 탭을 연 뒤에 생긴 사진이나 막 날짜를 바꾼 사진은 받아 둔 목록에 없거나 옛 날에 있다.
@MainActor
final class RevealSearch {
    /// 아직 찾지 못한 요청.
    private(set) var pending: DaysReveal?
    private let loader: Loader<DaysLibrary>
    /// 이 요청 때문에 시작한 읽기. 끝나기 전에 다시 찾을 때 읽기를 또 시작하지 않는다.
    private var reading: Task<Void, Never>?

    var isReading: Bool { reading != nil }

    init(loader: Loader<DaysLibrary>) {
        self.loader = loader
    }

    /// 새 요청은 옛 요청을 버린다. nil이면 버리기만 한다. 찾으면 `found`를 부른다.
    func start(_ reveal: DaysReveal?, found: @escaping (DaysReveal, Date) -> Void) {
        pending = reveal
        reading = nil
        search(found: found)
    }

    /// 사용자가 직접 다른 날로 가거나, 고르기 시작하거나, 탭을 떠나면 옛 요청은 버린다. 늦게 끝난 읽기가 보던 날을 옮기지 않는다.
    func cancel() {
        pending = nil
        reading = nil
    }

    /// 받아 둔 목록에서 찾는다. 목록이 바뀔 때마다 부른다.
    func search(found: @escaping (DaysReveal, Date) -> Void) {
        guard let reveal = pending else { return }
        // 다른 탭에서 방금 바꾼 날짜는 탭이 나타나며 반영하는데, 그보다 먼저 불릴 수 있어 여기서도 반영한다.
        loader.applySavedEdits()
        guard let days = loader.value?.days else { return }
        if let day = days.date(of: reveal.photoId) {
            show(reveal, day, found: found)
        } else if reading == nil {
            read(for: reveal, found: found)
        }
    }

    /// 이미 읽는 중이어도 새로 읽는다. 앞선 읽기는 요청보다 먼저 시작해 새로 생긴 사진이 없을 수 있다.
    /// 읽기가 실패하거나 취소되면 요청을 남겨, 다음에 목록이 바뀌면 다시 찾고 읽는다.
    private func read(for reveal: DaysReveal, found: @escaping (DaysReveal, Date) -> Void) {
        reading = Task {
            let loadedCount = loader.loadedCount
            await loader.load()
            guard pending == reveal else { return }
            reading = nil
            guard loader.loadedCount > loadedCount, let days = loader.value?.days else { return }
            if let day = days.date(of: reveal.photoId) { show(reveal, day, found: found) } else { pending = nil }
        }
    }

    private func show(_ reveal: DaysReveal, _ day: Date, found: (DaysReveal, Date) -> Void) {
        pending = nil
        reading = nil
        found(reveal, day)
    }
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
