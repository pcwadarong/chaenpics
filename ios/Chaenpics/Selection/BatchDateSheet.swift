import SwiftUI

/// 고른 사진에 같은 찍은 날을 넣거나 시간을 함께 미는 시트. 롤 날짜처럼 날짜가 먼저 나오고 시간 밀기는 그 아래에서 들어간다.
struct BatchDateSheet: View {
    @Bindable var form: BatchDateForm
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(
            title: form.title, isCloseDisabled: form.picker.isSaving,
            back: form.isShifting ? BackButton.Stop(name: "날짜 바꾸기", action: form.showDay) : nil
        ) {
            if form.isShifting { shift } else { day }
        }
        .batchBar(form.picker) {
            saved()
            dismiss()
        }
    }

    @ViewBuilder
    private var day: some View {
        TakenDayPicker(day: $form.day)
            .disabled(!form.picker.canPick)
        if let notice = form.mergedDaysNotice {
            Text(notice)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
        }
        TimeShiftButton(action: form.showShift)
            .disabled(!form.picker.canPick)
    }

    @ViewBuilder
    private var shift: some View {
        TimeShiftPicker(amount: $form.amount)
            .disabled(!form.picker.canPick)
        if let times = form.sampleTimes { TimeShiftPreview(current: times.current, shifted: times.shifted) }
        if let message = form.picker.clearedMessage { ErrorText(message) }
    }
}
