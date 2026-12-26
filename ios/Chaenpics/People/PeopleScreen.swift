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
    @State private var undoneChange: PersonChange?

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
            // 탭 막대에 가리지 않게 알림이 떠 있을 때만 그 높이만큼 올린다.
            VStack(spacing: 0) {
                SaveNotices(editor: editor)
                // 사진 화면의 삭제는 어느 탭에서나 열린다. 휴지통으로 보낸 뒤 되돌리기가 이 탭에도 있어야 한다.
                BatchUndoNotice(editor: editor)
                // 사진 화면에서 대표를 바꾸거나 묶음에서 뺀 것도 되돌릴 수 있게 둔다.
                SimilarNotices(editor: editor)
                if let change = editor.personChanges.last {
                    SaveNotice(
                        message: summary(of: change), buttonTitle: "되돌리기",
                        action: { undoneChange = change }, close: editor.dismissPersonChanges
                    )
                    // 이어서 바꿨을 때도 새로 나타난 것으로 보고 읽어 준다.
                    .id(change.id)
                }
            }
            .clearsTabBar()
        }
        .sheet(item: $undoneChange) { change in
            UndoSheet(
                title: change.merged == nil ? "이름 붙이기 되돌리기" : "합치기 되돌리기", detail: undoDetail(of: change),
                count: change.photoIds.count, laterChange: "태그를 바꾼", fileName: { model.loader.value?.fileName(of: $0) }
            ) {
                try await model.undo(change)
            }
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
    }

    private func summary(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
        return change.merged.map { "\($0.name) → \(name) · 합쳤어요" } ?? "\(name) · 얼굴에 이름을 붙였어요"
    }

    private func undoDetail(of change: PersonChange) -> String {
        let name = model.currentName(of: change.tag)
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
        case naming(UnknownFace, name: String)
        /// "엄마예요?"에 "맞아요"를 눌렀다.
        case suggested(UnknownFace, Tag)
        case newPet, hidden

        var id: String {
            switch self {
            case .naming(let face, let name): "\(face.id) \(name)"
            case .suggested(let face, let tag): "\(face.id) suggested \(tag.id)"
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
        .background(SwipeBackEnabler())
        .screenBackground()
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .naming(let face, let name):
                NamingSheet(subject: .face(face), name: name, model: model, repository: repository)
            case .suggested(let face, let tag):
                NamingSheet(subject: .face(face), suggested: tag, model: model, repository: repository)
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
                UnknownFaceCard(
                    face: face, suggestion: people.suggestion(for: face), repository: repository,
                    hide: { try await model.setHidden(true, face: face) },
                    accept: { sheet = .suggested(face, $0) },
                    reject: { model.rejectSuggestion($0, for: face) }
                ) {
                    sheet = .naming(face, name: $0)
                }
                // 앞의 얼굴에 쓰던 이름이 다음 얼굴에 남지 않게 새로 만든다.
                .id(face.id)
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
            let hiddenCount = people.hiddenPeople.count + people.hiddenFaces.count
            if hiddenCount > 0 {
                Button("숨긴 인물 \(hiddenCount.countText)") { sheet = .hidden }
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

/// 이름 없는 얼굴 하나. 저장을 누르면 장 수를 확인하는 시트가 열린다.
private struct UnknownFaceCard: View {
    let face: UnknownFace
    /// 이 얼굴이 닮은, 이름 붙은 사람. 물어보기만 하고 "맞아요"를 눌러도 장 수를 확인받은 뒤에 붙인다.
    let suggestion: Person?
    let repository: any PhotoRepository
    let hide: () async throws -> Void
    let accept: (Tag) -> Void
    let reject: (Tag.ID) -> Void
    let save: (_ name: String) -> Void

    @State private var name = ""
    @State private var isHiding = false
    @State private var errorMessage: String?
    /// 앞의 얼굴을 숨기면 같은 자리에 다음 얼굴이 온다. 두 번 누른 손가락이 다음 얼굴까지 숨기지 않게 잠깐 받지 않는다.
    @State private var acceptsTouch = false

    private var canSave: Bool { !Folder.normalizedName(name).isEmpty && !isHiding }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveStack(spacing: 8) {
                Text("이 얼굴 누구예요?")
                    .font(Theme.Fonts.body.weight(.bold))
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Text("사진 \(face.photoIds.count.photoCountText)")
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.ink)
            }
            FaceStrip(face: face, repository: repository)
            if let suggestion { asking(suggestion) }
            AdaptiveStack(spacing: 6) {
                OutlineTextField(label: "이름 입력", text: $name)
                    .submitLabel(.done)
                    .onSubmit(submit)
                Button("저장", action: submit)
                    .buttonStyle(OutlineButtonStyle(
                        height: Theme.Spacing.minTouchTarget, horizontalPadding: 14, prominence: .selected
                    ))
                    .disabled(!canSave)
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
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            acceptsTouch = true
        }
    }

    private func submit() {
        if canSave { save(name) }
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
            Button("맞아요") { accept(person.tag) }
                .buttonStyle(OutlineButtonStyle(
                    height: Theme.Spacing.minTouchTarget, horizontalPadding: 14, prominence: .selected
                ))
                .accessibilityLabel("\(person.tag.name) 맞아요")
            Button("아니에요") { reject(person.id) }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .accessibilityLabel("\(person.tag.name) 아니에요")
        }
        .disabled(isHiding)
    }
}

/// 이 얼굴이 나온 사진 다섯 장까지. 사진마다 얼굴 둘레를 잘라 보여준다.
struct FaceStrip: View {
    let face: UnknownFace
    let repository: any PhotoRepository

    private var photoIds: [Photo.ID] { face.photoIds }

    private static let count = 5

    var body: some View {
        HStack(spacing: Theme.Spacing.photoGrid) {
            ForEach(0..<Self.count, id: \.self) { index in
                if index < photoIds.count {
                    ThumbnailView(photoId: photoIds[index], repository: repository, face: face.boxes[photoIds[index]])
                } else {
                    Color.clear
                }
            }
        }
        .frame(height: 54)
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
                ThumbnailView(photoId: photoId, repository: repository, face: face)
            } else {
                Theme.Colors.white
            }
        }
        .overlay { Rectangle().strokeBorder(Theme.Colors.ink, lineWidth: Theme.Shape.outline) }
        .accessibilityHidden(true)
    }
}
