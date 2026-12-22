import SwiftUI

struct TakenDateSheet: View {
    let photo: Photo
    /// 함께 바뀌는 장 수. RAW와 함께 찍은 사진이면 2장이고, 누르기 전에 보여준다.
    let count: Int
    let showShift: () -> Void
    let store: (PhotoEdits.Override<Date>) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: TakenDateForm

    init(
        photo: Photo, count: Int = 1, showShift: @escaping () -> Void,
        store: @escaping (PhotoEdits.Override<Date>) async throws -> Void
    ) {
        self.photo = photo
        self.count = count
        self.showShift = showShift
        self.store = store
        _form = State(initialValue: TakenDateForm(photo: photo))
    }

    /// 여러 장이면 버튼에도 장 수를 넣어, 누르는 것이 그 장 수를 확인하는 일이 되게 한다.
    private var countPrefix: String { count > 1 ? "\(count.photoCountText) 모두 " : "" }

    var body: some View {
        SheetScaffold(title: "날짜 바꾸기", isCloseDisabled: form.isSaving) {
            if count > 1 {
                Text("RAW와 함께 찍은 사진 \(count.photoCountText)의 날짜를 같이 바꿔요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TakenDayPicker(day: $form.day)
                .disabled(!form.canPickDay)
            if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
            Button {
                Task { if await form.save(with: store) { dismiss() } }
            } label: {
                Text(form.isSaving ? "저장하는 중" : "\(countPrefix)이 날짜로 바꾸기")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canSave)
            if photo.takenAtOverride != nil {
                Button {
                    Task { if await form.revert(with: store) { dismiss() } }
                } label: {
                    Text("\(countPrefix)파일 날짜로 되돌리기 · \(DayText.dotted(photo.localDay(of: photo.takenAtOriginal)))")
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
