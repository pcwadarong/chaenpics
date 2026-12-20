import Foundation
import Observation

/// 롤 전체의 찍은 날 시트. 날짜를 고르고, 장 수를 확인한 뒤에만 저장한다.
@MainActor @Observable
final class RollDateForm {
    /// `Photo.localClock`처럼 GMT로 읽는다.
    var day: Date {
        didSet { saving.clearError() }
    }
    private(set) var roll: FilmRoll
    private let saving = ConfirmedSave(
        failureMessage: "날짜를 바꾸지 못했어요. 다시 시도해 주세요",
        purgingMessage: "완전히 지우는 중인 사진이 있어 롤의 날짜를 바꿀 수 없어요"
    )

    init(photo: Photo, roll: FilmRoll) {
        self.roll = roll
        day = photo.localClock
    }

    var isConfirming: Bool { saving.isConfirming }
    var isSaving: Bool { saving.isSaving }
    var errorMessage: String? { saving.errorMessage }

    var dayText: String { DayText.dotted(day.gmtDay) }

    var mergedDaysNotice: String? { roll.photos.mergedDaysNotice }

    var canConfirm: Bool { !isConfirming && canPickAgain && roll.photos.contains { $0.changesDay(to: day) } }

    var canPickAgain: Bool { saving.isReady }

    func confirm() {
        guard canConfirm else { return }
        saving.confirm()
    }

    func pickAgain() { saving.pickAgain() }

    /// 저장했으면 true. 실패하면 고른 날짜를 그대로 두고 이유를 알린다.
    func save(with store: (_ day: Date, _ confirmed: FilmRoll) async throws -> Void) async -> Bool {
        guard isConfirming else { return false }
        return await saving.save { try await store(day, roll) } changedMessage: { error in
            guard let changed = error as? RollChangedError else { return nil }
            defer { roll = changed.roll }
            return .rollChanged(from: roll.photos.count, to: changed.roll.photos.count)
        }
    }
}

extension [Photo] {
    /// 지금 보이는 첫날과 마지막 날. 시각만 남기고 하루로 모으면 앞뒤가 바뀔 수 있어, 여러 날일 때만 알린다.
    private var dayRange: (first: String, last: String)? {
        let days = map { $0.localDay(of: $0.takenAt) }
        guard let first = days.min(), let last = days.max(), first != last else { return nil }
        return (DayText.dotted(first), DayText.dotted(last))
    }

    /// 하루로 모으기 전에 알리는 글.
    var mergedDaysNotice: String? {
        dayRange.map { "지금은 \($0.first)부터 \($0.last)까지 나뉘어 있어요. 하루로 모으면 찍은 순서가 달라질 수 있어요" }
    }
}

extension String {
    /// 확인한 롤과 지금 롤의 사진이 달라 멈췄을 때의 글.
    static func rollChanged(from confirmedCount: Int, to count: Int) -> String {
        confirmedCount == count
            ? "그 사이에 롤의 사진이 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
            : "롤의 사진이 \(confirmedCount.photoCountText)에서 \(count.photoCountText)으로 달라져서 "
                + "아무것도 바꾸지 않았어요. 다시 확인해 주세요"
    }
}
