import SwiftUI

struct TimeShiftSheet: View {
    let store: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void
    /// 날짜 시트에서 넘어왔으면 그리로 돌아가는 길.
    let back: BackButton.Stop?

    @Environment(\.dismiss) private var dismiss
    @State private var form: TimeShiftForm

    init(
        target: TimeShiftTarget, store: @escaping (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void,
        back: BackButton.Stop? = nil
    ) {
        self.store = store
        self.back = back
        _form = State(initialValue: TimeShiftForm(target: target))
    }

    private var countText: String { form.target.photos.count.photoCountText }

    var body: some View {
        SheetScaffold(title: "시간 밀기", isCloseDisabled: form.isSaving, back: back) {
            if form.isConfirming { confirmation } else { picker }
        }
    }

    @ViewBuilder
    private var picker: some View {
        if form.needsConfirmation {
            Text([form.target.rollNo.map { "롤 \($0)" }, countText].compactMap(\.self).joined(separator: " · "))
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.pencil)
        }
        TimeShiftPicker(amount: $form.amount)
            .disabled(!form.canPick)
        TimeShiftPreview(current: form.currentText, shifted: form.shiftedText)
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        if form.needsConfirmation {
            Button(action: form.confirm) {
                Text("이만큼 밀기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canProceed)
        } else {
            saveButton("이만큼 밀기")
        }
    }

    /// 앞 단계의 버튼보다 훨씬 위에 놓인다. 두 번 이어 눌러도 확인까지 눌리지 않는다.
    @ViewBuilder
    private var confirmation: some View {
        Text(
            "\(DateChange.target(rollNo: form.target.rollNo, count: form.target.photos.count)) "
                + "\(form.shift.signedTimeText) 밀어요. 사진 사이의 간격과 순서는 그대로예요"
        )
        .font(Theme.Fonts.body)
        .foregroundStyle(Theme.Colors.ink)
        TimeShiftPreview(current: form.currentText, shifted: form.shiftedText)
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        saveButton("\(countText) 모두 밀기")
        Button(action: form.pickAgain) {
            Text("시간 다시 고르기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        .disabled(!form.canPick)
    }

    private func saveButton(_ title: String) -> some View {
        Button {
            Task { if await form.save(with: store) { dismiss() } }
        } label: {
            Text(form.isSaving ? "저장하는 중" : title).frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canProceed)
    }
}
