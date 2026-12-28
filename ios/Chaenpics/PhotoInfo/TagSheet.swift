import SwiftUI

/// 정해둔 태그를 골라 사진 한 장에 붙이고 뗀다. 누르면 바로 저장한다.
/// RAW와 함께 찍은 사진은 묶음의 모든 사진에 같이 붙이고 뗀다. 보이는 태그는 첫 사진(표지)의 것이다.
struct TagSheet: View {
    let photoIds: [Photo.ID]
    let loader: Loader<PhotoLibrary>
    let editor: PhotoEditor

    private var photoId: Photo.ID { photoIds[0] }

    init(photoId: Photo.ID, alsoFor others: [Photo.ID] = [], loader: Loader<PhotoLibrary>, editor: PhotoEditor) {
        photoIds = [photoId] + others.filter { $0 != photoId }
        self.loader = loader
        self.editor = editor
    }

    @State private var isCreating = false
    @State private var form = NewTagForm()

    var body: some View {
        // 만드는 중에 닫으면 실패를 알릴 곳이 없다. 붙이고 떼는 것은 닫은 뒤에도 화면 아래에 알린다.
        SheetScaffold(title: isCreating ? "새 태그" : "태그", isCloseDisabled: form.isSaving) {
            if let library = loader.value,
               let info = library.info(of: photoId, unsavedTags: editor.unsavedTags[photoId] ?? [:]) {
                let selectedIds = Set(info.tags.map(\.id))

                if isCreating {
                    creation(library.tags, selectedIds: selectedIds)
                } else {
                    list(library.tags, selectedIds: selectedIds)
                }
            } else {
                MessageText("사진을 찾을 수 없어요")
            }
        }
    }

    @ViewBuilder
    private func list(_ tags: [Tag], selectedIds: Set<Tag.ID>) -> some View {
        TagGroups(tags: tags) { tag in
            chip(tag, selectedIds: selectedIds) { setTag(tag.id, isOn: !selectedIds.contains(tag.id)) }
        }
        NewTagButton { isCreating = true }
        // 위에 두면 나타날 때 누르던 칩이 밀린다.
        if photoIds.contains(where: editor.failedTagPhotoIds.contains) {
            ErrorText("태그를 저장하지 못했어요. 고른 것은 그대로 있어요")
            Button(action: editor.retryTags) {
                Text("다시 저장").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        }
        if photoIds.contains(where: editor.purgingTagPhotoIds.contains) {
            ErrorText("완전히 지우는 중인 사진이라 태그를 바꿀 수 없어요")
        }
        if photoIds.contains(where: editor.missingTagPhotoIds.contains) {
            ErrorText("고른 태그가 없어져서 저장하지 않았어요")
        }
    }

    private func creation(_ tags: [Tag], selectedIds: Set<Tag.ID>) -> some View {
        NewTagCreation(
            form: form, tags: tags, isPicked: { selectedIds.contains($0.id) }, create: editor.createTag,
            saveTitle: "만들어서 붙이기", pick: pick, cancel: { isCreating = false }
        )
    }

    /// 새로 만들거나 비슷한 태그에서 고른 태그를 붙이고, 붙은 것이 보이는 목록으로 돌아간다. 이미 붙어 있어도 떼지 않는다.
    private func setTag(_ tagId: Tag.ID, isOn: Bool) {
        for photoId in photoIds { editor.setTag(tagId, isOn: isOn, for: photoId) }
    }

    private func pick(_ tag: Tag) {
        setTag(tag.id, isOn: true)
        form = NewTagForm()
        isCreating = false
    }

    private func chip(_ tag: Tag, selectedIds: Set<Tag.ID>, action: @escaping () -> Void) -> some View {
        let isSelected = selectedIds.contains(tag.id)
        return FilterChip(
            title: tag.chipTitle, prominence: isSelected ? .selected : .normal, isSelected: isSelected, action: action
        )
    }
}
