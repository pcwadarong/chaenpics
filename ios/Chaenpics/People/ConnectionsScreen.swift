import SwiftUI

/// 태그, 폴더, 필름 롤 하나를 가운데 두고, 같은 사진에 나온 이웃과 그 사진을 보여준다.
struct ConnectionsScreen: View {
    let repository: any PhotoRepository
    let open: (_ photoId: Photo.ID, _ photoIds: [Photo.ID], _ origin: String) -> Void
    /// 합친 뒤에 남은 사람을 알린다. nil이면 이름을 바꾸거나 숨길 수 없다. 되돌리기 알림이 인물 탭에만 있어서다.
    let didMerge: ((Tag.ID) -> Void)?

    @State private var model: PeopleModel
    @State private var center: ConnectionNode
    @State private var selectedNode: ConnectionNode?
    @State private var isEditing = false
    @State private var isReviewingFaces = false
    /// 고르는 중이 아니면 nil이다. 인물 탭에서 연 이름 붙은 사람만 고를 수 있다.
    @State private var selection: PhotoSelection?

    init(
        tagId: Tag.ID, model: PeopleModel, repository: any PhotoRepository,
        open: @escaping (Photo.ID, [Photo.ID], String) -> Void, didMerge: ((Tag.ID) -> Void)? = nil
    ) {
        self.repository = repository
        self.open = open
        self.didMerge = didMerge
        _model = State(initialValue: model)
        _center = State(initialValue: .tag(tagId))
    }

    /// 가운데가 사람이나 반려동물일 때만 있다.
    private var person: Person? {
        if case .tag(let id) = center { model.loader.value?.person(id) } else { nil }
    }

    /// 사진을 골라 옮기거나 "이 사람이 아니에요"로 뗄 수 있는지. 되돌리기 알림이 인물 탭에만 있어서 거기서 연 사람만이다.
    private var selectable: Person? {
        guard let person, person.tag.kind == .person, didMerge != nil else { return nil }
        return person
    }

    /// 그리드에 보이는 사진. 이웃을 골랐으면 둘 다 나온 사진이다.
    private func shownPhotos(_ people: People) -> (connections: Connections, selected: Connection?, photos: [Photo])? {
        guard let connections = people.connections(of: center) else { return nil }
        // 고른 뒤에 숨기거나 태그를 떼어 이웃에서 사라졌으면, 고른 표시 없이 사진만 줄어 있지 않게 푼다.
        let selected = selectedNode.flatMap { node in connections.neighbors.first { $0.node.isSame(as: node) } }
        return (connections, selected, people.photos(of: connections.center.node, with: selected?.node))
    }

