import SwiftUI

/// 고른 사진의 장 수를 보여주고 확인받는 시트.
struct BatchSheet: View {
    let form: BatchForm
    /// 정하면 확인을 누르는 순간 시트를 닫고 저장을 넘긴다. 저장을 기다리지 않는 화면(정리)이 쓴다.
    var savesLater: ((BatchForm) -> Void)?
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.target.title, isCloseDisabled: form.isSaving, height: .half) {
            if form.hasPhotosToChange {
                Text(form.target.detail)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
            }
        }
        // 반 높이에서 글이 넘쳐도 확인 버튼이 스크롤 아래로 숨지 않게 시트 바닥에 붙인다.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
                if form.isConfirming {
                    Button {
                        if let savesLater {
                            savesLater(form)
                            saved()
                            dismiss()
                            return
                        }
                        Task {
                            guard await form.save() else { return }
                            saved()
                            dismiss()
                        }
                    } label: {
                        Text(form.isSaving ? "저장하는 중" : form.target.confirmTitle).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(OutlineButtonStyle(
                        height: Theme.Spacing.minTouchTarget,
                        prominence: form.target.action == .trash ? .destructive : .selected
                    ))
                    .disabled(!form.isReady)
                } else if form.hasPhotosToChange {
                    // 확인 버튼이 있던 곳이라, 이어서 눌러도 바뀐 장 수를 보지 않고 저장되지 않는다.
                    Button(action: form.confirmAgain) {
                        Text("\(form.target.changingPhotos.count.photoCountText)으로 다시 확인하기").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                }
            }
            .sheetBarStyle()
        }
    }
}
