import SwiftUI

enum PeopleRoute: Hashable {
    /// 타일에서 여는 연결 보기. 합친 뒤에 남은 사람을 열 때는 `mergeCount`가 달라서, 같은 사람이어도 새 화면이 된다.
    case person(Tag.ID, mergeCount: Int = 0)
    /// 사진 정보의 태그에서 여는 연결 보기.
    case tag(Tag.ID)
    case photo(Photo.ID, in: [Photo.ID], from: String)
}

struct PeopleScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @State private var path: [PeopleRoute] = []
    @State private var mergeCount = 0
    @State private var model: PeopleModel

    init(repository: any PhotoRepository, editor: PhotoEditor, rejections: NameSuggestionRejections = .standard) {
        self.repository = repository
        self.editor = editor
        _model = State(initialValue: PeopleModel(repository: repository, editor: editor, rejections: rejections))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                PeopleHome(model: model, repository: repository)
                    .screenTint()
                    // 막대는 숨겨도 제목은 남긴다. 들어간 화면의 뒤로 버튼과 길게 눌러 고르는 목록에 이 이름이 나온다.
                    .navigationTitle(AppTab.people.label)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: PeopleRoute.self) { route in
                        destination(for: route).screenTint()
                    }
            }
            .barTint()
            // 사진 칸과 사진 화면이 같은 이름표를 써서, 사진 화면이 칸에서 커져 나오고 보던 사진의 칸으로 돌아간다.
            .photoZoomNamespace()
            // 화면 위에 떠서 뒤의 사진이 보이고 눌린다. 탭 막대나 사진 화면의 아래 막대 위에 놓인다.
            .floatingNotices {
                SaveNotices(editor: editor)
                // 사진 화면의 삭제는 어느 탭에서나 열린다. 휴지통으로 보낸 뒤 되돌리기가 이 탭에도 있어야 한다.
                BatchUndoNotice(editor: editor)
                // 사진 화면에서 대표를 바꾸거나 묶음에서 뺀 것도 되돌릴 수 있게 둔다.
                SimilarNotices(editor: editor)
                RejectionUndoNotice(model: model)
                if let failure = model.unnameFailure {
                    SaveNotice(message: failure, buttonTitle: "확인") { model.closeUnnameFailure() }
                }
                if let change = editor.personChanges.last {
                    UndoNotice(
                        editor: editor, id: change.id, kind: .person, message: summary(of: change),
                        prompt: UndoPrompt(
                            title: change.isUnname ? "이름 떼기 되돌리기" : change.merged == nil ? "이름 붙이기 되돌리기" : "합치기 되돌리기",
                            detail: undoDetail(of: change), count: change.photoCount, laterChange: "태그를 바꾼",
                            fileName: { model.loader.value?.fileName(of: $0) }
                        ) { try await model.undo(change) }
                    ) { editor.expirePersonChange(change.id) }
                    // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 주고, 처음부터 다시 센다.
                    .id(change.id)
                }
            }
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
        // 휴지통에서 꺼낸 사진의 얼굴은 닮은 사람과 아직 재지 않았다. 이름 붙이기를 기다리지 않고 바로 잰다.
        .onChange(of: model.loader.appliedEditCount) { model.remeasure() }
    }

    private func summary(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
        if change.isUnname {
            let count = change.photoCount
            return count == 0 ? "\(name) · 얼굴에서 이름을 뗐어요" : "\(name) · 사진 \(count.photoCountText)에서 뗐어요"
        }
        return change.merged.map { "\($0.name) → \(name) · 합쳤어요" } ?? "\(name) · 얼굴에 이름을 붙였어요"
    }

    private func undoDetail(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
        if change.isUnname {
            // 얼굴 쪽을 먼저 되돌렸으면 남은 것은 태그만 뗀 사진이다.
            let hasFaces = change.hasFacePart && !change.faceIds.isEmpty
            if change.photoCount == 0 { return "얼굴에 \(name) 이름을 다시 붙여요" }
            let lead = "사진 \(change.photoCount.photoCountText)에 \(name) 태그를 다시 붙"
            return hasFaces ? "\(lead)이고, 얼굴에도 이름을 다시 붙여요" : "\(lead)여요"
        }
        let countText = change.photoIds.count.photoCountText
        if let merged = change.merged {
            return "사진 \(countText)을 \(name)에게 합치기 전으로 돌려요. \(merged.name) 이름도 다시 생겨요"
        }
        return change.photoIds.isEmpty
            ? "얼굴을 다시 이름 없는 얼굴로 돌려요. 사진의 태그는 그대로예요"
            : "사진 \(countText)에서 \(name) 태그를 떼고, 얼굴을 다시 이름 없는 얼굴로 돌려요"
    }

    @ViewBuilder
    private func destination(for route: PeopleRoute) -> some View {
        switch route {
        case .person(let id, _):
            connections(of: id)
                // 같은 깊이에서 경로만 바뀌면 앞 화면에서 옮겨 둔 가운데가 남는다.
                .id(route)
        case .tag(let id): connections(of: id)
        case .photo(let id, let photoIds, let origin):
            PhotoScreen(photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor)
        }
    }

    private func connections(of id: Tag.ID) -> some View {
        ConnectionsScreen(
            tagId: id, model: model, repository: repository,
            open: { path.append(.photo($0, in: $1, from: $2)) },
            // 합치면 보던 사람이 없어져서 남은 사람으로 바꿔 연다.
            didMerge: {
                mergeCount += 1
                path = [.person($0, mergeCount: mergeCount)]
            }
        )
    }
}

