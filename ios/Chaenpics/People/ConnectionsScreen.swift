import SwiftUI

/// 사람이나 태그 하나를 가운데 두고, 같은 사진에 나온 이웃과 여행, 그 사진을 보여준다.
struct ConnectionsScreen: View {
    let repository: any PhotoRepository
    /// 위젯으로 이 사람이나 태그의 사진을 열 때만 있다.
    @Binding var opening: InPlaceOpening?
    let open: (_ photoId: Photo.ID, _ photoIds: [Photo.ID], _ origin: String) -> Void
    /// 합친 뒤에 남은 사람을 알린다. nil이면 이름을 바꾸거나 숨길 수 없다. 합친 뒤 남은 사람으로 다시 여는 일은 인물 탭만 한다.
    let didMerge: ((Tag.ID) -> Void)?

    @State private var model: PeopleModel
    @State private var center: Tag.ID
    @State private var selectedNeighbor: Tag.ID?
    @State private var selectedTrip: Folder.ID?
    @State private var showsAllTrips = false
    @State private var isEditing = false
    @State private var isReviewingFaces = false
    /// 고르는 중이 아니면 nil이다. 가운데가 무엇이든, 어느 탭에서 열었든 고를 수 있다. 되돌리기 알림(`BatchUndoNotice`)이 탭마다 있다.
    @State private var selection: PhotoSelection?
    @State private var shownCache = ShownCache()
    /// 위젯으로 연 사진의 칸. 넘겨 보다 돌아오면 마지막 사진의 칸으로 바뀐다.
    @State private var reveal: GridReveal?

    /// 접혀 있을 때 보이는 여행 수. 여행이 많아도 사진이 화면 아래로 밀려나지 않는다.
    static let foldedTripCount = 2

    init(
        tagId: Tag.ID, model: PeopleModel, repository: any PhotoRepository, opening: Binding<InPlaceOpening?> = .constant(nil),
        open: @escaping (Photo.ID, [Photo.ID], String) -> Void, didMerge: ((Tag.ID) -> Void)? = nil
    ) {
        self.repository = repository
        _opening = opening
        self.open = open
        self.didMerge = didMerge
        _model = State(initialValue: model)
        _center = State(initialValue: tagId)
    }

    /// 가운데가 사람이나 반려동물일 때만 있다.
    private var person: Person? { model.loader.value?.person(center) }

    /// 고른 사진을 "이 사람이 아니에요"로 뗄 수 있는 사람. 이름 바꾸기처럼 인물 탭에서 연 이름 붙은 사람만이다.
    private var unnamable: Person? {
        guard let person, person.tag.kind == .person, didMerge != nil else { return nil }
        return person
    }

    /// 보이는 값. 사진이 1만 장을 넘어도 화면을 그릴 때마다 세지 않게, 값이나 고른 것이 바뀔 때만 다시 센다.
    /// 휴지통으로 보내는 중인 사진은 그리드와 장 수에서 뺀다. 옮긴 사진은 이 사람의 사진 그대로라 남긴다(`DaysScreen`과 같다).
    private var shown: Shown? {
        let trashing = model.editor.batchSender.trashingIds(shownEditCount: model.loader.appliedEditCount)
        return model.loader.value.flatMap {
            shownCache.value(people: $0, center: center, neighbor: selectedNeighbor, trip: selectedTrip, hiding: trashing)
        }
    }

