import Foundation

/// 날짜별 보기가 읽는 값. 사진을 찍은 곳의 날짜로 묶는다.
struct PhotoDays: Sendable, PhotoEditable {
    struct Day: Sendable {
        /// 날짜를 GMT로 읽은 값.
        let date: Date
        /// 최근에 찍은 사진이 먼저다.
        let photos: [Photo]
        /// 사진이 아니라 날짜에 남긴 메모. 최근에 쓴 것이 먼저다.
        let memos: [Memo]
    }

    private(set) var photos: [Photo]
    private var memos: [Memo]
    /// 사진이나 메모가 있는 날. 최근 날짜가 먼저다.
    private(set) var days: [Day]

    init(photos: [Photo], memos: [Memo]) {
        self.photos = photos
        self.memos = memos
        days = Self.days(photos: photos, memos: memos)
    }

    var photoCount: Int { photos.count }

    /// 처음 들어왔을 때 보여줄 날.
    var latestDate: Date? { days.first?.date }

    func day(_ date: Date) -> Day {
        days.first { $0.date == date } ?? Day(date: date, photos: [], memos: [])
    }

    /// 이 기간으로 넘어갔을 때 고를 날. 사진이나 메모가 있는 마지막 날이고, 없으면 첫날이다.
    func landingDate(in period: DayPeriod) -> Date {
        days.first { period.contains($0.date) }?.date ?? period.start
    }

    func hasDays(before period: DayPeriod) -> Bool { days.last.map { $0.date < period.start } ?? false }
    func hasDays(after period: DayPeriod) -> Bool { days.first.map { $0.date >= period.end } ?? false }

    /// 한 해는 달마다, 한 달과 한 주는 날마다 머리글을 둔다. `hiding`은 휴지통으로 보내는 중인 사진이다(`BatchSender`).
    func sections(in period: DayPeriod, hiding: Set<Photo.ID> = []) -> [PhotoGridSection] {
        let days = days.filter { period.contains($0.date) }.map { $0.hiding(hiding) }.filter { !$0.photos.isEmpty }
        switch period.unit {
        case .year:
            let daysByMonth = Dictionary(grouping: days) { DayPeriod(.month, containing: $0.date) }
            return daysByMonth.sorted { $0.key.start > $1.key.start }.map { month, days in
                let photos = days.flatMap(\.photos)
                return PhotoGridSection(
                    id: month.title,
                    header: .init(day: "\(month.title) · \(photos.count.photoCountText)", places: ""),
                    cells: PhotoGridCell.cells(photos)
                )
            }
        case .month, .week:
            return days.map(\.section)
        }
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        photos.apply(savedEdits)
        memos.apply(savedEdits)
        days = Self.days(photos: photos, memos: memos)
    }

    private static func days(photos: [Photo], memos: [Memo]) -> [Day] {
        var memosByDay: [Date: [Memo]] = [:]
        for memo in memos.newestFirst {
            guard let date = memo.day else { continue }
            memosByDay[date, default: []].append(memo)
        }
        var photosByDay: [Date: [Photo]] = [:]
        for photo in photos {
            photosByDay[Calendar.gmtDays.startOfDay(for: photo.localClock), default: []].append(photo)
        }
        return Set(photosByDay.keys).union(memosByDay.keys).sorted(by: >).map { date in
            Day(
                date: date,
                photos: (photosByDay[date] ?? []).sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) },
                memos: memosByDay[date] ?? []
            )
        }
    }
}

extension Memo {
    /// 메모를 남긴 날. 날짜를 GMT로 읽은 값이고, 사진 메모면 nil이다.
    var day: Date? { targetKind == .day ? DayText.date(of: targetId) : nil }
}

extension PhotoDays.Day {
    var owner: AttachmentOwner { .day(date.gmtDay) }

    /// 보내는 중인 사진을 뺀 하루. 칸(`section`)은 남은 사진으로 다시 묶는다(`[Photo].hiding`).
    func hiding(_ photoIds: Set<Photo.ID>) -> Self {
        photoIds.isEmpty ? self : Self(date: date, photos: photos.hiding(photoIds), memos: memos)
    }

    /// 달력 칸에 보이는 사진. 즐겨찾기가 먼저이고, 폴더의 대표 사진처럼 최근에 찍은 것을 쓴다.
    var cover: Photo? { photos.first(where: \.favorite) ?? photos.first }

    /// 찍은 순서대로 적은 장소. "애월 · 협재"
    var placeText: String { photos.reversed().placeText }

    /// 날짜와 장소를 머리글에 적은 그리드의 하루.
    var section: PhotoGridSection {
        PhotoGridSection(
            id: date.gmtDay,
            header: .init(day: DayText.withWeekday(date.gmtDay), places: placeText),
            cells: PhotoGridCell.cells(photos)
        )
    }

    /// "10.02 금 · 애월". 해는 위에 적힌 달에 있다.
    var title: String {
        let day = String(DayText.withWeekday(date.gmtDay).dropFirst("2026.".count))
        return placeText.isEmpty ? day : "\(day) · \(placeText)"
    }

    /// VoiceOver가 달력 칸에서 읽는 글. "2026.10.02 금, 사진 12장, 메모 있음"
    var spokenSummary: String {
        let photoText = photos.isEmpty ? "사진 없음" : "사진 \(photos.count.photoCountText)"
        return ([DayText.withWeekday(date.gmtDay), photoText] + (memos.isEmpty ? [] : ["메모 있음"])).joined(separator: ", ")
    }
}
