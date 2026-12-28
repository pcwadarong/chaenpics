import SwiftUI

/// 바꿀 값을 고르는 시트의 맨 아래에서, 무엇이 몇 장 바뀌는지 보여주고 확인받는 막대.
struct BatchBar: View {
    let batch: BatchForm
    let errorMessage: String?
    let isSaving: Bool
    let canSave: Bool
    var savingTitle = "저장하는 중"
    /// 확인 버튼 앞에 붙는 말("블로그 대기로"). 길면 가운데를 줄이고, 뒤의 장 수는 자르지 않는다.
    var lead: String?
    /// 버튼의 장 수가 곧 확인이라, 일부만 바뀌거나 RAW와 JPEG 짝이 있을 때만 문장으로 알린다.
    var detailOnlyForExceptions = false
    let save: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let errorMessage { ErrorText(errorMessage) }
            if (batch.isConfirming || batch.errorMessage == nil) && !(detailOnlyForExceptions && batch.target.isPlainChange) {
                Text(batch.target.detail)
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.ink)
            }
            if batch.hasPhotosToChange {
                if batch.isConfirming {
                    Button(action: save) {
                        if isSaving {
                            Text(savingTitle).frame(maxWidth: .infinity)
                        } else {
                            confirmLabel.frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                    .disabled(!canSave)
                } else {
                    // 확인 버튼이 있던 곳이라, 이어서 눌러도 바뀐 장 수를 보지 않고 저장되지 않는다.
                    Button(action: batch.confirmAgain) {
                        Text("\(batch.target.changingPhotos.count.photoCountText)으로 다시 확인하기").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                }
            }
        }
        .sheetBarStyle()
    }

    private var confirmLabel: some View {
        HStack(spacing: 0) {
            if let lead {
                Text(lead + " ")
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Text(batch.target.confirmTitle)
                .fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel((lead.map { $0 + " " } ?? "") + batch.target.confirmTitle)
    }
}

extension View {
    /// 시트 맨 아래에 붙여 두는 막대의 여백과 위 테두리.
    func sheetBarStyle() -> some View {
        padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.paper, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
    }

    /// 값을 고르는 시트에 단다. 고른 값이 있을 때만 막대가 나온다.
    func batchBar(_ picker: BatchPicker, saved: @escaping () -> Void) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if let batch = picker.batch {
                BatchBar(
                    batch: batch,
                    errorMessage: picker.errorMessage(uncertain: "이미 바뀌었을 수 있어 다른 값은 고를 수 없어요"),
                    isSaving: picker.isSaving, canSave: picker.canSave
                ) {
                    let saving = picker.startSaving()
                    Task { if await saving?.value == true { saved() } }
                }
            }
        }
    }
}
