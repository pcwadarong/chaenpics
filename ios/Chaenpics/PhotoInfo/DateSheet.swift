import SwiftUI

/// 날짜를 고르는 시트와, 거기서 넘어가는 시간 밀기. 무엇을 바꿀지는 날짜를 바꾸러 들어온 대상을 그대로 따른다.
/// 두 단계의 폼을 여기서 쥐어, 시간 밀기에 다녀와도 고른 날짜와 밀 시간이 남는다. 고른 사진의 날짜 시트와 같다.
struct DateSheet<DayForm: AnyObject, DayContent: View>: View {
    /// 날짜 시트의 제목. 시간 밀기의 뒤로 버튼에 붙는다.
    let dayTitle: String
    let shift: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void
    let dayContent: (_ form: DayForm, _ showShift: @escaping () -> Void) -> DayContent

    @State private var dayForm: DayForm
    @State private var shiftForm: TimeShiftForm
    @State private var showsShift = false

    init(
        dayTitle: String, dayForm: DayForm, target: TimeShiftTarget,
        shift: @escaping (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void,
        @ViewBuilder dayContent: @escaping (_ form: DayForm, _ showShift: @escaping () -> Void) -> DayContent
    ) {
        self.dayTitle = dayTitle
        self.shift = shift
        self.dayContent = dayContent
        _dayForm = State(initialValue: dayForm)
        _shiftForm = State(initialValue: TimeShiftForm(target: target))
    }

    var body: some View {
        if showsShift {
            TimeShiftSheet(form: shiftForm, store: shift, back: BackButton.Stop(name: dayTitle) {
                // 장 수 확인까지 갔다 돌아왔으면, 다시 넘어올 때는 시간을 고르는 데서 시작한다. 저장하지 못한 안내는 남긴다.
                shiftForm.leaveConfirmation()
                showsShift = false
            })
        } else {
            dayContent(dayForm) { showsShift = true }
        }
    }
}

/// 날짜를 고르는 시트 맨 아래에서 시간 밀기로 넘어가는 버튼.
struct TimeShiftButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("시간 밀기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
    }
}
