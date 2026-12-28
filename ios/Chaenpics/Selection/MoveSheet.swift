import SwiftUI

/// 고른 사진을 옮길 폴더를 고르는 시트. 추천 폴더와 폴더 나무 순서다.
/// 새 폴더는 "+ 새 폴더"를 눌렀을 때만 들어갈 자리(고른 폴더 바로 아래, 고른 것이 없으면 목록 끝)에 이름 칸을 연다.
struct MoveSheet: View {
    let form: MoveForm
    let moved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.title, subtitle: form.origin, isCloseDisabled: form.isSaving) {
            if let recommendation = form.recommendation { recommended(recommendation) }
            VStack(spacing: 0) {
                let slot = form.showsNewFolder ? form.newFolderSlot : nil
                ForEach(form.rows) { row in
                    if row.id != form.rows.first?.id { divider }
                    folderRow(row)
                    if let slot, slot.after == row.id { newFolderRow(depth: slot.depth) }
                }
                if let slot, slot.after == nil {
                    if !form.rows.isEmpty { divider }
                    newFolderRow(depth: 0)
                }
            }
            .card()
            if !form.showsNewFolder {
                Button { form.startAddingFolder() } label: {
                    Text("+ 새 폴더")
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("새 폴더")
                }
                .buttonStyle(OutlineButtonStyle(
                    height: Theme.Spacing.minTouchTarget, prominence: .dashed, typeface: .body(Theme.Fonts.label)
                ))
                .disabled(!form.canCreateFolder)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if form.showsMoveBar, let batch = form.batch {
                BatchBar(
                    batch: batch, errorMessage: form.errorMessage, isSaving: form.isMoving, canSave: form.canMove,
                    savingTitle: "옮기는 중", lead: form.destinationLead, detailOnlyForExceptions: true
                ) { finish(form.startMoving()) }
            }
        }
    }

    static let maxFieldDepth = 4

    private var divider: some View { Theme.Colors.divider.frame(height: Theme.Shape.divider) }

    /// 새 폴더가 놓일 줄의 이름과 같은 자리에서 시작한다.
    private func newFolderRow(depth: Int) -> some View {
        NewFolderField(
            form: form.newFolder, focusesOnAppear: true, canCreate: { form.canCreateFolder },
            create: form.createFolder, created: { form.newFolder.name = "" },
            focusLost: { if form.newFolder.name.trimmingCharacters(in: .whitespaces).isEmpty { form.stopAddingFolder() } },
            placeHint: form.newFolderParent.map { "\($0.name) 안에 만들어요" } ?? "맨 위에 만들어요",
            close: form.stopAddingFolder
        )
        // 깊은 폴더에서 칸이 좁아지지 않게 네 단까지만 들인다.
        .padding(.leading, CGFloat(min(depth, Self.maxFieldDepth)) * 20 + Theme.Spacing.minTouchTarget)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }

    private func recommended(_ recommendation: FolderRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("추천")
                    .font(Theme.Fonts.meta(.small))
                Text(form.recommendedPath ?? "")
                    .font(Theme.Fonts.symbol.weight(.bold))
                Text(recommendation.reason)
                    .font(Theme.Fonts.caption)
                if let target = form.recommendedTarget, target.changingPhotos.count < target.photos.count {
                    Text(target.detail)
                        .font(Theme.Fonts.caption)
                }
            }
            .foregroundStyle(Theme.Colors.ink)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .accessibilityElement(children: .combine)
            if let error = form.recommendedFolder.errorMessage {
                ErrorText(error)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }
            Button {
                finish(form.startMovingToRecommended())
            } label: {
                Text(form.recommendedButtonTitle).frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
            .disabled(!form.canMoveToRecommended)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(fill: Theme.Colors.accent)
    }

    private func folderRow(_ row: MoveForm.Row) -> some View {
        FolderTreeRow(
            row: row, isPicked: row.folder.id == form.destination?.id, isEnabled: form.canPick,
            isCurrent: row.folder.id == form.currentFolderId,
            toggleExpansion: { form.toggleExpansion(of: row.folder) }, pick: { form.toggle(row.folder) }
        )
    }

    private func finish(_ moving: Task<Bool, Never>?) {
        Task {
            guard await moving?.value == true else { return }
            moved()
            dismiss()
        }
    }
}
