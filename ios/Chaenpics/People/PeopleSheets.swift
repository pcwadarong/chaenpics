import SwiftUI

/// 얼굴이나 사람의 이름을 정한다. 이미 있는 이름이면 같은 사람인지 묻고, 사진이 바뀌면 장 수를 확인받는다.
///
/// 얼굴은 장 수를 확인받는 자리에서 이름을 붙일 얼굴을 고른다. 처음엔 모두 골라져 있고, 칸을 눌러 뺀다.
/// 얼굴이 하나면(사진 정보에서 누른 얼굴) 고를 것이 없어 격자 없이 그 얼굴만 보이고, 아래 버튼은 같다.
/// 버튼에 고른 얼굴이 나온 사진의 장 수와 이름을 적어("사진 3장에 엄마 이름 붙이기") 누르는 것이 장 수 확인이다
/// (소유자 결정 2026-12-29). 고르는 자리와 확인하는 자리를 나누면 한 번 더 화면이 바뀌어 번거로웠다.
struct NamingSheet: View {
    let model: PeopleModel
    let repository: any PhotoRepository
    /// 합친 뒤에 남은 사람을 알린다.
    var didMerge: (Tag.ID) -> Void = { _ in }

    private let suggestedId: Tag.ID?
    /// "기존 인물" 목록에서 넘어왔으면 목록으로 돌아가는 길.
    private let back: BackButton.Stop?
    /// 고른 사람 없이 이름을 적는 데서 시작했다.
    private let startsWithName: Bool

    @Environment(\.dismiss) private var dismiss
    @State private var form: NamingForm
    /// 이름을 붙일 얼굴. 얼굴이 아닌 것은 비어 있다.
    @State private var picked: Set<Face.ID>
    @State private var isHiding = false
    @State private var hideError: String?
    @FocusState private var isNameFocused: Bool

    /// - `suggested`: 카드가 물은 닮은 사람에 "맞아요"를 눌렀다.
    /// - `existing`: "기존 인물" 목록에서 골랐다.
    /// 둘 다 이름을 다시 묻지 않고 장 수 확인부터 연다. 둘 다 없는 얼굴은 "새 인물"이라 이름을 적는 데서 시작한다.
    init(
        subject: NamingSubject, name: String = "", suggested: Tag? = nil, existing: Tag? = nil,
        back: BackButton.Stop? = nil, model: PeopleModel, repository: any PhotoRepository,
        didMerge: @escaping (Tag.ID) -> Void = { _ in }
    ) {
        self.model = model
        self.repository = repository
        self.didMerge = didMerge
        self.back = back
        suggestedId = suggested?.id
        startsWithName = suggested == nil && existing == nil
        let form = NamingForm(subject: subject, name: name)
        if let chosen = suggested ?? existing { form.chooseExisting(chosen) }
        _form = State(initialValue: form)
        if case .face(let face) = subject { _picked = State(initialValue: face.faceIds) } else { _picked = State(initialValue: []) }
    }

    /// 얼굴의 장 수를 확인받으며 고르는 중인 얼굴 묶음.
    private var pickingFace: UnknownFace? {
        guard case .face(let face) = form.subject, case .confirming = form.step else { return nil }
        return face
    }

    /// 저장할 얼굴. 고른 얼굴만 남긴 묶음이다.
    private var pickedSubject: NamingSubject {
        if case .face(let face) = form.subject { return .face(face.only(picked)) }
        return form.subject
    }

    private var tags: [Tag] { model.loader.value?.tags ?? [] }
    private var kindName: String { form.subject.kind == .pet ? "반려동물" : "사람" }

    private var title: String {
        switch form.subject {
        case .face: startsWithName ? "새 인물" : "이름 붙이기"
        case .person: "이름 바꾸기"
        case .newPet: "반려동물 추가"
        }
    }

    /// 바뀌는 사진의 장 수. 합칠 때는 휴지통에 있는 사진도 바뀐다. 얼굴은 고른 얼굴이 나온 사진만 센다.
    private var count: (all: Int, trashed: Int) {
        switch pickedSubject {
        case .face(let face): (face.photoIds.count, 0)
        case .person(let tag): model.loader.value?.taggedCount(of: tag.id) ?? (0, 0)
        case .newPet: (0, 0)
        }
    }

