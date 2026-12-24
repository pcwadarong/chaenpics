import SwiftUI

/// 사진 앱에서 지우기 전에 서버에서 확인한 장 수를 보이고, 누르면 iOS의 확인창을 거쳐 지운 뒤 결과를 알리는 시트.
/// 지우기 버튼이 시트의 기본 동작이지만, 누르기 전에는 아무것도 지우지 않는다(#15 Q5).
struct DeleteFromLibrarySheet: View {
    let form: DeleteFromLibraryForm

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "사진 앱에서 지우기", isCloseDisabled: form.isSaving, height: .half) {
            if let result = form.result {
                ForEach(result.messages, id: \.self, content: text)
                    .onAppear { AccessibilityNotification.Announcement(result.messages.joined(separator: "\n")).post() }
                wideButton("확인") { dismiss() }
            } else {
                switch form.step {
                case .checking:
                    text("서버에 원본이 있는지 확인하는 중이에요")
                    ProgressView().frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                case let .unchecked(message):
                    ErrorText(message)
                    wideButton("다시 확인하기") { Task { await form.check() } }
                case let .checked(target):
                    checked(target)
                }
            }
        }
        .task { await form.check() }
    }

    @ViewBuilder
    private func checked(_ target: LibraryDeletionTarget) -> some View {
        VStack(spacing: 0) {
            countRow("지울 사진", target.assets.count)
            ForEach(target.keptRows, id: \.reason) { row in
                divider
                countRow(row.reason.text, row.count)
            }
        }
        .background(Theme.Colors.white)
        .outlined()
        if target.assets.isEmpty {
            text("지울 수 있는 사진이 없어요. 서버에 원본이 있다고 확인한 사진만 지워요")
        } else {
            text("서버에 원본이 있다고 방금 확인한 사진만 지워요. 누르면 iOS가 한 번 더 물어봐요")
            text(LibraryDeletionTarget.recentlyDeletedNote)
            text(LibraryDeletionTarget.iCloudNote)
        }
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        if form.isConfirming {
            Button {
                Task { await form.erase() }
            } label: {
                Text(form.isSaving ? "지우는 중" : target.confirmTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
            .disabled(!form.isReady)
        } else if form.isReady {
            // 지우기 버튼이 있던 자리라, 이어서 눌러도 바뀐 장 수를 보지 않고 지우지 않는다.
            wideButton(target.assets.isEmpty ? "다시 확인하기" : "\(target.assets.count.photoCountText)으로 다시 확인하기") {
                Task { await form.check() }
            }
        }
        if !form.isSaving {
            wideButton("남겨 두기") { dismiss() }
        }
    }

    private func wideButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
    }

    private func text(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func countRow(_ title: String, _ count: Int) -> some View {
        OptionRow(title: title) {
            Text(count.photoCountText)
                .font(Theme.Fonts.meta(.xLarge))
                .foregroundStyle(Theme.Colors.ink)
        }
        .accessibilityElement(children: .combine)
    }

    private var divider: some View { Theme.Colors.line.frame(height: Theme.Shape.divider) }
}
