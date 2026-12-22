import SwiftUI

/// 폴더 홈의 한 줄. 올리는 중이면 남은 장 수를, 아니면 사진 앱의 새 사진 수를 알린다.
/// 앱을 열 때 수만 세고, "가져오기"는 확인 시트를 연다. 시트에서 한 번 더 눌러야 큐에 넣는다(#15 소유자 결정, AGENTS 0-6).
struct ImportBanner: View {
    let model: ImportModel
    let open: () -> Void

    @State private var network = NetworkPathWatch()
    @AppStorage(UploadSettings.wifiOnlyKey) private var wifiOnly = UploadSettings.wifiOnlyDefault
    @State private var confirming: ImportModel.Confirmation?

    var body: some View {
        let pending = model.summary.pending
        let fresh = model.newPhotos?.fresh.count ?? 0

        Group {
            if pending > 0 {
                row(UploadStatus(remaining: pending, wifiOnly: wifiOnly, path: network.path).text, button: "보기") { open() }
            } else if let film = model.filmScans.first {
                // 필름 스캔은 롤 번호와 날짜를 정해야 해서 확인 시트 대신 가져오기 화면을 연다.
                row("필름 스캔 \(film.items.count.photoCountText)이 들어왔어요", button: "보기") { open() }
            } else if fresh > 0 {
                // 넣는 중이거나 큐 파일이 깨졌으면 가져오기만 막는다. 글자를 누르면 화면에서 이유를 볼 수 있다.
                row("사진 앱에 새 사진 \(fresh.photoCountText)", button: "가져오기", isButtonDisabled: !model.canAdd) {
                    confirming = model.confirmation(for: model.newPhotos)
                }
            }
        }
        .sheet(item: $confirming) { ImportConfirmSheet(model: model, confirmation: $0, added: open) }
    }

    private func row(_ message: String, button: String, isButtonDisabled: Bool = false, action: @escaping () -> Void) -> some View {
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
                .disabled(isButtonDisabled)
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .background(Theme.Colors.white)
        .outlined()
    }
}