private struct PeopleHome: View {
    private enum Sheet: Identifiable {
        /// 얼굴은 고른 것만 남긴 묶음이고, `rest`는 묶음에서 뺀 얼굴이다. 둘 다 누른 순간의 값으로 정해 두어,
        /// 시트를 연 사이 카드의 얼굴이 바뀌어도 시트는 고른 얼굴에만 이름을 붙인다.
        case newPerson(UnknownFace, rest: Set<Face.ID>)
        /// `suggested`는 카드가 물은 닮은 사람이고 목록 맨 앞에 둔다.
        case existingPerson(UnknownFace, rest: Set<Face.ID>, suggested: Tag.ID?)
        /// "엄마예요?"에 "맞아요"를 눌렀다. 묶음에서 뺀 얼굴(`rest`)은 그 사람이 아니라고 답한 것이다.
        case suggested(UnknownFace, Tag, rest: Set<Face.ID>)
        case newPet, hidden

        var id: String {
            switch self {
            case .newPerson(let face, _): "\(face.faceIds.sorted()) new"
            case .existingPerson(let face, _, _): "\(face.faceIds.sorted()) existing"
            case .suggested(let face, let tag, _): "\(face.faceIds.sorted()) suggested \(tag.id)"
            case .newPet: "newPet"
            case .hidden: "hidden"
            }
        }
    }

    let model: PeopleModel
    let repository: any PhotoRepository

