import SwiftUI

struct TimeShiftSheet: View {
    let store: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var form: TimeShiftForm

    init(
        target: TimeShiftTarget, store: @escaping (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void
    ) {
        self.store = store
        _form = State(initialValue: TimeShiftForm(target: target))
    }

    private var countText: String { form.target.photos.count.photoCountText }

    var body: some View {
        SheetScaffold(title: "시간 밀기", isCloseDisabled: form.isSaving) {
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
        HStack(spacing: 6) {
            direction("+ 늦게", spoken: "늦게", isLater: true)
            direction("− 이르게", spoken: "이르게", isLater: false)
        }
        AdaptiveStack(spacing: dynamicTypeSize.isAccessibilitySize ? 6 : 0) {
            amount("시간", selection: $form.hours, range: TimeShiftForm.hourRange)
            amount("분", selection: $form.minutes, range: 0...59)
        }
        .disabled(!form.canPick)
        preview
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
        preview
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

    private func direction(_ title: String, spoken: String, isLater: Bool) -> some View {
        let isSelected = form.isLater == isLater
        return FilterChip(
            title: title, spokenTitle: spoken, prominence: isSelected ? .selected : .normal, isSelected: isSelected
        ) {
            form.isLater = isLater
        }
        .disabled(!form.canPick)
    }

    /// 글자가 커서 시트를 스크롤해야 하면 휠을 쓰지 않는다. 쓸어 올리던 손가락이 휠을 돌려 고른 시간이 모르는 사이에 바뀐다.
    @ViewBuilder
    private func amount(_ unit: String, selection: Binding<Int>, range: ClosedRange<Int>) -> some View {
        let picker = Picker(unit, selection: selection) {
            ForEach(range, id: \.self) { Text("\($0)\(unit)").tag($0) }
        }
        if dynamicTypeSize.isAccessibilitySize {
            picker
                .pickerStyle(.menu)
                .tint(Theme.Colors.ink)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .outlined()
        } else {
            picker.pickerStyle(.wheel)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 4) {
            previewRow("지금", form.currentText, color: Theme.Colors.pencil)
            previewRow("바꾸면", form.shiftedText, color: Theme.Colors.ink)
        }
    }

    private func previewRow(_ label: String, _ time: String, color: Color) -> some View {
        AdaptiveStack(spacing: 8) {
            Text(label)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Spacer(minLength: 0)
            Text(time)
                .centeredMetaFont(13)
                .foregroundStyle(color)
        }
        .accessibilityElement(children: .combine)
    }
}
