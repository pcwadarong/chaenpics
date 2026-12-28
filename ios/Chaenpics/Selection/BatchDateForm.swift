import Foundation
import Observation

/// 고른 사진의 찍은 날이나 밀 시간을 고르는 시트. 시각을 두는 규칙은 롤 날짜와 같다.
/// 날짜는 달력에서 고르거나, 날짜별 그리드에서 기준 사진을 눌러 그 사진의 날로 맞춘다.
@MainActor @Observable
final class BatchDateForm: Identifiable {
    let picker: BatchPicker
    private(set) var isShifting = false
    /// 기준 사진을 고르는 그리드를 보이는 중.
    private(set) var isMatching = false
    /// 마지막으로 누른 기준 사진. 누른 순간의 날을 쓰고, 그 뒤 목록을 다시 읽어 기준 사진의 날이 바뀌어도 따라가지 않는다.
    /// 따라가면 확인 막대의 날짜가 사용자가 보지 않은 날로 바뀐다.
    private(set) var referenceId: Photo.ID?
    private var pickedDay: Date
    private var pickedAmount = TimeShiftAmount()

    /// `photos`는 비어 있지 않다.
    init(photos: [Photo], editor: PhotoEditor) {
        picker = BatchPicker(photos: photos, editor: editor)
        pickedDay = photos[0].localClock
        pickDay()
        picker.onCleared = { [weak self] in
            guard let self else { return }
            pickedAmount = TimeShiftAmount(isLater: pickedAmount.isLater)
        }
    }

    var title: String {
        if isMatching { return "기준 사진 고르기" }
        return "\(picker.photos.count.photoCountText) \(isShifting ? "시간 밀기" : "날짜 바꾸기")"
    }

    /// `Photo.localClock`처럼 GMT로 읽는다.
    var day: Date {
        get { pickedDay }
        set {
            guard picker.canPick, newValue.gmtDay != pickedDay.gmtDay else { return }
            pickedDay = newValue
            pickDay()
        }
    }

    var amount: TimeShiftAmount {
        get { pickedAmount }
        set {
            guard picker.canPick, newValue != pickedAmount else { return }
            pickedAmount = newValue
            pickShift()
        }
    }

    func showShift() {
        guard picker.canPick else { return }
        isShifting = true
        pickShift()
    }

    /// 시간 밀기나 기준 사진에서 날짜로 돌아간다. 고른 날짜와 밀 시간은 둘 다 남겨, 다시 넘어가도 그대로다.
    /// 기준 사진으로 고른 날도 달력에 남는다.
    func showDay() {
        guard picker.canPick else { return }
        isShifting = false
        isMatching = false
        pickDay()
    }

    /// 기준 사진을 누르기 전에는 확인 막대를 내린다. 달력에서 고른 날이 남아 있으면 그 날을 확인하는 막대가 그리드 아래에 떠서,
    /// 아직 고르지 않은 날짜로 저장할 수 있다.
    func showMatching() {
        guard picker.canPick else { return }
        isMatching = true
        referenceId = nil
        picker.pick(nil)
    }

    /// 기준 사진의 찍은 곳 날짜로 맞춘다. 시각은 사진마다 그대로다(`Photo.takenAtMoved`).
    /// 고른 사진이 모두 이미 그날이어도 막대를 띄워, 누른 결과로 "이미 그 날짜"를 알린다. 기준이 고른 사진 가운데 하나여도 된다.
    /// 끌어서 고르면 맞는 사진이 섞이기 쉬워서, 그 사진을 기준으로 누르는 것이 자연스럽다.
    func match(to reference: Photo) {
        guard picker.canPick, isMatching else { return }
        referenceId = reference.id
        pickedDay = reference.localClock
        picker.pick(.day(pickedDay))
    }

    /// 모두 이미 그날이면 바꿀 것이 없어 막대를 띄우지 않는다. 시트는 첫 사진의 날짜로 열려서, 고르기 전에 "이미 그날"을 알리게 된다.
    private func pickDay() {
        let changes = picker.photos.contains { $0.localClock.gmtDay != pickedDay.gmtDay }
        picker.pick(changes ? .day(pickedDay) : nil)
    }

    private func pickShift() {
        picker.pick(pickedAmount.total == 0 ? nil : .shift(minutes: pickedAmount.total))
    }

    var mergedDaysNotice: String? { picker.photos.mergedDaysNotice }

    /// 먼저 고른 사진이 몇 시에서 몇 시로 바뀌는지. 고른 사진이 모두 사라졌으면 nil이다.
    var sampleTimes: (current: String, shifted: String)? {
        picker.photos.first.map {
            ($0.localTimeText(of: $0.takenAt), $0.localTimeText(of: $0.takenAt.shifted(byMinutes: pickedAmount.total)))
        }
    }
}
