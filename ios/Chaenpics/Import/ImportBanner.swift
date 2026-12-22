import SwiftUI

/// 폴더 홈의 한 줄. 올리는 중이면 남은 장 수를, 아니면 사진 앱의 새 사진 수를 알린다.
/// 앱을 열 때 수만 세고, "가져오기"를 눌러야 큐에 넣는다(#15 소유자 결정).
struct ImportBanner: View {
    let model: ImportModel
    let open: () -> Void

    @State private var network = NetworkWatch()
    @AppStorage(UploadSettings.wifiOnlyKey) private var wifiOnly = UploadSettings.wifiOnlyDefault

    var body: some View {
        let pending = model.summary.pending
        let fresh = model.newPhotos?.fresh.count ?? 0

        if pending > 0 {
            row(UploadStatus(remaining: pending, wifiOnly: wifiOnly, path: network.path).text, button: "보기") { open() }
        } else if fresh > 0 {
            row("사진 앱에 새 사진 \(fresh.photoCountText)", button: "가져오기") {
                open()
                Task { await model.importNew() }
            }
            .disabled(!model.canAdd)
        }
    }

    private func row(_ message: String, button: String, action: @escaping () -> Void) -> some View {
        AdaptiveStack(spacing: 8) {
            Button(action: open) {
                Text(message)
                    .font(Theme.Fonts.label.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            Button(button, action: action)
                .buttonStyle(OutlineButtonStyle(height: 32, prominence: .primary))
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .background(Theme.Colors.white)
        .outlined()
    }
}