    var body: some View {
        SheetScaffold(title: title, subtitle: pickingSubtitle, isCloseDisabled: form.saving.isSaving || isHiding, back: back) {
            if let face = pickingFace, face.members.count > 1 {
                FacePicks(
                    members: face.members, picked: $picked, repository: repository, photo: { model.loader.value?.photo($0) }
                )
                // 답을 모르는 실패 뒤에는 같은 요청만 다시 보내서 얼굴을 바꾸지 못한다.
                .disabled(form.saving.isSaving || form.unanswered != nil)
            } else if case .face(let face) = form.subject {
                FaceStrip(face: face, repository: repository, photo: { model.loader.value?.photo($0) })
            }
            switch form.step {
            case .editing: editing
            case .asking(let tag): question(tag)
            case .confirming(let name): if pickingFace == nil { confirmation(name) }
            case .outdated: EmptyView()
            }
            if pickingFace == nil, let errorMessage = form.saving.errorMessage ?? hideError { ErrorText(errorMessage).id(errorMessage) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pickingFace != nil, case .confirming(let name) = form.step { pickingBar(name) }
        }
        // 저장됐는지 모르는 채로 닫았을 수 있어, 저장된 값을 다시 읽는다.
        .onDisappear { if form.saving.errorMessage != nil { model.reload() } }
    }

    @ViewBuilder
    private var editing: some View {
        OutlineTextField(label: "이름", text: $form.name)
            .focused($isNameFocused)
            .submitLabel(.done)
            .onSubmit(submit)
            .disabled(!form.saving.isReady || isHiding)
            .onAppear { isNameFocused = true }
        button(form.saving.isSaving ? "저장하는 중" : "저장", prominence: .selected, action: submit)
            .disabled(!form.canSubmit || isHiding)
        if case .person(let tag) = form.subject { hiding(tag) }
    }

    @ViewBuilder
    private func hiding(_ tag: Tag) -> some View {
        let isHidden = model.loader.value?.isHidden(tag.id) ?? false

        button(isHidden ? "인물 탭에 다시 보이기" : "인물 탭에서 숨기기") { setHidden(!isHidden, tag.id) }
            .disabled(!form.saving.isReady || isHiding)
        if !isHidden {
            Text("숨겨도 사진과 태그는 그대로예요")
                .font(Theme.Fonts.caption)
                .foregroundStyle(Theme.Colors.pencil)
        }
    }

    @ViewBuilder
    private func question(_ tag: Tag) -> some View {
        message("이미 있는 이름이에요. 같은 \(kindName)인가요?")
        if let person = model.loader.value?.person(tag.id) {
            PersonRow(
                name: person.tag.name, photoCount: person.photoCount, photoId: person.facePhotoId, face: person.faceBox,
                repository: repository
            ) {
                if isHidden(tag.id) { MetaBadge(text: "숨김") }
            }
        }
        button("같은 \(kindName)이에요") {
            // 이미 있는 반려동물이라 더할 것이 없다.
            if form.subject == .newPet { dismiss() } else { form.confirmSamePerson() }
        }
        button("다른 \(kindName)이에요") { form.chooseDifferentPerson(among: tags) }
    }

    private var pickingSubtitle: String? {
        guard let face = pickingFace, face.members.count > 1 else { return nil }
        return "\(face.members.count.countText)개 중 \(picked.count.countText)개 골랐어요"
    }

    /// 얼굴을 고르는 자리의 아래 막대. 버튼이 장 수와 이름을 말해 누르는 것이 장 수 확인이다.
    private func pickingBar(_ name: PersonName) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let errorMessage = form.saving.errorMessage { ErrorText(errorMessage).id(errorMessage) }
            if case .existing(let id) = name, isHidden(id) { message("숨긴 \(kindName)이라 저장한 뒤에도 숨겨져 있어요") }
            Button { if form.unanswered != nil { retry() } else { save(name) } } label: {
                Text(form.saving.isSaving ? "저장하는 중" : form.unanswered.map { "사진 \($0.confirmedCount.photoCountText) 다시 시도" } ?? pickingButton(name))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(OutlineButtonStyle(
                height: Theme.Spacing.minTouchTarget, prominence: .selected, typeface: .body(Theme.Fonts.label.weight(.bold))
            ))
            .disabled(!form.saving.isReady || (picked.isEmpty && form.unanswered == nil))
        }
        .sheetBarStyle()
    }

    private func pickingButton(_ name: PersonName) -> String {
        "사진 \(count.all.photoCountText)에 \(personName(name)) 이름 붙이기"
    }

    private func personName(_ name: PersonName) -> String {
        switch name {
        case .new(let name): name
        case .existing(let id): tags.first { $0.id == id }?.name ?? form.name
        }
    }

    @ViewBuilder
    private func confirmation(_ name: PersonName) -> some View {
        message(confirmationText(name))
        if case .existing(let id) = name, isHidden(id) { message("숨긴 \(kindName)이라 저장한 뒤에도 숨겨져 있어요") }
        button(form.saving.isSaving ? "저장하는 중" : confirmationButton(name), prominence: .selected) { save(name) }
            .disabled(!form.saving.isReady)
    }