    @State private var sheet: Sheet?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                TabHeader(tab: .people)
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                LoadableView(loader: model.loader, failureMessage: "인물을 불러오지 못했어요") { people in
                    loaded(people)
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                }
            }
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .refreshesLibrary()
        .background(SwipeBackEnabler())
        .screenBackground()
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .newPerson(let face, let rest):
                NamingSheet(subject: .face(face), rest: rest, model: model, repository: repository)
            case .existingPerson(let face, let rest, let suggested):
                ExistingPersonSheet(face: face, rest: rest, suggestedId: suggested, model: model, repository: repository)
            case .suggested(let face, let tag, let rest):
                NamingSheet(subject: .face(face), suggested: tag, rest: rest, model: model, repository: repository)
            case .newPet: NamingSheet(subject: .newPet, model: model, repository: repository)
            case .hidden: HiddenPeopleSheet(model: model, repository: repository)
            }
        }
    }

    private func loaded(_ people: People) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text([
                "사람 \(people.persons.count.countText)", "반려동물 \(people.pets.count.countText)",
                "모르는 얼굴 \(people.unknownFaces.count.countText)",
            ].joined(separator: " · "))
                .font(Theme.Fonts.meta())
                .foregroundStyle(Theme.Colors.pencil)
            if let face = people.unknownFaces.first {
                let suggestion = people.suggestion(for: face)
                UnknownFaceCard(
                    face: face, suggestion: suggestion, hasPeople: !people.namingCandidates().isEmpty, repository: repository,
                    photo: { model.loader.value?.photo($0) },
                    hide: { try await model.setHidden(true, face: face) },
                    accept: { tag, picked in
                        sheet = .suggested(face.only(picked), tag, rest: face.faceIds.subtracting(picked))
                    },
                    reject: { model.rejectSuggestion($0, for: face) },
                    pickExisting: { picked in
                        sheet = .existingPerson(face.only(picked), rest: face.faceIds.subtracting(picked), suggested: suggestion?.id)
                    }
                ) { picked in
                    sheet = .newPerson(face.only(picked), rest: face.faceIds.subtracting(picked))
                }
                // 앞의 얼굴에 쓰던 이름과 고른 얼굴이 다음 묶음에 남지 않게 새로 만든다.
                // 몇 개만 이름을 붙이면 남은 얼굴이 같은 id로 다시 올 수 있어 얼굴 전체로 가른다.
                .id(face.faceIds)
                .padding(.top, 16)
            }
            sectionTitle("사람")
            if people.persons.isEmpty {
                Text("아직 이름을 붙인 사람이 없어요")
                    .font(Theme.Fonts.label)
                    .foregroundStyle(Theme.Colors.pencil)
            } else {
                tiles { ForEach(people.persons, content: tile) }
            }
            sectionTitle("반려동물")
            tiles {
                ForEach(people.pets, content: tile)
                addPetButton
            }
            // 같은 사람이 여러 묶음으로 나뉘어 숨겨져 있을 수 있어 몇 명인지는 적지 않는다.
            if !people.hiddenPeople.isEmpty || !people.hiddenFaces.isEmpty {
                Button("숨긴 인물") { sheet = .hidden }
                    .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
                    .padding(.top, 20)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(Theme.Fonts.label.weight(.bold))
            .foregroundStyle(Theme.Colors.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 20)
            .padding(.bottom, 8)
    }

    private func tiles(@ViewBuilder content: () -> some View) -> some View {
        LazyVGrid(
            columns: Array(
                repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: dynamicTypeSize.isAccessibilitySize ? 2 : 5
            ),
            spacing: 12, content: content
        )
    }

    private func tile(_ person: Person) -> some View {
        NavigationLink(value: PeopleRoute.person(person.id)) {
            VStack(alignment: .leading, spacing: 4) {
                FaceSquare(photoId: person.facePhotoId, face: person.faceBox, repository: repository)
                    .frame(height: FaceSquare.tileHeight)
                Text(person.tag.name)
                    .font(Theme.Fonts.caption.weight(.medium))
                    .foregroundStyle(Theme.Colors.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(person.photoCount.countText)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(person.tag.name), \(person.photoCount.photoCountText)")
    }

    private var addPetButton: some View {
        Button {
            sheet = .newPet
        } label: {
            Text("+").frame(maxWidth: .infinity).accessibilityLabel("반려동물 추가")
        }
        .buttonStyle(OutlineButtonStyle(
            height: FaceSquare.tileHeight, horizontalPadding: 0, prominence: .dashed, typeface: .body(Theme.Fonts.sheetTitle)
        ))
    }
}

/// 이름 없는 얼굴 하나. "기존 인물"은 이름 붙은 사람을 고르는 시트, "새 인물"은 이름을 적는 시트를 열고,
/// 둘 다 장 수를 확인받은 뒤에 붙인다.
private struct UnknownFaceCard: View {
    let face: UnknownFace
    /// 이 얼굴이 닮은, 이름 붙은 사람. 물어보기만 하고 "맞아요"를 눌러도 장 수를 확인받은 뒤에 붙인다.
    let suggestion: Person?
    /// 고를 사람이 있는지. 없으면 "기존 인물"을 누를 수 없고 "새 인물"로만 붙인다.
    let hasPeople: Bool
    let repository: any PhotoRepository
    /// 얼굴을 크게 볼 때 원본을 받을 사진 정보(`FacePicks.photo`).
    let photo: (Photo.ID) -> Photo?
    let hide: () async throws -> Void
    let accept: (Tag, _ picked: Set<Face.ID>) -> Void
    let reject: (Tag.ID) -> Void
    let pickExisting: (_ picked: Set<Face.ID>) -> Void
    let create: (_ picked: Set<Face.ID>) -> Void

    /// 이름을 붙일 얼굴. 처음엔 모두 골라져 있고, 누르면 빠진다.
    @State private var picked: Set<Face.ID>
    @State private var isPickingAll = false
    @State private var isHiding = false
    @State private var errorMessage: String?
    /// 앞의 얼굴을 숨기면 같은 자리에 다음 얼굴이 온다. 두 번 누른 손가락이 다음 얼굴까지 숨기지 않게 잠깐 받지 않는다.
    @State private var acceptsTouch = false

    init(
        face: UnknownFace, suggestion: Person?, hasPeople: Bool, repository: any PhotoRepository,
        photo: @escaping (Photo.ID) -> Photo?, hide: @escaping () async throws -> Void, accept: @escaping (Tag, Set<Face.ID>) -> Void,
        reject: @escaping (Tag.ID) -> Void, pickExisting: @escaping (Set<Face.ID>) -> Void,
        create: @escaping (Set<Face.ID>) -> Void
    ) {
        self.face = face
        self.suggestion = suggestion
        self.hasPeople = hasPeople
        self.repository = repository
        self.photo = photo
        self.hide = hide
        self.accept = accept
        self.reject = reject
        self.pickExisting = pickExisting
        self.create = create
        _picked = State(initialValue: face.faceIds)
    }

    /// 얼굴이 하나면 고를 것이 없다.
    private var isPickable: Bool { face.members.count > 1 }
    private var canName: Bool { !isHiding && !picked.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveStack(spacing: 8) {
                Text("이 얼굴 누구예요?")
                    .font(Theme.Fonts.body.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                // 고른 얼굴이 나온 사진만 센다. 이름을 붙이면 확인할 장 수와 같다.
                Text("사진 \(face.only(picked).photoIds.count.photoCountText)")
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.ink)
            }
            if isPickable {
                FacePicks(
                    members: face.members, picked: $picked, repository: repository, limit: FaceStrip.count,
                    showAll: { isPickingAll = true }, photo: photo
                )
                if picked.isEmpty {
                    Text("이름을 붙일 얼굴을 하나 이상 골라 주세요")
                        .font(Theme.Fonts.caption)
                        .foregroundStyle(Theme.Colors.pencil)
                }
            } else {
                FaceStrip(face: face, repository: repository)
            }
            if let suggestion { asking(suggestion) }
            AdaptiveStack(spacing: 6) {
                Button { pickExisting(picked) } label: { Text("기존 인물").frame(maxWidth: .infinity) }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .selected))
                    .disabled(!canName || !hasPeople)
                Button { create(picked) } label: { Text("새 인물").frame(maxWidth: .infinity) }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                    .disabled(!canName)
                Button(isHiding ? "숨기는 중" : "숨기기") {
                    isHiding = true
                    errorMessage = nil
                    Task {
                        do { try await hide() } catch { errorMessage = "숨기지 못했어요. 다시 시도해 주세요" }
                        isHiding = false
                    }
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .disabled(isHiding)
            }
            if let errorMessage { ErrorText(errorMessage) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .allowsHitTesting(acceptsTouch)
        .sheet(isPresented: $isPickingAll) {
            SheetScaffold(title: "얼굴 고르기", subtitle: "\(face.members.count.countText)개 중 \(picked.count.countText)개 골랐어요") {
                FacePicks(members: face.members, picked: $picked, repository: repository, photo: photo)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            acceptsTouch = true
        }
    }

    /// 닮은 사람의 얼굴과 "엄마예요?" 한 줄, 맞아요와 아니에요.
    private func asking(_ person: Person) -> some View {
        AdaptiveStack(spacing: 6) {
            HStack(spacing: 8) {
                FaceSquare(photoId: person.facePhotoId, face: person.faceBox, repository: repository)
                    .frame(width: Theme.Spacing.minTouchTarget, height: Theme.Spacing.minTouchTarget)
                Text(person.tag.name.suggestionQuestion)
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("맞아요") { accept(person.tag, picked) }
                .buttonStyle(OutlineButtonStyle(
                    height: Theme.Spacing.minTouchTarget, horizontalPadding: 14, prominence: .selected
                ))
                .disabled(picked.isEmpty)
                .accessibilityLabel("\(person.tag.name) 맞아요")
            Button("아니에요") { reject(person.id) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .accessibilityLabel("\(person.tag.name) 아니에요")
        }
        .disabled(isHiding)
    }
}

/// 방금 누른 "아니에요"의 되돌리기. 인물 탭과, 그 위를 덮는 닮은 얼굴 시트 안에 같이 둔다. 시트가 탭의 알림을 가려서다.
/// 사진과 이름은 바뀌지 않고 다시 추천할지만 바뀌어 잠깐만 띄운다.
struct RejectionUndoNotice: View {
    let model: PeopleModel
    /// 되돌린 뒤. 닮은 얼굴 시트는 돌아온 얼굴을 누르기 전처럼 다시 골라 둔다.
    var didUndo: (SuggestionRejection) -> Void = { _ in }

    var body: some View {
        if let rejection = model.lastRejection {
            TimedNotice(
                id: rejection.id, message: rejection.message, buttonTitle: "되돌리기",
                action: {
                    model.undoRejection()
                    didUndo(rejection)
                },
                dismiss: { model.expireRejection(rejection) }
            )
            .id(rejection.id)
        }
    }
}

/// 이 얼굴이 나온 사진 다섯 장까지. 사진마다 얼굴 둘레를 잘라 보여준다.
struct FaceStrip: View {
    let face: UnknownFace
    let repository: any PhotoRepository

    private var photoIds: [Photo.ID] { face.photoIds }

    static let count = 5

    var body: some View {
        HStack(spacing: Theme.Spacing.photoGrid) {
            ForEach(0..<Self.count, id: \.self) { index in
                if index < photoIds.count {
                    ThumbnailView(
                        photoId: photoIds[index], repository: repository, face: face.boxes[photoIds[index]], outlinesFace: true
                    )
                } else {
                    Color.clear
                }
            }
        }
        .frame(height: 54)
        .accessibilityHidden(true)
    }
}

/// 얼굴마다 고르고 빼는 칸. 고른 얼굴은 오른쪽 위에 체크 표시가 있고, 뺀 얼굴은 흐려진다.
/// "이 얼굴 누구예요?" 카드는 이름을 붙일 얼굴을, 닮은 얼굴 시트는 넣을 얼굴을, 숨긴 인물의 "이름 없는 얼굴"은 다시 보일 얼굴을 고른다.
/// 칸을 누르면 고르고, 왼쪽 아래 표시를 누르면 얼굴이 나온 사진을 크게 본다(`FaceViewer`). 흐린 얼굴은 크게 봐야 가릴 수 있다.
///
/// `limit`이 있으면 한 줄에 그만큼만 두고, 얼굴이 더 많으면 마지막 칸이 모두 보는 버튼이 된다. 없으면 모두 격자로 두고 보이는 칸만 만든다.
struct FacePicks: View {
    let members: [UnknownFace.Member]
    @Binding var picked: Set<Face.ID>
    let repository: any PhotoRepository
    var limit: Int?
    var showAll: () -> Void = {}
    /// 무엇을 고르는지. VoiceOver 힌트와 크게 보기의 고르기 버튼에 쓴다("이름을 붙일 얼굴에서 빼요").
    var purpose = "이름을 붙일 얼굴"
    /// 고르지 않은 얼굴을 흐릴지. 숨긴 인물 격자는 처음에 아무것도 고르지 않아, 흐리면 누군지 알아보기 어려워 끈다.
    var dimsUnpicked = true
    /// 크게 볼 때 원본을 받을 사진 정보. 모르면 크게 보기가 저장소에 묻는다.
    var photo: (Photo.ID) -> Photo? = { _ in nil }

    /// 크게 보기를 연 얼굴.
    @State private var viewing: Face.ID?
    @ScaledMetric(relativeTo: .caption) private var markSize = 12

    var body: some View {
        content
            .fullScreenCover(isPresented: Binding(get: { viewing != nil }, set: { if !$0 { viewing = nil } })) {
                if let viewing {
                    FaceViewer(
                        members: members, start: viewing, picked: $picked, repository: repository, photo: photo, purpose: purpose
                    )
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let limit {
            let isCut = members.count > limit
            let shown = Array(members.prefix(isCut ? limit - 1 : limit))
            HStack(spacing: Theme.Spacing.photoGrid) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, member in tile(member, number: index + 1) }
                if isCut {
                    Button(action: showAll) {
                        Text("+\((members.count - shown.count).countText)")
                            .font(Theme.Fonts.meta())
                            .foregroundStyle(Theme.Colors.ink)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.Colors.ink.opacity(0.06))
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("얼굴 \(members.count.countText)개 모두 보기")
                } else {
                    ForEach(shown.count..<limit, id: \.self) { _ in Color.clear }
                }
            }
            .frame(height: 54)
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 4),
                      spacing: Theme.Spacing.photoGrid) {
                ForEach(Array(members.enumerated()), id: \.element.id) { index, member in
                    tile(member, number: index + 1).frame(height: 80)
                }
            }
        }
    }

    private func tile(_ member: UnknownFace.Member, number: Int) -> some View {
        let isPicked = picked.contains(member.id)
        return Button {
            if isPicked { picked.remove(member.id) } else { picked.insert(member.id) }
        } label: {
            ThumbnailView(
                photoId: member.photoId, repository: repository, face: member.box,
                outlinesFace: true, dimsPhoto: !isPicked && dimsUnpicked
            )
                .overlay(alignment: .topTrailing) { PickMark(isPicked: isPicked).padding(1) }
                .clipped()
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("얼굴 \(number)")
        // "선택됨" 특성까지 달면 같은 말을 두 번 읽는다.
        .accessibilityValue(isPicked ? "고름" : "뺌")
        .accessibilityHint(isPicked ? "\(purpose)에서 빼요" : "\(purpose)로 골라요")
        // 크게 보는 버튼은 VoiceOver에서 숨기고 같은 일을 칸의 동작으로 둔다. 겹친 버튼에 이름을 달면 같은 칸이 둘로 읽힌다.
        .accessibilityAction(named: "크게 보기") { viewing = member.id }
        .overlay(alignment: .bottomLeading) { openButton(member) }
    }

    /// 칸 왼쪽 아래의 크게 보기. 고르기 표시(오른쪽 위)와 맞은편 구석이라 얼굴을 덮지 않는다.
    /// 누르는 자리는 칸 폭과 높이의 40%까지인 구석이다. 44pt로 두면 낮은 칸(54pt)에서는 얼굴 가운데까지 닿아,
    /// 얼굴을 눌러 고르려던 손가락이 크게 보기를 열었다.
    private func openButton(_ member: UnknownFace.Member) -> some View {
        GeometryReader { proxy in
            Button { viewing = member.id } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: markSize * 0.6, weight: .bold))
                    .foregroundStyle(Theme.Colors.white)
                    .frame(width: markSize, height: markSize)
                    .background(Theme.Colors.ink)
                    .padding(1)
                    .frame(
                        width: min(Theme.Spacing.minTouchTarget, proxy.size.width * Self.openReach),
                        height: min(Theme.Spacing.minTouchTarget, proxy.size.height * Self.openReach),
                        alignment: .bottomLeading
                    )
                    .contentShape(.rect)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .buttonStyle(.plain)
        }
        .accessibilityHidden(true)
    }

    /// 크게 보기가 받는 구석의 크기. 칸 폭과 높이에 대한 비율이다.
    private static let openReach: CGFloat = 0.4
}

/// 고른 얼굴은 민트 바탕의 체크, 뺀 얼굴은 빈 흰 칸. 색만으로 가르지 않는다.
/// 얼굴은 칸 높이의 80%쯤을 채우고 양옆에만 칸 폭의 20%쯤이 남는다. 그 틈의 맨 구석에 들어가는 크기라 얼굴 테두리와 눈, 입을 덮지 않는다.
struct PickMark: View {
    let isPicked: Bool

    @ScaledMetric(relativeTo: .caption) private var size = 12

    var body: some View {
        Image(systemName: "checkmark")
            .font(.system(size: size * 0.55, weight: .bold))
            .foregroundStyle(Theme.Colors.ink)
            .opacity(isPicked ? 1 : 0)
            .frame(width: size, height: size)
            .background(isPicked ? Theme.Colors.accent : Theme.Colors.white)
            .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline) }
            .accessibilityHidden(true)
    }
}

/// 네모 얼굴. 얼굴 위치를 모르면 사진 전체를 보여준다.
struct FaceSquare: View {
    static let tileHeight: CGFloat = 60

    let photoId: Photo.ID?
    var face: FaceBox? = nil
    let repository: any PhotoRepository

    var body: some View {
        Group {
            if let photoId {
                // 이름이 정해진 인물의 대표 얼굴이라 묻지 않는다. 테두리를 두지 않는다.
                ThumbnailView(photoId: photoId, repository: repository, face: face, outlinesFace: false)
            } else {
                Theme.Colors.white
            }
        }
        .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline) }
        .accessibilityHidden(true)
    }
}
