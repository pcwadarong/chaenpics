import Foundation

/// 날짜나 시간을 한꺼번에 바꾼 기록 하나. `id`로 한 번에 되돌린다.
struct DateChange: Identifiable, Hashable, Sendable {
    enum Action: Hashable, Sendable {
        /// 고른 날짜로 옮겼다. "2026.10.05"
        case day(String)
        /// 사진마다 추천한 날로 옮겼다(정리 탭의 날짜 추천).
        case suggestedDays
        /// 사진마다 같은 만큼 밀었다. 이르게 밀면 음수다.
        case shift(minutes: Int)
    }

    let id: PhotoChange.ID
    /// 롤 전체를 바꿨을 때만 있다. 폴더에서 골라 바꾼 사진에는 없다.
    let rollNo: String?
    let photoIds: Set<Photo.ID>
    let action: Action
}

/// 정보 화면과 시트에 보이는 글.
extension DateChange {
    /// "롤 07의 사진 7장을 모두". 바꾸기 전에 대상과 장 수를 알릴 때 쓴다.
    static func target(rollNo: String?, count: Int) -> String {
        if let rollNo { return "롤 \(rollNo)의 사진 \(count.photoCountText)을 모두" }
        return count == 1 ? "이 사진을" : "사진 \(count.photoCountText)을 모두"
    }

    /// "롤 7장"
    var name: String {
        let countText = photoIds.count.photoCountText
        if rollNo != nil { return "롤 \(countText)" }
        return photoIds.count == 1 ? "이 사진" : "사진 \(countText)"
    }

    /// "롤 7장을 2026.10.03으로 바꿨어요"
    var summary: String {
        switch action {
        case .day(let day): "\(name)을 \(day.withDirection) 바꿨어요"
        case .suggestedDays: "\(name)을 추천한 날로 바꿨어요"
        case .shift(let minutes): "\(name)의 시각을 \(minutes.signedTimeText) 밀었어요"
        }
    }

    /// 되돌리지 못하게 막은 사진에 무슨 일이 있었는지.
    static let laterChange = "날짜나 시간을 또 바꾼"

    var undoTitle: String {
        switch action {
        case .day: rollNo == nil ? "날짜 되돌리기" : "롤 날짜 되돌리기"
        case .suggestedDays: "날짜 되돌리기"
        case .shift: "시간 밀기 되돌리기"
        }
    }

    var undoDetail: String {
        let target = Self.target(rollNo: rollNo, count: photoIds.count)
        return switch action {
        case .day(let day): "\(target) \(day.withDirection) 바꾸기 전의 날짜로 되돌려요"
        case .suggestedDays: "\(target) 추천한 날로 바꾸기 전의 날짜로 되돌려요"
        case .shift(let minutes): "\(target) \(minutes.signedTimeText) 밀기 전의 시각으로 되돌려요"
        }
    }
}
