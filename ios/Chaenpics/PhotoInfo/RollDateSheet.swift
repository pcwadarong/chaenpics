import SwiftUI

struct RollDateSheet: View {
    let showShift: () -> Void
    let store: (_ day: Date, _ confirmed: FilmRoll) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: RollDateForm

    init(
        photo: Photo, roll: FilmRoll, showShift: @escaping () -> Void,
        store: @escaping (_ day: Date, _ confirmed: FilmRoll) async throws -> Void
    ) {
        self.showShift = showShift
        self.store = store
        _form = State(initialValue: RollDateForm(photo: photo, roll: roll))
    }

    private var countText: String { form.roll.photos.count.photoCountText }

    var body: some View {
        SheetScaffold(title: "롤 날짜 바꾸기", isCloseDisabled: form.isSaving) {
            if form.isConfirming { confirmation } else { picker }
        }
    }

    @ViewBuilder
    private var picker: some View {
        Text("롤 \(form.roll.rollNo) · \(countText)")
            .font(Theme.Fonts.meta())
            .foregroundStyle(Theme.Colors.pencil)
        TakenDayPicker(day: $form.day)
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        Button(action: form.confirm) {
            Text("이 날짜로 바꾸기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canConfirm)
        TimeShiftButton(action: showShift).disabled(!form.canPickAgain)
    }

    /// 앞 단계의 버튼보다 훨씬 위에 놓인다. 두 번 이어 눌러도 확인까지 눌리지 않는다.
    @ViewBuilder
    private var confirmation: some View {
        Text("롤 \(form.roll.rollNo)의 사진 \(countText)을 모두 \(form.dayText)로 바꿔요. 시각은 사진마다 그대로예요")
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
        if let days = form.currentDays {
            Text("지금은 \(days.first)부터 \(days.last)까지 나뉘어 있어요. 하루로 모으면 찍은 순서가 달라질 수 있어요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
        }
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        Button {
            Task { if await form.save(with: store) { dismiss() } }
        } label: {
            Text(form.isSaving ? "저장하는 중" : "\(countText) 모두 바꾸기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canPickAgain)
        Button(action: form.pickAgain) {
            Text("날짜 다시 고르기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        .disabled(!form.canPickAgain)
    }
}
