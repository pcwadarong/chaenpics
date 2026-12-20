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
        .safeAreaInset(edge: .bottom, spacing: 0) { if form.showsMoveBar { moveBar } }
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
        let isPicked = row.folder.id == form.destination?.id

        return HStack(spacing: 0) {
            Group {
                if let isExpanded = row.isExpanded {
                    Button { form.toggleExpansion(of: row.folder) } label: {
                        Text(isExpanded ? "▾" : "▸")
                            .centeredMetaFont(11)
                            .foregroundStyle(Theme.Colors.pencil)
                            .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                            .contentShape(.rect)
                            .accessibilityLabel("\(row.folder.name) \(isExpanded ? "접기" : "펼치기")")
                    }
                } else {
                    Color.clear.frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 20)
            Button { form.toggle(row.folder) } label: {
                HStack(spacing: 8) {
                    Text(row.folder.name)
                        .font(Theme.Fonts.body.weight(isPicked ? .bold : .regular))
                        .foregroundStyle(Theme.Colors.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(row.photoCount.countText)
                        .centeredMetaFont(11)
                        .foregroundStyle(Theme.Colors.pencil)
                }
                .lineLimit(1)
                .padding(.trailing, 12)
                .frame(minHeight: Theme.Spacing.minTouchTarget)
                .contentShape(.rect)
            }
            .disabled(!form.canPick)
            .accessibilityLabel("\(row.folder.name), \(row.photoCount.photoCountText)")
            .accessibilityAddTraits(isPicked ? .isSelected : [])
        }
        .buttonStyle(.plain)
        .background(isPicked ? Theme.Colors.line.opacity(0.5) : Theme.Colors.white)
    }

    @ViewBuilder
    private var moveBar: some View {
        if let batch = form.batch {
            VStack(alignment: .leading, spacing: 10) {
                if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
                if batch.isConfirming || batch.errorMessage == nil {
                    Text(batch.target.detail)
                        .font(Theme.Fonts.label)
                        .foregroundStyle(Theme.Colors.ink)
                }
                if batch.hasPhotosToChange {
                    if batch.isConfirming {
                        Button {
                            finish(form.startMoving())
                        } label: {
                            Text(form.isMoving ? "옮기는 중" : batch.target.confirmTitle).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                        .disabled(!form.canMove)
                    } else {
                        // 확인 버튼이 있던 곳이라, 이어서 눌러도 바뀐 장 수를 보지 않고 옮기지 않는다.
                        Button(action: batch.confirmAgain) {
                            Text("\(batch.target.changingPhotos.count.photoCountText)으로 다시 확인하기").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.paper, ignoresSafeAreaEdges: .bottom)
            .overlay(alignment: .top) { Theme.Colors.ink.frame(height: Theme.Shape.outline) }
        }
    }

    private func finish(_ moving: Task<Bool, Never>?) {
        Task {
            guard await moving?.value == true else { return }
            moved()
            dismiss()
        }
    }
}
