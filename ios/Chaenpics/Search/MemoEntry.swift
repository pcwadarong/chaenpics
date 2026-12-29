import Foundation

/// 검색에서 보여 주는 메모 하나.
struct MemoEntry: Identifiable, Sendable {
    let memo: Memo
    /// 사진 메모는 그 사진, 날짜 메모는 달력 칸에 보이는 그날의 대표 사진. 사진이 없는 날이면 nil이다.
    let photo: Photo?
    /// 날짜 메모일 때만 있다.
    let day: Date?

    var id: Memo.ID { memo.id }

    /// 메모 위에 적는 날짜와 장소. 날짜 메모는 "그날 메모 · 2026.10.02"다.
    var caption: String {
        day.map { "그날 메모 · \(DayText.dotted($0.gmtDay))" } ?? photo?.dayAndPlace ?? ""
    }

    /// 최근에 쓴 순서. 휴지통에 있는 사진의 메모는 빠진다.
    static func newestFirst(photos: [Photo], memos: [Memo]) -> [MemoEntry] {
        let photosById = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0) })
        let days = PhotoDays(photos: photos, memos: memos)
        return memos.newestFirst.compactMap { memo in
            if let day = memo.day { return MemoEntry(memo: memo, photo: days.day(day).cover, day: day) }
            guard case .photo(let photoId) = memo.owner, let photo = photosById[photoId] else { return nil }
            return MemoEntry(memo: memo, photo: photo, day: nil)
        }
    }
}
