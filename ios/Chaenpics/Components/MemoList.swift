import SwiftUI

/// 사진이나 하루의 메모. 눌러서 고치고, 지운 것은 되돌린다. 간격은 바깥의 `VStack`이 정한다.
struct MemoList: View {
    let memos: [Memo]
    let removed: RemovedAttachment?
    /// 이미 외곽선 안에 있으면 시안처럼 글만 둔다.
    let isOutlined: Bool
    /// nil이면 새로 쓴다.
    let edit: (Memo?) -> Void
    let undoRemoval: (RemovedAttachment) -> Void

    var body: some View {
        ForEach(memos) { memo in
            Button {
                edit(memo)
            } label: {
                label(memo)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("두 번 탭하면 고칠 수 있어요")
            .disabled(removed?.undo == .sending)
        }
        // 시안처럼 메모가 있으면 추가 버튼을 두지 않는다. 이어 쓸 것은 그 메모를 고쳐서 쓴다.
        if memos.isEmpty { AddAttachmentButton(title: "메모 추가", removed: removed) { edit(nil) } }
        if let removed { RemovalUndoRow(removed: removed, undo: undoRemoval) }
    }

    @ViewBuilder
    private func label(_ memo: Memo) -> some View {
        let text = Text(memo.body)
            .font(Theme.Fonts.label)
            .foregroundStyle(Theme.Colors.ink)
            .multilineTextAlignment(.leading)
            .lineSpacing(5)
            .fixedSize(horizontal: false, vertical: true)

        if isOutlined {
            text
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(
                    maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget - Theme.Shape.outline * 2,
                    alignment: .leading
                )
                .outlined()
        } else {
            text.frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
        }
    }
}

/// 메모나 링크를 새로 쓰는 버튼.
struct AddAttachmentButton: View {
    let title: String
    let removed: RemovedAttachment?
    let action: () -> Void

    private static let height: CGFloat = 36

    var body: some View {
        Button(action: action) {
            Text("+ \(title)")
                .frame(maxWidth: .infinity)
                .accessibilityLabel(title)
        }
        .buttonStyle(OutlineButtonStyle(height: Self.height, prominence: .dashed, typeface: .body(Theme.Fonts.label)))
        .padding(.vertical, (Self.height - Theme.Spacing.minTouchTarget) / 2)
        // 되돌리는 동안에는 같은 곳의 다음 변경을 막는다. 답이 오는 순서가 바뀌면 나중에 쓴 것이 화면에서 빠진다.
        .disabled(removed?.undo == .sending)
    }
}

/// 지운 메모나 링크를 되돌리는 줄.
struct RemovalUndoRow: View {
    let removed: RemovedAttachment
    let undo: (RemovedAttachment) -> Void

    var body: some View {
        UndoRow(
            message: removed.message, title: removed.undo == .sending ? "되돌리는 중" : "되돌리기",
            spokenTitle: "지운 \(removed.kind.name) 되돌리기", isDisabled: [.sending, .purging].contains(removed.undo)
        ) {
            undo(removed)
        }
        .outlined()
        // 글자만 바뀌면 VoiceOver는 알아채지 못한다.
        .onChange(of: removed.message) { _, message in AccessibilityNotification.Announcement(message).post() }
    }
}

/// 방금 바꾼 것과 되돌리기 버튼.
struct UndoRow: View {
    let message: String
    var title = "되돌리기"
    let spokenTitle: String
    var isDisabled = false
    let action: () -> Void

    var body: some View {
        AdaptiveStack(spacing: 8) {
            Text(message)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
            Spacer(minLength: 0)
            Button(action: action) {
                Text(title).accessibilityLabel(spokenTitle)
            }
            .buttonStyle(OutlineButtonStyle(height: 36))
            .disabled(isDisabled)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
