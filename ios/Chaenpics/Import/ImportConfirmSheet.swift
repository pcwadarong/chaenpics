import SwiftUI

/// 큐에 넣기 전에 몇 장을, 얼마나, 어떤 연결로 올리는지 보이고 확인받는다(AGENTS 0-6).
/// 여기서 누른 "가져오기"가 확인이다. 넣는 사진은 시트를 열 때 센 그대로다.
struct ImportConfirmSheet: View {
    let model: ImportModel
    let confirmation: ImportModel.Confirmation
    /// 넣은 뒤 할 일. 홈에서는 가져오기 화면을 연다.
    var added: () -> Void = {}

    @AppStorage(UploadSettings.wifiOnlyKey) private var wifiOnly = UploadSettings.wifiOnlyDefault
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "\(confirmation.assets.count.photoCountText) 가져오기", isCloseDisabled: model.isAdding) {
            VStack(spacing: 0) {
                OptionRow(title: "새 사진") { value(confirmation.assets.count.photoCountText) }
                divider
                OptionRow(title: "크기") { value("약 \(confirmation.estimatedBytes.byteText)") }
                divider
                OptionRow(title: "올리는 연결") { value(wifiOnly ? "와이파이에서만" : "셀룰러도 씀") }
            }
            .background(Theme.Colors.white)
            .outlined()
            Text("사진 앱의 사진은 그대로 두고 사본을 올려요. 넣은 뒤 아직 올리기 시작하지 않은 사진은 되돌릴 수 있어요")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task {
                    await model.importConfirmed(confirmation)
                    dismiss()
                    added()
                }
            } label: {
                Text(model.isAdding ? "넣는 중" : "가져오기").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
            .disabled(!model.canAdd)
        }
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.meta(15))
            .foregroundStyle(Theme.Colors.ink)
    }

    private var divider: some View {
        Theme.Colors.line.frame(height: Theme.Shape.divider)
    }
}
