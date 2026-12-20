import SwiftUI

/// 태그, 폴더, 필름 롤 하나를 가운데 두고, 같은 사진에 나온 이웃과 그 사진을 보여준다.
struct ConnectionsScreen: View {
    /// 돌아갈 화면.
    enum Origin {
        case people, photoInfo
    }

    let origin: Origin
    let repository: any PhotoRepository
    let open: (_ photoId: Photo.ID, _ photoIds: [Photo.ID], _ origin: String) -> Void
    /// 합친 뒤에 남은 사람을 알린다. nil이면 이름을 바꾸거나 숨길 수 없다. 되돌리기 알림이 인물 탭에만 있어서다.
    let didMerge: ((Tag.ID) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var model: PeopleModel
    @State private var center: ConnectionNode
    @State private var selectedNode: ConnectionNode?
    @State private var isEditing = false

    init(
        tagId: Tag.ID, origin: Origin, model: PeopleModel, repository: any PhotoRepository,
        open: @escaping (Photo.ID, [Photo.ID], String) -> Void, didMerge: ((Tag.ID) -> Void)? = nil
    ) {
        self.origin = origin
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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, Theme.Spacing.screenMargin)
                LoadableView(loader: model.loader, failureMessage: "연결을 불러오지 못했어요") { people in
                    if let connections = people.connections(of: center) {
                        loaded(connections, people: people)
                    } else {
                        MessageText("목록에서 없어졌어요")
                            .padding(.top, 16)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .screenBackground()
        .sheet(isPresented: $isEditing) {
            if let person, let didMerge {
                NamingSheet(
                    subject: .person(person.tag), name: person.tag.name, model: model, repository: repository, didMerge: didMerge
                )
            }
        }
    }

    private var header: some View {
        AdaptiveStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Text("← \(origin == .people ? AppTab.people.title : "사진 정보")")
                    .centeredMetaFont()
                    .foregroundStyle(Theme.Colors.ink)
                    .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(origin == .people ? "인물로 돌아가기" : "사진 정보로 돌아가기")
            Spacer(minLength: 0)
            Text("연결 보기")
                .centeredMetaFont()
                .foregroundStyle(Theme.Colors.pencil)
                .accessibilityAddTraits(.isHeader)
            if person != nil, didMerge != nil {
                Button("이름 · 숨기기") { isEditing = true }
                    .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
            }
        }
    }

    @ViewBuilder
    private func loaded(_ connections: Connections, people: People) -> some View {
        // 고른 뒤에 숨기거나 태그를 떼어 이웃에서 사라졌으면, 고른 표시 없이 사진만 줄어 있지 않게 푼다.
        let selected = selectedNode.flatMap { node in connections.neighbors.first { $0.node.isSame(as: node) } }
        let photos = people.photos(of: connections.center.node, with: selected?.node)

        ConnectionGraph(
            connections: connections, selected: selected,
            select: { selectedNode = $0 == selected ? nil : $0.node }, moveToCenter: moveToCenter
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        summary(connections, selected: selected)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 8)
        if !photos.isEmpty {
            PhotoGrid(photos: photos, repository: repository, editCount: model.loader.appliedEditCount) {
                open($0.id, photos.map(\.id), connections.center.name)
            }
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
