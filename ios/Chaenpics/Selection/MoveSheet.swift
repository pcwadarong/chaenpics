import SwiftUI

/// 고른 사진을 옮길 폴더를 고르는 시트. 추천 폴더, 새 폴더 만들기, 폴더 나무 순서다.
struct MoveSheet: View {
    let form: MoveForm
    let moved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.title, subtitle: form.origin, isCloseDisabled: form.isSaving) {
            if let recommendation = form.recommendation { recommended(recommendation) }
            VStack(alignment: .leading, spacing: 6) {
                NewFolderField(
                    form: form.newFolder, canCreate: { form.canCreateFolder },
                    create: form.createFolder, created: { form.newFolder.name = "" }
                )
                Text(form.creationHint)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
            }
            VStack(spacing: 0) {
                ForEach(form.rows) { row in
                    if row.id != form.rows.first?.id { Theme.Colors.line.frame(height: Theme.Shape.divider) }
                    folderRow(row)
                }
            }
            .outlined()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if form.showsMoveBar, let batch = form.batch {
                BatchBar(
                    batch: batch, errorMessage: form.errorMessage, isSaving: form.isMoving, canSave: form.canMove,
                    savingTitle: "옮기는 중"
                ) { finish(form.startMoving()) }
            }
        }
    }

    private func recommended(_ recommendation: FolderRecommendation) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("추천")
                    .font(Theme.Fonts.meta(11))
                Text(form.recommendedPath ?? recommendation.folder.name)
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
            Button {
                finish(form.startMovingToRecommended())
            } label: {
                Text(
                    form.isMoving && form.destination?.id == recommendation.folder.id
                        ? "옮기는 중" : "\((form.recommendedTarget?.changingPhotos.count ?? 0).photoCountText) 여기로 옮기기"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .primary))
            .disabled(form.destination?.id == recommendation.folder.id ? !form.canMove : !form.canPick)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .outlined(fill: Theme.Colors.accent)
    }

    private func folderRow(_ row: MoveForm.Row) -> some View {
        FolderTreeRow(
            row: row, isPicked: row.folder.id == form.destination?.id, isEnabled: form.canPick,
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