    private func confirmationText(_ name: PersonName) -> String {
        let countText = count.all.photoCountText + (count.trashed > 0 ? "(휴지통에 있는 \(count.trashed.photoCountText) 포함)" : "")
        switch name {
        case .new(let name): return "이 얼굴이 나온 사진 \(countText)에 ‘\(name)’ 이름을 붙여요"
        case .existing(let id):
            let other = tags.first { $0.id == id }?.name ?? ""
            guard case .person(let tag) = form.subject else { return "이 얼굴이 나온 사진 \(countText)을 \(other)에게 더해요" }
            return "\(tag.name)의 사진 \(countText)을 \(other)에게 합쳐요. 합치면 \(other)만 남아요"
        }
    }

    private func confirmationButton(_ name: PersonName) -> String {
        if case .person = form.subject { return "\(count.all.photoCountText) 합치기" }
        return "\(count.all.photoCountText)에 이름 붙이기"
    }

    private func submit() {
        guard !isHiding, let name = form.submit(among: tags) else { return }
        save(name)
    }

    private func save(_ name: PersonName) {
        // 누른 순간에 보이던 장 수와 고른 얼굴을 보낸다. 뺀 얼굴은 이름이 붙은 뒤 카드에 바로 다음으로 보인다.
        // 물은 사람에 "맞아요"를 눌렀으면 그 사람으로 저장할 때만 뺀 얼굴을 아니라고 적는다. "기존 인물" 목록에서 골랐거나
        // 새 이름을 적었으면 누구인지 답하지 않은 것이라 적지 않는다.
        let confirmedCount = count.all
        let subject = pickedSubject
        var rest = Set<Face.ID>()
        if case .face(let face) = form.subject { rest = face.faceIds.subtracting(picked) }
        let declinesRest = suggestedId.map { name == .existing($0) } ?? false
        Task {
            let faces: Set<Face.ID> = if case .face(let face) = subject { face.faceIds } else { [] }
            let isSaved = await form.save(name, faces: faces, confirmedCount: confirmedCount) {
                try await model.save(
                    subject, as: $0, confirmedCount: confirmedCount, changeId: $1, rest: rest, declinesRest: declinesRest
                )
            }
            if isSaved { finish(name) }
        }
    }

    /// 답을 모르는 채로 실패한 요청을 같은 id, 같은 얼굴로 다시 보낸다.
    private func retry() {
        guard let request = form.unanswered else { return }
        Task { if await form.retry() { finish(request.name) } }
    }

    private func finish(_ name: PersonName) {
        dismiss()
        if case .person = form.subject, case .existing(let id) = name { didMerge(id) }
    }

    private func setHidden(_ isHidden: Bool, _ id: Tag.ID) {
        guard !isHiding else { return }
        isHiding = true
        hideError = nil
        Task {
            do {
                try await model.setHidden(isHidden, person: id)
                dismiss()
            } catch {
                hideError = isHidden ? "숨기지 못했어요. 다시 시도해 주세요" : "다시 보이게 하지 못했어요. 다시 시도해 주세요"
                isHiding = false
            }
        }
    }

    private func isHidden(_ id: Tag.ID) -> Bool { model.loader.value?.isHidden(id) ?? false }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.ink)
    }

    private func button(
        _ title: String, prominence: OutlineButtonStyle.Prominence = .normal, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { Text(title).frame(maxWidth: .infinity) }
            .buttonStyle(OutlineButtonStyle(
                height: Theme.Spacing.minTouchTarget, prominence: prominence,
                typeface: .body(prominence == .selected ? Theme.Fonts.label.weight(.bold) : Theme.Fonts.label)
            ))
    }
}

/// "이 얼굴 누구예요?"의 "기존 인물". 이름 붙은 사람 중 하나를 고르면 이름을 다시 묻지 않고, 장 수를 확인받으며 얼굴을 고르는 데로 넘어간다.
///
/// 얼굴은 시트를 열 때의 묶음으로 정해 둔다. 그사이 카드의 얼굴이 바뀌거나 인물 탭을 다시 읽어도 고르지 않은 얼굴이나
/// 다른 묶음에는 이름이 붙지 않는다. 그 얼굴에 서버에서 이름이 붙었으면 저장할 때 서버가 거절한다(`facesChanged`).
struct ExistingPersonSheet: View {
    /// 누른 순간의 카드 묶음. 이름을 붙일 얼굴은 사람을 고른 다음 장 수를 확인받으며 고른다.
    let face: UnknownFace
    /// 카드가 물은 닮은 사람. 목록 맨 앞에 둔다.
    let suggestedId: Tag.ID?
    /// 사진 정보의 얼굴 시트에서 넘어왔으면 그리로 돌아가는 길.
    var back: BackButton.Stop?
    let model: PeopleModel
    let repository: any PhotoRepository

