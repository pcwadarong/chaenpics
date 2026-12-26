import SwiftUI

extension View {
    /// 지금 비우기를 묻고, 지운 뒤에 무엇이 남았는지 알리는 iOS 알림창. 글이 한두 줄이라 시트 대신 알림창을 쓴다.
    /// `form`이 생기면 띄우고, 닫으면 nil로 돌린 뒤 `closed`를 부른다.
    func purgeAlert(_ form: Binding<PurgeForm?>, purged: @escaping () -> Void, closed: @escaping () -> Void) -> some View {
        modifier(PurgeAlertPresenter(form: form, purged: purged, closed: closed))
    }
}

private struct PurgeAlertPresenter: ViewModifier {
    @Binding var form: PurgeForm?
    let purged: () -> Void
    let closed: () -> Void

    /// 알림창은 버튼을 누르면 닫힌다. 다음 단계(결과, 다시 확인)는 닫힌 뒤에 다시 띄운다.
    @State private var isPresented = false

    func body(content: Content) -> some View {
        let alert = form?.alert
        content
            .dialogs { anchor in
                anchor.alert(alert?.title ?? "", isPresented: $isPresented, presenting: alert) { alert in
                    switch alert.step {
                    case .confirm:
                        Button(PurgeAlert.purgeTitle, role: .destructive, action: purge)
                        Button("취소", role: .cancel, action: close)
                    case .result:
                        Button("확인", role: .cancel, action: close)
                    case .failure:
                        if form?.canConfirmAgain == true {
                            // 바뀐 장 수를 보지 않고 지우지 않게, 여기서 바로 지우지 않고 확인 알림창으로 돌아간다.
                            Button(PurgeAlert.confirmAgainTitle) {
                                form?.confirmAgain()
                                reopen()
                            }
                        }
                        Button("닫기", role: .cancel, action: close)
                    }
                } message: { alert in
                    Text(alert.message)
                }
            }
            .onChange(of: form.map(ObjectIdentifier.init), initial: true) { isPresented = form?.alert != nil }
    }

    private func purge() {
        guard let form else { return }
        Task {
            if await form.purge() { purged() }
            reopen()
        }
    }

    private func reopen() {
        // 버튼 동작 뒤에 SwiftUI가 isPresented를 false로 돌리므로, 같은 차례에 켜면 덮여 아무것도 뜨지 않는다.
        // 한 차례 뒤에 켜면 앞 알림창이 닫히는 중이어도 SwiftUI가 닫힌 뒤에 띄운다(FolderUITests.testSelectTrashAndUndo).
        Task { isPresented = form?.alert != nil }
    }

    private func close() {
        form = nil
        closed()
    }
}
