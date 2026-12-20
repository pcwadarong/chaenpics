import Foundation

/// 여러 장의 날짜나 시간을 한꺼번에 바꾼 기록 하나. `id`로 한 번에 되돌린다.
struct DateChange: Identifiable, Hashable, Sendable {
    enum Action: Hashable, Sendable {
        /// 고른 날짜로 옮겼다. "2026.10.05"
        case day(String)
    }

    let id: PhotoChange.ID
    let rollNo: String
    let photoIds: Set<Photo.ID>
    let action: Action
}

/// 정보 화면과 되돌리기 시트에 보이는 글.
extension DateChange {
    /// "롤 7장"
    var name: String { "롤 \(photoIds.count.photoCountText)" }

    /// "롤 7장을 2026.10.05로 바꿨어요"
    var summary: String {
        switch action {
        case .day(let day): "\(name)을 \(day)로 바꿨어요"
        }
    }

    var undoTitle: String {
        switch action {
        case .day: "롤 날짜 되돌리기"
        }
    }

    var undoDetail: String {
        let target = "롤 \(rollNo)의 사진 \(photoIds.count.photoCountText)을 모두"
        return switch action {
        case .day(let day): "\(target) \(day)로 바꾸기 전의 날짜로 되돌려요"
        }
    }
}
