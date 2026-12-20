import SwiftUI

/// 정해둔 태그를 골라 사진 한 장에 붙이고 뗀다. 누르면 바로 저장한다.
struct TagSheet: View {
    let photoId: Photo.ID
    let loader: Loader<PhotoLibrary>
    let editor: PhotoEditor

    @State private var isCreating = false
    @State private var form = NewTagForm()
    @FocusState private var isNameFocused: Bool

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
        let groups = Dictionary(grouping: tags, by: \.kind.chipOrder).sorted { $0.key < $1.key }.map(\.value)

        ForEach(groups, id: \.[0].kind.groupName) { group in
            section(group[0].kind.groupName) {
                chips(group, selectedIds: selectedIds) { tag in
                    editor.setTag(tag.id, isOn: !selectedIds.contains(tag.id), for: photoId)
                }
            }
        }
        Button {
            isCreating = true
        } label: {
            Text("+ 새 태그").frame(maxWidth: .infinity).accessibilityLabel("새 태그")
        }
        .buttonStyle(OutlineButtonStyle(
            height: Theme.Spacing.minTouchTarget, prominence: .dashed, typeface: .body(Theme.Fonts.label)
        ))
        // 위에 두면 나타날 때 누르던 칩이 밀린다.
        if editor.failedTagPhotoIds.contains(photoId) {
            ErrorText("태그를 저장하지 못했어요. 고른 것은 그대로 있어요")
            Button(action: editor.retryTags) {
                Text("다시 저장").frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        }
        if editor.purgingTagPhotoIds.contains(photoId) {
            ErrorText("완전히 지우는 중인 사진이라 태그를 바꿀 수 없어요")
        }
    }

    @ViewBuilder
    private func creation(_ tags: [Tag], selectedIds: Set<Tag.ID>) -> some View {
        let taken = tags.taken(name: form.name)
        let similar = tags.similar(to: form.name)

        OutlineTextField(label: "새 태그 이름", text: $form.name)
            .focused($isNameFocused)
            .submitLabel(.done)
            .disabled(form.isSaving)
            .onAppear { isNameFocused = true }
        if let taken {
            ErrorText("이미 있는 태그예요")
            chips([taken], selectedIds: selectedIds, action: pick)
        } else if !similar.isEmpty {
            section("비슷한 태그가 있어요") {
                chips(similar, selectedIds: selectedIds, action: pick)
            }
        }
        section("종류") {
            HStack(spacing: 6) {
                ForEach(Tag.Kind.creatable, id: \.self) { kind in
                    FilterChip(
                        title: kind.groupName, prominence: form.kind == kind ? .selected : .normal, isSelected: form.kind == kind
                    ) {
                        form.kind = kind
                    }
                }
            }
            .disabled(form.isSaving)
        }
        Text("새 태그는 임시로 시작해요")
            .font(Theme.Fonts.caption)
            .foregroundStyle(Theme.Colors.pencil)
        if let errorMessage = form.errorMessage { ErrorText(errorMessage) }
        Button {
            Task {
                if let tag = await form.save(with: editor.createTag) { pick(tag) }
            }
        } label: {
            Text(form.isSaving ? "만드는 중" : similar.isEmpty ? "만들어서 붙이기" : "그래도 만들어서 붙이기")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canSave(in: tags))
        Button {
            isCreating = false
        } label: {
            Text("목록에서 고르기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        .disabled(form.isSaving)
    }

    /// 새로 만들거나 비슷한 태그에서 고른 태그를 붙이고, 붙은 것이 보이는 목록으로 돌아간다. 이미 붙어 있어도 떼지 않는다.
    private func pick(_ tag: Tag) {
        editor.setTag(tag.id, isOn: true, for: photoId)
        form = NewTagForm()
        isCreating = false
    }

    private func chips(_ tags: [Tag], selectedIds: Set<Tag.ID>, action: @escaping (Tag) -> Void) -> some View {
        FlowLayout(spacing: 6) {
            ForEach(tags) { tag in
                let isSelected = selectedIds.contains(tag.id)
                FilterChip(title: tag.chipTitle, prominence: isSelected ? .selected : .normal, isSelected: isSelected) {
                    action(tag)
                }
                // 줄 사이의 간격만큼 줄여, 터치 영역은 겹치지 않고 줄은 덜 벌어지게 한다.
                .padding(.vertical, -3)
            }
        }
        .disabled(form.isSaving)
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}
