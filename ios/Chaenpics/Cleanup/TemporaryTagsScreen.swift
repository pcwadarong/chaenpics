import SwiftUI

/// 만든 지 30일이 지났는데 5장 미만에 붙은 임시 태그를 모아 지울지 묻는다.
struct TemporaryTagsScreen: View {
    let model: CleanupModel
    let editor: PhotoEditor

    @State private var deletionForm: TagDeletionForm?

    private static let title = "임시 태그"

    var body: some View {
        let uses = model.loader.value?.temporaryTags ?? []

        SubScreen(title: Self.title, meta: "\(uses.count.countText)개") {
            EmptyView()
        } content: {
            LoadableView(loader: model.loader, failureMessage: "태그를 불러오지 못했어요") { contents in
                VStack(alignment: .leading, spacing: 12) {
                    Text("만든 지 30일이 지나도 \(Tag.keepingPhotoCount)장 미만에 붙은 임시 태그예요. 지워도 사진은 그대로예요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    if uses.isEmpty {
                        MessageText("지울지 물을 태그가 없어요")
                    } else {
                        LazyVStack(spacing: 6) {
                            ForEach(uses) { use in row(use, readAt: contents.readAt) }
                        }
                        if uses.count > 1 {
                            Button { deletionForm = TagDeletionForm(uses: uses, editor: editor) } label: {
                                Text("\(uses.count.countText)개 모두 지우기").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
                        }
                    }
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
            }
        }
        .sheet(item: $deletionForm) { form in
            TagDeletionSheet(form: form)
                // 그사이에 바뀌어 지우지 않았으면, 지금 태그를 다시 보여줘야 다시 고를 수 있다.
                .onDisappear { model.reload() }
        }
    }

    private func row(_ use: TagUse, readAt: Date) -> some View {
        let isKeeping = model.keepingTagIds.contains(use.id)
        let meta = [
            use.tag.kind.groupName, use.photoIds.count.photoCountText,
            use.ageText(at: readAt),
        ].compactMap(\.self).joined(separator: " · ")

        return VStack(spacing: 0) {
            // 종류, 장 수, 날을 이름 옆에 두면 폭이 모자라 "만든 지"와 날 수가 갈라진다.
            VStack(alignment: .leading, spacing: 2) {
                Text(use.tag.name).font(Theme.Fonts.label.weight(.bold))
                Text(meta).font(Theme.Fonts.meta())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Theme.Colors.divider.frame(height: Theme.Shape.divider)
            HStack(spacing: 0) {
                rowButton(isKeeping ? "저장하는 중" : "남기기", use: use) { Task { await model.keep(use.tag) } }
                Theme.Colors.divider.frame(width: Theme.Shape.divider)
                rowButton("지우기", use: use, color: Theme.Colors.red) {
                    deletionForm = TagDeletionForm(uses: [use], editor: editor)
                }
            }
            .disabled(isKeeping)
            .opacity(isKeeping ? 0.4 : 1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .card()
    }

    private func rowButton(
        _ title: String, use: TagUse, color: Color = Theme.Colors.ink, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(color)
                .lineLimit(1)
                .shrinksToMinimum(from: .footnote)
                .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                .buttonCellFill()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(use.tag.name), \(use.photoIds.count.photoCountText)")
    }
}

/// 지울 태그와 개수를 보여주고 확인받는 시트.
private struct TagDeletionSheet: View {
    let form: TagDeletionForm

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.title, isCloseDisabled: form.isSaving, height: .half) {
            Text(form.detail)
                .font(Theme.Fonts.body)
                .foregroundStyle(Theme.Colors.ink)
            if form.uses.count > 1 {
                Text(form.uses.map { "\($0.tag.name) · \($0.photoIds.count.photoCountText)" }.joined(separator: "\n"))
                    .font(Theme.Fonts.meta())
                    .foregroundStyle(Theme.Colors.pencil)
            }
            if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
            if form.isConfirming {
                Button {
                    Task { if await form.save() { dismiss() } }
                } label: {
                    Text(form.isSaving ? "지우는 중" : form.confirmTitle).frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
                .disabled(!form.isReady)
            }
        }
    }
}

/// 임시 태그를 지운 뒤 정리 탭 아래에 나오는 되돌리기 알림과 확인 시트.
struct TagDeletionUndoNotice: View {
    let editor: PhotoEditor
    /// 되돌리지 못하게 막은 사진을 알릴 때 쓴다.
    let fileName: (Photo.ID) -> String?

    @State private var undone: TagDeletion?

    var body: some View {
        VStack(spacing: 0) {
            if let deletion = editor.tagDeletions.last {
                SaveNotice(
                    message: deletion.summary, buttonTitle: "되돌리기",
                    action: { undone = deletion }, close: editor.dismissTagDeletions
                )
                .id(deletion.id)
            }
        }
        .sheet(item: $undone) { deletion in
            UndoSheet(
                title: deletion.undoTitle, detail: deletion.undoDetail, count: deletion.photoIds.count,
                laterChange: TagDeletion.laterChange, fileName: fileName
            ) {
                try await editor.undo(deletion)
            }
        }
    }
}

extension TagUse {
    /// 만든 날을 1일째로 센 날. 지난 날 수로 쓰면 30일 반이 "30일"로 보여 "30일이 지나도"와 어긋난다.
    /// 흐른 시간으로 세서 기기의 시간대와 상관없다.
    func ageText(at now: Date) -> String? {
        tag.createdAt.map { "만든 지 \((Int(now.timeIntervalSince($0) / (24 * 60 * 60)) + 1).countText)일째" }
    }
}
