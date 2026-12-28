import Foundation
import Observation

/// 고른 사진의 찍은 날이나 밀 시간을 고르는 시트. 시각을 두는 규칙은 롤 날짜와 같다.
@MainActor @Observable
final class BatchDateForm: Identifiable {
    let picker: BatchPicker
    private(set) var isShifting = false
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

    var title: String { "\(picker.photos.count.photoCountText) \(isShifting ? "시간 밀기" : "날짜 바꾸기")" }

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

    /// 시간 밀기에서 날짜로 돌아간다. 고른 날짜와 밀 시간은 둘 다 남겨, 다시 넘어가도 그대로다.
    func showDay() {
        guard picker.canPick else { return }
        isShifting = false
        pickDay()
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