    @State private var chosen: Tag?

    var body: some View {
        if let chosen {
            NamingSheet(
                subject: .face(face), existing: chosen, back: .init(name: "기존 인물") { self.chosen = nil },
                model: model, repository: repository
            )
            // 다른 사람을 고르면 확인할 이름과 저장 상태를 새로 시작한다.
            .id(chosen.id)
        } else {
            SheetScaffold(title: "기존 인물", back: back) {
                FaceStrip(face: face, repository: repository, photo: { model.loader.value?.photo($0) })
                let candidates = model.loader.value?.namingCandidates(first: suggestedId) ?? []
                if candidates.isEmpty {
                    Text("아직 이름을 붙인 사람이 없어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
                ForEach(candidates) { person in
                    let isHidden = model.loader.value?.isHidden(person.id) ?? false
                    Button { chosen = person.tag } label: {
                        PersonRow(
                            name: person.tag.name, photoCount: person.photoCount, photoId: person.facePhotoId,
                            face: person.faceBox, repository: repository
                        ) {
                            if isHidden { MetaBadge(text: "숨김") }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    // 인물 탭의 타일("엄마, 7장")과 다르게 이름과 장 수를 나눠 읽는다.
                    .accessibilityLabel(person.tag.name)
                    .accessibilityValue(person.photoCount.photoCountText + (isHidden ? ", 숨김" : ""))
                }
            }
        }
    }
}

/// 숨긴 사람과 얼굴을 다시 보이게 한다.
///
/// 이름 붙은 사람은 한 줄씩, 이름 없는 얼굴은 묶음과 상관없이 "이름 없는 얼굴" 한 칸의 격자에 모은다.
/// 같은 사람이 기준값 때문에 여러 묶음으로 나뉘어 숨겨져 있으면 묶음마다 한 줄은 같은 사람이 여러 번 보여서다.
/// 가까운 묶음끼리 이어 두고(`People.hiddenFaces`), 고른 얼굴만 꺼낸다. 처음엔 아무것도 고르지 않는다.
struct HiddenPeopleSheet: View {
    let model: PeopleModel
    let repository: any PhotoRepository

    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var picked: Set<Face.ID> = []

    var body: some View {
        SheetScaffold(title: "숨긴 인물", isCloseDisabled: isSaving) {
            if let errorMessage { ErrorText(errorMessage) }
            if let people = model.loader.value {
                ForEach(people.hiddenPeople) { person in
                    PersonRow(
                        name: person.tag.name, photoCount: person.photoCount, photoId: person.facePhotoId,
                        face: person.faceBox, repository: repository
                    ) {
                        showButton(accessibilityLabel: "\(person.tag.name) 다시 보이기") {
                            try await model.setHidden(false, person: person.id)
                        }
                    }
                }
                if !people.hiddenFaces.isEmpty { unnamed(people.hiddenFaces.flatMap(\.members)) }
                if people.hiddenPeople.isEmpty, people.hiddenFaces.isEmpty {
                    Text("숨긴 인물이 없어요")
                        .font(Theme.Fonts.body)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            }
        }
    }

    private func unnamed(_ members: [UnknownFace.Member]) -> some View {
        // 다시 보이게 했거나 그사이 이름이 붙어 격자에서 빠진 얼굴은 고른 것에서도 뺀다.
        let shown = picked.intersection(members.map(\.id))
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("이름 없는 얼굴")
                    .font(Theme.Fonts.label.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                showButton(accessibilityLabel: "고른 얼굴 다시 보이기") {
                    try await model.show(faces: shown)
                    picked.subtract(shown)
                }
                    .disabled(shown.isEmpty)
            }
            FacePicks(
                members: members, picked: $picked, repository: repository, purpose: "다시 보일 얼굴", dimsUnpicked: false,
                photo: { model.loader.value?.photo($0) }
            )
        }
        .padding(.top, 8)
    }

    private func showButton(accessibilityLabel: String, show: @escaping () async throws -> Void) -> some View {
        Button("다시 보이기") {
            isSaving = true
            errorMessage = nil
            Task {
                do { try await show() } catch { errorMessage = "다시 보이게 하지 못했어요. 다시 시도해 주세요" }
                isSaving = false
            }
        }
        .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
        .accessibilityLabel(accessibilityLabel)
        .disabled(isSaving)
    }
}

private struct PersonRow<Trailing: View>: View {
    let name: String
    let photoCount: Int
    let photoId: Photo.ID?
    let face: FaceBox?
    let repository: any PhotoRepository
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            FaceSquare(photoId: photoId, face: face, repository: repository)
                .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                Text(photoCount.photoCountText)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}