    var body: some View {
        let shown = shown
        let cells = shown?.cells ?? []

        PhotoSelectionArea(
            selection: $selection, cells: cells, destinations: model, editor: model.editor, repository: repository,
            tagForm: { photos in
                model.loader.value.map {
                    BatchTagForm(photos: photos, tags: $0.allTags, tagIds: $0.tagIds(of: photos), editor: model.editor)
                }
            },
            notThisPerson: unnamable.map { person in
                NotThisPerson(
                    name: person.tag.name,
                    target: { model.loader.value?.unnameTarget(of: Set($0.map(\.id)), from: person.id) },
                    start: { target in Task { await model.unname(target) } }
                )
            },
            reload: model.loader.load
        ) {
            scroll(shown)
        }
        // 모두 떼어 사진이 없어지면 "선택 취소"도 없다. 고르는 중으로 두면 빈 선택 막대만 남는다.
        .onChange(of: cells.isEmpty) { _, isEmpty in if isEmpty { selection = nil } }
        // 고른 뒤에 숨기거나 태그를 떼거나 여행 밖으로 옮겨 사라졌으면 푼다. 그 뒤 되돌려도 저절로 다시 골라지지 않는다.
        .onChange(of: shown?.neighbor?.id) { _, id in if id == nil { selectedNeighbor = nil } }
        .onChange(of: shown?.trip?.id) { _, id in if id == nil { selectedTrip = nil } }
        // 같은 태그의 위젯을 다시 누르면 이 화면이 남아 있다. 가운데를 옮겼거나 좁혀 두었으면 위젯 태그의 전체 목록으로 되돌린다.
        .onChange(of: opening?.id, initial: true) {
            guard let opening, !opening.hasOpened, let tagId = opening.tagId,
                  !opening.isWholeList(center: center, neighbor: selectedNeighbor, trip: selectedTrip) else { return }
            center = tagId
            selectedNeighbor = nil
            selectedTrip = nil
        }
        // 다 읽었는데 사람이나 태그가 없어졌으면 칸이 없어 그 사진 한 장만 연다.
        .opensInPlace($opening, sections: inPlaceSections(shown), reveal: $reveal) { photoId, isAlone in
            open(photoId, isAlone ? [photoId] : shown?.photos.map(\.id) ?? [photoId], shown?.connections.center.name ?? "")
        }
    }

    /// 위젯으로 연 사진을 찾을 칸. 위젯 태그의 전체 목록을 보여 주기 전에는 nil이라 기다린다.
    private func inPlaceSections(_ shown: Shown?) -> [PhotoGridSection]? {
        guard model.loader.value != nil,
              opening?.isWholeList(center: center, neighbor: selectedNeighbor, trip: selectedTrip) != false
        else { return nil }
        return shown.map(\.sections) ?? []
    }

