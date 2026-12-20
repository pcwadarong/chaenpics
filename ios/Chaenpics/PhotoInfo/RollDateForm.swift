import Foundation
import Observation

/// 롤 전체의 찍은 날 시트. 날짜를 고르고, 장 수를 확인한 뒤에만 저장한다.
@MainActor @Observable
final class RollDateForm {
    /// `Photo.localClock`처럼 GMT로 읽는다.
    var day: Date {
        didSet { if !isPurging { errorMessage = nil } }
    }
    private(set) var roll: FilmRoll
    /// 장 수를 보여주고 확인을 기다리는 중.
    private(set) var isConfirming = false
    private(set) var isSaving = false
    /// 시트가 내려가는 동안에도 버튼이 눌린다. 또 저장하면 기록의 바꾸기 전 값이 이미 바뀐 값이라, 되돌려도 그대로다.
    private var isSaved = false
    private(set) var errorMessage: String?
    /// 완전히 지우는 중인 사진이 섞여 있어 다시 시도해도 바꿀 수 없다.
    private(set) var isPurging = false

    init(photo: Photo, roll: FilmRoll) {
        self.roll = roll
        day = photo.localClock
    }

    var dayText: String { DayText.dotted(day.gmtDay) }

    /// 지금 보이는 첫날과 마지막 날. 시각만 남기고 하루로 모으면 앞뒤가 바뀔 수 있어, 여러 날일 때만 알린다.
    var currentDays: (first: String, last: String)? {
        let days = roll.photos.map { $0.localDay(of: $0.takenAt) }
        guard let first = days.min(), let last = days.max(), first != last else { return nil }
        return (DayText.dotted(first), DayText.dotted(last))
    }

    var canConfirm: Bool { !isConfirming && canPickAgain && roll.photos.contains { $0.changesDay(to: day) } }

    var canPickAgain: Bool { !isSaving && !isSaved && !isPurging }

    func confirm() {
        guard canConfirm else { return }
        errorMessage = nil
        isConfirming = true
    }

    func pickAgain() {
        guard canPickAgain else { return }
        errorMessage = nil
        isConfirming = false
    }

    /// 저장했으면 true. 실패하면 고른 날짜를 그대로 두고 이유를 알린다.
    func save(with store: (_ day: Date, _ confirmed: FilmRoll) async throws -> Void) async -> Bool {
        guard isConfirming, canPickAgain else { return false }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            try await store(day, roll)
            isSaved = true
            return true
        } catch let changed as RollChangedError {
            let confirmedCount = roll.photos.count
            roll = changed.roll
            errorMessage = confirmedCount == roll.photos.count
                ? "그 사이에 롤의 사진이 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
                : "롤의 사진이 \(confirmedCount.photoCountText)에서 \(roll.photos.count.photoCountText)으로 달라져서 "
                    + "아무것도 바꾸지 않았어요. 다시 확인해 주세요"
            // 새 장 수를 읽지 않고 이어서 누르지 않게 앞 단계로 돌아간다.
            isConfirming = false
        } catch PhotoRepositoryError.photoPurging {
            isPurging = true
            errorMessage = "완전히 지우는 중인 사진이 있어 롤의 날짜를 바꿀 수 없어요"
        } catch {
            errorMessage = "날짜를 바꾸지 못했어요. 다시 시도해 주세요"
        }
        return false
    }
}
