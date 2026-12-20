import SwiftUI

struct TakenDateSheet: View {
    let photo: Photo
    let showShift: () -> Void
    let store: (PhotoEdits.Override<Date>) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: TakenDateForm

    init(
        photo: Photo, showShift: @escaping () -> Void,
        store: @escaping (PhotoEdits.Override<Date>) async throws -> Void
    ) {
        self.photo = photo
        self.showShift = showShift
        self.store = store
        _form = State(initialValue: TakenDateForm(photo: photo))
    }

    var body: some View {
        SheetScaffold(title: "날짜 바꾸기", isCloseDisabled: form.isSaving) {
            TakenDayPicker(day: $form.day)
                .disabled(!form.canPickDay)
            if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
            Button {
                Task { if await form.save(with: store) { dismiss() } }
            } label: {
                Text(form.isSaving ? "저장하는 중" : "이 날짜로 바꾸기")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canSave)
            if photo.takenAtOverride != nil {
                Button {
                    Task { if await form.revert(with: store) { dismiss() } }
                } label: {
                    Text("파일 날짜로 되돌리기 · \(DayText.dotted(photo.localDay(of: photo.takenAtOriginal)))")
                        // 글자를 크게 하면 한 줄에 다 들어가지 않는다.
                        .lineLimit(nil)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(
                    height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)
                ))
                .disabled(!form.canRevert)
            }
            TimeShiftButton(action: showShift).disabled(!form.canPickDay)
        }
    }
}
