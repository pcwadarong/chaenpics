import SwiftUI

/// 큐에 넣기 전에 몇 장을, 얼마나, 어떤 연결로 올리는지 보이고 확인받는다(AGENTS 0-6).
/// 여기서 누른 "가져오기"가 확인이다. 넣는 사진은 시트를 열 때 센 그대로다.
struct ImportConfirmSheet: View {
    let model: ImportModel
    let confirmation: ImportModel.Confirmation
    /// 넣은 뒤 할 일. 홈에서는 가져오기 화면을 연다.
    var added: () -> Void = {}

    @AppStorage(UploadSettings.wifiOnlyKey) private var wifiOnly = UploadSettings.wifiOnlyDefault
    /// 매번 켜진 채로 연다(#15 Q5). 켜도 지우지는 않고, 다 올라간 뒤 지울 장 수를 보이는 시트를 연다.
    @State private var deleteAfterUpload = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "\(confirmation.assets.count.photoCountText) 가져오기", isCloseDisabled: model.isAdding, height: .half) {
            VStack(spacing: 0) {
                OptionRow(title: "새 사진") { value(confirmation.assets.count.photoCountText) }
                divider
                OptionRow(title: "크기") { value("약 \(confirmation.estimatedBytes.byteText)") }
                divider
                OptionRow(title: "올리는 연결") { value(wifiOnly ? "와이파이에서만" : "셀룰러도 씀") }
                if model.canDeleteFromLibrary {
                    divider
                    OnOffRow(title: "올린 뒤 사진 앱에서 지우기", isOn: $deleteAfterUpload)
                }
            }
            .background(Theme.Colors.white)
            .outlined()
            Text(note)
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.pencil)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task {
                    await model.importConfirmed(confirmation, deleteAfterUpload: model.canDeleteFromLibrary && deleteAfterUpload)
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

    private var note: String {
        let copy = "사진 앱의 사진은 그대로 두고 사본을 올려요. 넣은 뒤 아직 올리기 시작하지 않은 사진은 되돌릴 수 있어요"
        guard model.canDeleteFromLibrary, deleteAfterUpload else { return copy }
        return copy + ". 다 올라가면 서버에 원본이 있는 사진의 수를 보여 주고, 눌러야 사진 앱에서 지워요"
    }

    private func value(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.meta(.xLarge))
            .foregroundStyle(Theme.Colors.ink)
    }

    private var divider: some View {
        Theme.Colors.line.frame(height: Theme.Shape.divider)
    }
}