    private func scroll(_ shown: Shown?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                LoadableView(loader: model.loader, failureMessage: "연결을 불러오지 못했어요") { people in
                    if let shown {
                        loaded(shown, people: people)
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
        .navigationTitle(shown?.connections.center.name ?? "연결 보기")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if person != nil, didMerge != nil, selection == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { isEditing = true } label: { HeaderIcon("이름 · 숨기기", systemImage: "pencil") }
                        .barTint()
                }
            }
            // 꾹 눌러 고르기를 몰라도 고를 수 있고, 고르는 동안에는 이 자리가 선택 취소다. 폴더 화면과 같다.
            ToolbarItem(placement: .topBarTrailing) {
                SelectToggle(selection: $selection)
                    .disabled(selection == nil && shown?.photos.isEmpty != false)
                    .barTint()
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
    private func loaded(_ shown: Shown, people: People) -> some View {
        let connections = shown.connections
        ConnectionGraph(
            connections: connections, selected: shown.neighbor,
            select: { selectedNeighbor = $0.id == shown.neighbor?.id ? nil : $0.id }, moveToCenter: moveToCenter
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 8)
        summary(shown)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 8)
        // 추천할 얼굴이 있을 때만 둔다. 이름 바꾸기처럼 인물 탭에서 열었을 때만이다.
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
        // 고른 여행의 사진을 모두 지우는 동안 그 여행이 목록에서 빠져도 푸는 자리가 남는다.
        if !connections.trips.isEmpty || shown.trip != nil {
            trips(connections.trips, selected: shown.trip)
                .padding(.horizontal, Theme.Spacing.screenMargin)
                .padding(.top, 8)
                .padding(.bottom, 16)
        }
        if !shown.photos.isEmpty {
            PhotoGrid(
                sections: shown.sections,
                repository: repository, editCount: model.loader.appliedEditCount,
                actions: .init(open: { open($0.id, shown.photos.map(\.id), connections.center.name) }, toggleStack: { _ in }),
                selection: $selection,
                reveal: reveal,
                revealed: { reveal = nil }
            )
        } else if shown.neighbor != nil || shown.trip != nil {
            MessageText("조건에 모두 맞는 사진이 없어요")
                .padding(.top, 12)
        }
    }

    private func summary(_ shown: Shown) -> some View {
        AdaptiveStack(spacing: 8) {
            Text([shown.connections.center.name, shown.neighbor?.name, shown.trip?.name].compactMap(\.self).joined(separator: " + "))
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
            if let person, model.loader.value?.isHidden(person.id) == true { MetaBadge(text: "숨김") }
            if shown.neighbor != nil || shown.trip != nil {
                Text(shown.photos.count.photoCountText)
                    .centeredMetaFont()
                    .foregroundStyle(Theme.Colors.pencil)
            }
            if let neighbor = shown.neighbor {
                Spacer(minLength: 0)
                // 길게 누르기를 몰라도 같은 일을 할 수 있다.
                Button("가운데로 옮기기") { moveToCenter(neighbor) }
                    .buttonStyle(OutlineButtonStyle(height: 36, typeface: .body(Theme.Fonts.label)))
                    .accessibilityLabel("\(neighbor.name) 가운데로 옮기기")
            } else if shown.trip == nil, let hint = shown.hint {
                Text(hint)
                    .font(Theme.Fonts.caption)
                    .foregroundStyle(Theme.Colors.pencil)
            }
        }
        // 고르면 버튼이 생겨도 아래 사진이 밀리지 않는다.
        .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
    }

    /// 가운데가 나온 여행. 처음에는 최근 여행 몇 개만 보이고 펼친다. 옆으로 넘기는 줄은 여행이 많으면 찾기 어렵다(소유자).
    /// 테두리 있는 상자를 늘리지 않으려고 카드 없이 구분선만 둔다.
    private func trips(_ trips: [ConnectionTrip], selected: ConnectionTrip?) -> some View {
        let isFolded = !showsAllTrips && trips.count > Self.foldedTripCount
        var shownTrips = isFolded ? Array(trips.prefix(Self.foldedTripCount)) : trips
        // 고른 여행은 접어도 보여, 무엇으로 좁혔는지와 푸는 자리가 화면에 남는다.
        if let selected, !shownTrips.contains(where: { $0.id == selected.id }) { shownTrips.append(selected) }

        return VStack(alignment: .leading, spacing: 8) {
            Text("여행")
                .font(Theme.Fonts.label.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(shownTrips) { trip in
                    if trip.id != shownTrips.first?.id { Theme.Colors.divider.frame(height: Theme.Shape.divider) }
                    Button { selectedTrip = trip.id == selected?.id ? nil : trip.id } label: {
                        TripRow(
                            trip: trip.trip, details: [trip.photoCount.photoCountText], repository: repository,
                            isSelected: trip.id == selected?.id
                        )
                    }
                    .buttonStyle(.plain)
                    // 줄 안쪽 여백(8pt)만큼 내어, 대표 사진이 제목과 구분선의 왼쪽 끝에 맞는다.
                    .padding(.horizontal, -8)
                }
                if trips.count > Self.foldedTripCount {
                    Theme.Colors.divider.frame(height: Theme.Shape.divider)
                    Button { showsAllTrips.toggle() } label: {
                        Text(isFolded ? "\(trips.count - Self.foldedTripCount)개 더 보기" : "접기")
                            .font(Theme.Fonts.label)
                            .foregroundStyle(Theme.Colors.pencil)
                            .frame(maxWidth: .infinity, minHeight: Theme.Spacing.minTouchTarget)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFolded ? "여행 \(trips.count - Self.foldedTripCount)개 더 보기" : "여행 접기")
                }
            }
        }
    }

    private func moveToCenter(_ connection: Connection) {
        center = connection.id
        selectedNeighbor = nil
        selectedTrip = nil
        showsAllTrips = false
        AccessibilityNotification.Announcement("\(connection.name), 가운데로 옮겼어요").post()
    }
}

/// 연결 보기에 보이는 값. 그리드와 고르기가 같은 칸(`cells`)을 써서, 고른 사진이 보이는 사진과 어긋나지 않는다.
private struct Shown {
    let connections: Connections
    /// 고른 이웃과 여행. 고른 것이 더는 없으면 nil이다.
    let neighbor: Connection?
    let trip: ConnectionTrip?
    /// 가운데의 사진 중 고른 이웃과 여행에 모두 드는 것. 최근에 찍은 순서다.
    let photos: [Photo]
    let cells: [PhotoGridCell]
    /// 이웃을 고르지 않았을 때의 설명. 사진을 모두 휴지통으로 보내는 중이면 없다. 사진이 없다고 알리면 틀린 말이 된다.
    let hint: String?

