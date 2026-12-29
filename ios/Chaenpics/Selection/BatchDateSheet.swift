import SwiftUI

/// 고른 사진에 같은 찍은 날을 넣거나 시간을 함께 미는 시트. 롤 날짜처럼 날짜가 먼저 나오고 시간 밀기는 그 아래에서 들어간다.
struct BatchDateSheet: View {
    @Bindable var form: BatchDateForm
    let repository: any PhotoRepository
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(
            title: form.title, isCloseDisabled: form.picker.isSaving,
            back: form.isShifting || form.isMatching ? BackButton.Stop(name: "날짜 바꾸기", action: form.showDay) : nil
        ) {
            if form.isShifting {
                shift
            } else if form.isMatching {
                ReferenceGrid(form: form, repository: repository)
                    // 그리드는 사진 앱처럼 화면 끝까지 채운다.
                    .padding(.horizontal, -Theme.Spacing.screenMargin)
            } else {
                day
            }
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
        Button(action: form.showMatching) {
            Text("다른 사진 날짜로 맞추기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        .disabled(!form.picker.canPick)
        TimeShiftButton(action: form.showShift)
            .disabled(!form.picker.canPick)
        // 계산이 끝나 나타나도 위의 달력과 버튼이 밀리지 않게 맨 아래에 둔다.
        DateSuggestions(
            targets: form.picker.photos, pickedDay: form.day, isEnabled: form.picker.canPick, repository: repository
        ) { form.day = $0.localClock }
    }

    @ViewBuilder
    private var shift: some View {
        TimeShiftPicker(amount: $form.amount)
            .disabled(!form.picker.canPick)
        if let times = form.sampleTimes { TimeShiftPreview(current: times.current, shifted: times.shifted) }
        if let message = form.picker.clearedMessage { ErrorText(message) }
    }
}

/// 기준 사진을 고르는 날짜별 그리드. 날짜를 바꿀 사진은 고른 모양으로, 누른 기준 사진은 "기준" 이름표로 보이고, 처음에는 그 사진이 가운데 오게 연다.
/// 고르는 막대가 아니라 이 그리드가 사진 목록을 따로 읽어서, 폴더나 검색에서 골라도 모든 날의 사진과 견줄 수 있다.
private struct ReferenceGrid: View {
    let form: BatchDateForm
    let repository: any PhotoRepository

    @State private var loader: Loader<PhotoDays>
    @State private var reveal: GridReveal?

    init(form: BatchDateForm, repository: any PhotoRepository) {
        self.form = form
        self.repository = repository
        _loader = State(initialValue: Loader(editor: form.picker.editor) {
            PhotoDays(photos: try await repository.allPhotos(), memos: [])
        })
        _reveal = State(initialValue: form.picker.photos.first.map { GridReveal(photoId: $0.id) })
    }

    var body: some View {
        LoadableView(loader: loader, failureMessage: "사진을 불러오지 못했어요") { days in
            PhotoGrid(
                sections: days.days.filter { !$0.photos.isEmpty }.map(\.section),
                repository: repository,
                editCount: loader.appliedEditCount,
                actions: .init(open: form.match, toggleStack: { _ in }),
                marked: Set(form.picker.photos.map(\.id)),
                reference: form.referenceId,
                reveal: reveal,
                revealed: { reveal = nil }
            )
        }
    }
}
