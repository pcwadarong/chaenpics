import SwiftUI

struct TakenDateSheet: View {
    let photo: Photo
    let store: (PhotoEdits.Override<Date>) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var form: TakenDateForm

    init(photo: Photo, store: @escaping (PhotoEdits.Override<Date>) async throws -> Void) {
        self.photo = photo
        self.store = store
        _form = State(initialValue: TakenDateForm(photo: photo))
    }

    var body: some View {
        SheetScaffold(title: "날짜 바꾸기", isCloseDisabled: form.isSaving) {
            DatePicker("찍은 날", selection: $form.day, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .tint(Theme.Colors.ink)
                // 폰이 어느 나라에 있든 찍은 곳의 날짜를 고른다.
                .environment(\.timeZone, .gmt)
                .environment(\.calendar, Self.calendar)
                .environment(\.locale, Locale(identifier: "ko_KR"))
                .disabled(!form.canPickDay)
            if let errorMessage = form.errorMessage {
                Text(errorMessage)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
            Button {
                Task { finish(await form.save(with: store)) }
            } label: {
                Text(form.isSaving ? "저장하는 중" : "이 날짜로 바꾸기")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
            .disabled(!form.canSave)
            if photo.takenAtOverride != nil {
                Button {
                    Task { finish(await form.revert(with: store)) }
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
        }
    }

    private func finish(_ isSaved: Bool) {
        if isSaved {
            dismiss()
        } else if let errorMessage = form.errorMessage {
            // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
            AccessibilityNotification.Announcement(errorMessage).post()
        }
    }

    private static let calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}