    var sections: [PhotoGridSection] { [PhotoGridSection(id: "photos", cells: cells)] }
}

/// 같은 값에서 같은 것을 고르면 전에 센 것을 쓴다. 값만 들고 화면을 다시 그리게 하지 않는다(`DaysScreen`의 `ShownCache`와 같다).
@MainActor
private final class ShownCache {
    private struct Key: Equatable {
        let version: UUID
        let center: Tag.ID
        let neighbor: Tag.ID?
        let trip: Folder.ID?
        let hiding: Set<Photo.ID>
    }

    private struct Counted {
        let version: UUID
        let center: Tag.ID
        let hiding: Set<Photo.ID>
        /// 보내는 중인 사진까지 센 것과 뺀 것. 보내지 않을 때는 같다.
        let all: Connections?
        let shown: Connections?
    }

    /// 이웃이나 여행만 바꿔 고를 때는 이웃과 여행을 다시 세지 않는다.
    private var counted: Counted?
    private var shown: (key: Key, value: Shown?)?

    func value(people: People, center: Tag.ID, neighbor: Tag.ID?, trip: Folder.ID?, hiding: Set<Photo.ID>) -> Shown? {
        let key = Key(version: people.version, center: center, neighbor: neighbor, trip: trip, hiding: hiding)
        if let shown, shown.key == key { return shown.value }
        let counted = counted(people: people, center: center, hiding: hiding)
        let value = counted.shown.map { connections in
            // 보내는 사진을 빼서 고른 이웃이나 여행이 0장이 돼도 고른 것을 풀지 않는다. 실패하면 사진이 돌아와 그대로 좁혀 보인다.
            let neighbor = neighbor.flatMap { id in
                connections.neighbors.first { $0.id == id }
                    ?? counted.all?.neighbors.first { $0.id == id }.map { Connection(tag: $0.tag, photoCount: 0) }
            }
            let trip = trip.flatMap { id in
                connections.trips.first { $0.id == id }
                    ?? counted.all?.trips.first { $0.id == id }.map { ConnectionTrip(trip: $0.trip, photoCount: 0, folderIds: $0.folderIds) }
            }
            let photos = people.photos(of: center, with: neighbor?.id, in: trip, hiding: hiding)
            let isTrashingAll = connections.center.photoCount == 0 && counted.all?.center.photoCount ?? 0 > 0
            return Shown(
                connections: connections, neighbor: neighbor, trip: trip, photos: photos, cells: PhotoGridCell.cells(photos),
                hint: isTrashingAll ? nil : connections.hint
            )
        }
        shown = (key, value)
        return value
    }

    private func counted(people: People, center: Tag.ID, hiding: Set<Photo.ID>) -> Counted {
        if let counted, counted.version == people.version, counted.center == center, counted.hiding == hiding { return counted }
        let all = if let counted, counted.version == people.version, counted.center == center {
            counted.all
        } else {
            people.connections(of: center)
        }
        let shown = hiding.isEmpty ? all : people.connections(of: center, hiding: hiding)
        let value = Counted(version: people.version, center: center, hiding: hiding, all: all, shown: shown)
        self.counted = value
        return value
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
