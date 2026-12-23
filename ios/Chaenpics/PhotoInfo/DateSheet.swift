import SwiftUI

/// 날짜를 고르는 시트와, 거기서 넘어가는 시간 밀기. 무엇을 바꿀지는 날짜를 바꾸러 들어온 대상을 그대로 따른다.
struct DateSheet<DayContent: View>: View {
    /// 날짜 시트의 제목. 시간 밀기의 뒤로 버튼에 붙는다.
    let dayTitle: String
    let target: TimeShiftTarget
    let shift: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void
    @ViewBuilder let dayContent: (_ showShift: @escaping () -> Void) -> DayContent

    @State private var showsShift = false

    var body: some View {
        if showsShift {
            // 돌아가면 날짜 시트를 새로 만들어, 넘어가기 전에 고른 날짜는 남지 않는다. 넘어갈 때 이미 저장하지 않고 두고 온 값이다.
            TimeShiftSheet(target: target, store: shift, back: BackButton.Stop(name: dayTitle) { showsShift = false })
        } else {
            dayContent { showsShift = true }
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