    var body: some View {
        let cells = selectable != nil ? model.loader.value.flatMap(shownPhotos).map { PhotoGridCell.cells($0.photos) } ?? [] : []

        PhotoSelectionArea(
            selection: $selection, cells: cells, destinations: model, editor: model.editor, repository: repository,
            tagForm: { photos in
                model.loader.value.map {
                    BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: model.editor)
                }
            },
            notThisPerson: selectable.map { person in
                NotThisPerson(
                    name: person.tag.name,
                    target: { model.loader.value?.unnameTarget(of: Set($0.map(\.id)), from: person.id) },
                    start: { target in Task { await model.unname(target) } }
                )
            },
            reload: model.loader.load
        ) {
            scroll
        }
        // 모두 떼어 사진이 없어지면 "선택 취소"도 없다. 고르는 중으로 두면 빈 선택 막대만 남는다.
        .onChange(of: cells.isEmpty) { _, isEmpty in if isEmpty { selection = nil } }
    }

    private var scroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LoadableView(loader: model.loader, failureMessage: "연결을 불러오지 못했어요") { people in
                    if let shown = shownPhotos(people) {
                        loaded(shown.connections, selected: shown.selected, photos: shown.photos, people: people)
                    } else {
                        MessageText("목록에서 없어졌어요")
                            .padding(.top, 16)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .refreshesLibrary()
        .background(Theme.Colors.paper)
        // 가운데의 이름을 제목으로 둔다. 사진을 보고 돌아올 때 뒤로 버튼이 "‹ 지민"처럼 누구에게 돌아가는지 알려 준다.
        .navigationTitle(model.loader.value?.connections(of: center)?.center.name ?? "연결 보기")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if person != nil, didMerge != nil, selection == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isEditing = true } label: { HeaderIcon("이름 · 숨기기", systemImage: "pencil") }
                        .barTint()
                }
            }
            // 꾹 눌러 고르기를 몰라도 고를 수 있고, 고르는 동안에는 이 자리가 선택 취소다. 폴더 화면과 같다.
            if selectable != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    SelectToggle(selection: $selection)
                        .disabled(selection == nil && model.loader.value.flatMap(shownPhotos)?.photos.isEmpty != false)
                        .barTint()
                }
            }
        }
        .sheet(isPresented: $isReviewingFaces) {
            if let person { SimilarFacesSheet(person: person.tag, model: model, repository: repository) }
        }
        .sheet(isPresented: $isEditing) {
            if let person, let didMerge {
                NamingSheet(
                    subject: .person(person.tag), name: person.tag.name, model: model, repository: repository, didMerge: didMerge
                )
            }
        }
    }

    @ViewBuilder
    private func loaded(_ connections: Connections, selected: Connection?, photos: [Photo], people: People) -> some View {
        ConnectionGraph(
            connections: connections, selected: selected,
            select: { selectedNode = $0 == selected ? nil : $0.node }, moveToCenter: moveToCenter
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        summary(connections, selected: selected)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 8)
        // 추천할 얼굴이 있을 때만 둔다. 이름 바꾸기처럼 되돌리기 알림이 있는 인물 탭에서 열었을 때만이다.
        if let person, didMerge != nil {
            let count = people.recommendations(for: person.id).reduce(0) { $0 + $1.face.faceIds.count }
            if count > 0 {
                Button { isReviewingFaces = true } label: {
                    Text("닮은 얼굴 \(count.countText)개 확인").frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.bottom, 8)
            }
        }
        if !photos.isEmpty {
            PhotoGrid(
                sections: [PhotoGridSection(id: "photos", cells: PhotoGridCell.cells(photos))],
                repository: repository, editCount: model.loader.appliedEditCount,
                actions: .init(open: { open($0.id, photos.map(\.id), connections.center.name) }, toggleStack: { _ in }),
                selection: selectable != nil ? $selection : nil
            )
        }
    }

    private func summary(_ connections: Connections, selected: Connection?) -> some View {
        AdaptiveStack(spacing: 8) {
            Text([connections.center.name, selected?.name].compactMap(\.self).joined(separator: " + "))
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
            if let person, model.loader.value?.isHidden(person.id) == true { MetaBadge(text: "숨김") }
            if let selected {
                Text(selected.photoCount.photoCountText)
                    .centeredMetaFont()
                    .foregroundStyle(Theme.Colors.pencil)
                Spacer(minLength: 0)
                // 길게 누르기를 몰라도 같은 일을 할 수 있다.
                Button("가운데로 옮기기") { moveToCenter(selected) }
                    .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
                    .accessibilityLabel("\(selected.name) 가운데로 옮기기")
            } else {
                Text(connections.hint)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
            }
        }
        // 고르면 버튼이 생겨도 아래 사진이 밀리지 않는다.
        .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
    }

    private func moveToCenter(_ connection: Connection) {
        center = connection.node
        selectedNode = nil
        AccessibilityNotification.Announcement("\(connection.name), 가운데로 옮겼어요").post()
    }
}

extension Connections {
    /// 이웃을 고르지 않았을 때의 설명. 사진마다 폴더가 있어서, 사람에게 이웃이 없으면 사진도 없는 것이다.
    var hint: String {
        if center.photoCount == 0 { return "아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요" }
        return neighbors.isEmpty ? "함께 나온 사람이나 태그가 아직 없어요" : "점을 누르면 같이 나온 사진으로 좁혀져요"
    }
}

extension EnvironmentValues {
    /// 사진 정보의 태그를 누르면 연결 보기를 연다. 화면이 쌓이는 방식은 탭마다 달라서 탭이 정한다.
    @Entry var openConnections: (Tag.ID) -> Void = { _ in }
}
