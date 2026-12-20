import SwiftUI

/// 날짜를 고르는 시트와, 거기서 넘어가는 시간 밀기. 무엇을 바꿀지는 날짜를 바꾸러 들어온 대상을 그대로 따른다.
struct DateSheet<DayContent: View>: View {
    let target: TimeShiftTarget
    let shift: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void
    @ViewBuilder let dayContent: (_ showShift: @escaping () -> Void) -> DayContent

    @State private var showsShift = false

    var body: some View {
        if showsShift {
            TimeShiftSheet(target: target, store: shift)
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
