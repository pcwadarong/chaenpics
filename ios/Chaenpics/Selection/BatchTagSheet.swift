import SwiftUI

/// 고른 사진에 붙이고 뗄 태그를 고르는 시트.
struct BatchTagSheet: View {
    let form: BatchTagForm
    /// 새 태그를 만드는 곳. 태그를 만드는 것은 바로 저장하고, 붙이는 것은 다른 태그처럼 아래 막대에서 장 수를 확인받는다.
    let createTag: (_ name: String, _ kind: Tag.Kind) async throws -> Tag
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isCreating = false
    @State private var newTag = NewTagForm()

    var body: some View {
        // 만드는 중에 닫으면 실패를 알릴 곳이 없다.
        SheetScaffold(title: isCreating ? "새 태그" : form.title, isCloseDisabled: form.picker.isSaving || newTag.isSaving) {
            if isCreating {
                NewTagCreation(
                    form: newTag, tags: form.tags, isPicked: { form.coverage(of: $0) == .all }, create: createTag,
                    saveTitle: "만들어서 고르기", pick: pick, cancel: { isCreating = false }
                )
            } else {
                TagGroups(tags: form.tags, chip: chip)
                NewTagButton { isCreating = true }
                    .disabled(!form.picker.canPick || form.isFull)
                if form.isFull { ErrorText("태그는 한 번에 \(maxTagsPerEdit)개까지 바꿀 수 있어요") }
            }
        }
        .batchBar(form.picker) {
            saved()
            dismiss()
        }
    }

    private func pick(_ tag: Tag) {
        form.pickOn(tag)
        newTag = NewTagForm()
        isCreating = false
    }

    private func chip(_ tag: Tag) -> some View {
        let coverage = form.coverage(of: tag)
        let count = if case .some(let count) = coverage { count } else { 0 }
        return FilterChip(
            title: count > 0 ? "\(tag.chipTitle) · \(count.photoCountText)" : tag.chipTitle,
            spokenTitle: count > 0 ? "\(tag.chipTitle), \(form.picker.photos.count.photoCountText) 중 \(count.photoCountText)" : nil,
            prominence: coverage == .all ? .selected : .normal, isSelected: coverage == .all
        ) {
            form.toggle(tag)
        }
        .disabled(!form.canToggle(tag))
    }
}
