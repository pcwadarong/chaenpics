import SwiftUI

/// 고른 사진에 붙이고 뗄 태그를 고르는 시트.
struct BatchTagSheet: View {
    let form: BatchTagForm
    let saved: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: form.title, isCloseDisabled: form.picker.isSaving) {
            TagGroups(tags: form.tags, chip: chip)
            if form.isFull { ErrorText("태그는 한 번에 \(maxTagsPerEdit)개까지 바꿀 수 있어요") }
        }
        .batchBar(form.picker) {
            saved()
            dismiss()
        }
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
