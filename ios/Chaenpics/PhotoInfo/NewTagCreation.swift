import SwiftUI

/// 태그 목록 아래의 "+ 새 태그". 한 장과 여러 장의 태그 시트가 같이 쓴다.
struct NewTagButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("+ 새 태그").frame(maxWidth: .infinity).accessibilityLabel("새 태그")
        }
        .buttonStyle(OutlineButtonStyle(
            height: Theme.Spacing.minTouchTarget, prominence: .dashed, typeface: .body(Theme.Fonts.label)
        ))
    }
}

/// 새 태그의 이름과 종류를 받아 만든다. 같은 이름이 있으면 그 태그를, 비슷한 이름이 있으면 그것들을 먼저 고를 수 있게 둔다.
/// 만들었거나 고른 태그는 `pick`으로 넘긴다. 붙일지 고를지는 시트가 정한다.
struct NewTagCreation: View {
    @Bindable var form: NewTagForm
    let tags: [Tag]
    let isPicked: (Tag) -> Bool
    let create: (_ name: String, _ kind: Tag.Kind) async throws -> Tag
    /// 만들기 버튼의 글. "만들어서 붙이기"
    let saveTitle: String
    let pick: (Tag) -> Void
    let cancel: () -> Void

    @FocusState private var isNameFocused: Bool

    var body: some View {
        let taken = tags.taken(name: form.name)
        let similar = tags.similar(to: form.name)

        OutlineTextField(label: "새 태그 이름", text: $form.name)
            .focused($isNameFocused)
            .submitLabel(.done)
            .disabled(form.isSaving)
            .onAppear { isNameFocused = true }
        if let taken {
            ErrorText("이미 있는 태그예요")
            pickableChips([taken])
        } else if !similar.isEmpty {
            TagSection(title: "비슷한 태그가 있어요") {
                pickableChips(similar)
            }
        }
        TagSection(title: "종류") {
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
                if let tag = await form.save(with: create) { pick(tag) }
            }
        } label: {
            Text(form.isSaving ? "만드는 중" : similar.isEmpty ? saveTitle : "그래도 \(saveTitle)")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
        .disabled(!form.canSave(in: tags))
        Button(action: cancel) {
            Text("목록에서 고르기").frame(maxWidth: .infinity)
        }
        .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        .disabled(form.isSaving)
    }

    private func pickableChips(_ tags: [Tag]) -> some View {
        TagChips(tags: tags) { tag in
            let isSelected = isPicked(tag)
            FilterChip(title: tag.chipTitle, prominence: isSelected ? .selected : .normal, isSelected: isSelected) { pick(tag) }
        }
        .disabled(form.isSaving)
    }
}
