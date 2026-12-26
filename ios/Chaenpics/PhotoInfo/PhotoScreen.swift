import SwiftUI

/// 사진 한 장을 크게 보고 정보를 읽는다. 들어온 화면에 보이던 순서대로 좌우로 넘긴다.
struct PhotoScreen: View {
    /// 들어온 순간의 목록. 날짜나 즐겨찾기를 바꿔도 보던 사진의 앞뒤가 바뀌지 않게 그대로 둔다.
    let photoIds: [Photo.ID]
    /// 돌아갈 화면의 이름.
    let origin: String
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @Environment(\.dismiss) private var dismiss
    @Environment(\.exportPhotos) private var exportPhotos
    /// 크게 볼 때 사진이 비켜야 하는 탭 막대 높이.
    @Environment(\.tabBarHeight) private var tabBarHeight
    @State private var photoId: Photo.ID
    @State private var loader: Loader<PhotoLibrary>
    @State private var thumbnails: LargeThumbnails
    @State private var liveVideos: LiveVideos
    @State private var showsWholePhoto = false
    @State private var datedPhoto: Photo?
    @State private var datedRoll: DatedRoll?
    @State private var undoneChange: DateChange?
    @State private var taggedPhoto: Photo?
    @State private var editedMemo: AttachmentTarget<Memo>?
    @State private var editedLink: AttachmentTarget<PhotoLink>?
    /// 묶음마다 보고 있는 사진(JPEG 또는 RAW). 고르지 않았으면 표지다.
    @State private var shownMembers: [Photo.ID: Photo.ID] = [:]
    @State private var trashForm: BatchForm?
    @State private var trashChoice: BundleTrashChoice?
    @State private var liveVideoForm: BatchForm?
    @State private var borrowedPlace: PlaceBorrowTarget?
    /// 지우려던 묶음의 사진마다 그 묶음의 사진 전부. 다시 읽은 목록에는 휴지통에 간 사진이 없어, 남은 사진을 여기서 찾는다.
    @State private var trashedBundles: [Photo.ID: [Photo.ID]] = [:]

    /// 롤 날짜를 바꾸러 들어온 사진과 그 롤.
    private struct DatedRoll: Identifiable {
        let photo: Photo
        let roll: FilmRoll

        var id: Photo.ID { photo.id }
    }

    /// 시안의 사진 높이 210pt에서 상태 막대 47pt를 뺀 높이.
    private static let photoHeight: CGFloat = 210 - 47

    init(photoId: Photo.ID, photoIds: [Photo.ID], origin: String, repository: any PhotoRepository, editor: PhotoEditor) {
        self.photoIds = photoIds
        self.origin = origin
        self.repository = repository
        self.editor = editor
        _photoId = State(initialValue: photoId)
        _loader = State(initialValue: PhotoLibrary.loader(repository: repository, editor: editor))
        _thumbnails = State(initialValue: LargeThumbnails(repository: repository))
        _liveVideos = State(initialValue: LiveVideos(repository: repository))
    }

    /// 넘겨 볼 장. 묶음은 표지 한 장이고, 표지가 휴지통에 가면 남은 사진이 그 자리를 잇는다.
    private var pageIds: [Photo.ID] { pageIds(photoIds) }

    private func pageIds(_ photoIds: [Photo.ID]) -> [Photo.ID] {
        guard let library = loader.value else { return photoIds }
        return library.pageIds(photoIds.map { id in
            guard let bundle = trashedBundles[id], library.info(of: id) == nil else { return id }
            return bundle.first { library.info(of: $0) != nil } ?? id
        })
    }

    /// 지금 장의 묶음에서 휴지통 밖에 있는 사진. 묶음이 아니면 한 장이다.
    private var members: [Photo] { loader.value?.bundleMembers(of: photoId) ?? [] }

    /// 정보와 버튼이 다루는 사진. 묶음이면 고른 쪽(JPEG 또는 RAW)이다.
    private var shownId: Photo.ID {
        let members = members
        if let chosen = shownMembers[photoId], members.contains(where: { $0.id == chosen }) { return chosen }
        return members.first?.id ?? photoId
    }

    var body: some View {
        GeometryReader { geometry in
            let statusBar = geometry.safeAreaInsets.top

            VStack(spacing: 0) {
                PhotoPager(
                    photoIds: pageIds,
                    photoId: $photoId,
                    thumbnails: thumbnails,
                    liveVideos: liveVideos,
                    showsWholePhoto: showsWholePhoto,
                    photo: { loader.value?.info(of: $0)?.photo },
                    bundle: { loader.value?.bundleMembers(of: $0) ?? [] },
                    toggleSize: { withAnimation(.easeOut(duration: 0.2)) { showsWholePhoto.toggle() } }
                )
                .overlay(alignment: .bottom) {
                    // 크게 볼 때는 사진이 탭 막대 바로 위까지 차서 경계선 없이 흐린 탭 막대로 이어진다.
                    if !showsWholePhoto { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
                }
                // 탭 막대는 화면 위에 얹혀 안전 영역에 들지 않는다. 크게 볼 때 그 높이만큼 비켜야
                // "사진 다시 불러오기"와 오른쪽 아래 배지가 탭 막대에 깔리지 않는다.
                .frame(height: showsWholePhoto ? geometry.size.height + statusBar - tabBarHeight : Self.photoHeight + statusBar)
                if !showsWholePhoto {
                    ScrollView {
                        LoadableContent(loader: loader, failureMessage: "사진 정보를 불러오지 못했어요") { library in
                            let photoId = shownId
                            if members.count > 1 { memberPicker }
                            if let stack = library.stack(of: similarPhotoId) { similarRow(stack.group, count: stack.count) }
                            if let info = bundleInfo(library, shown: photoId) {
                                PhotoInfoView(
                                    info: info,
                                    dateChange: editor.lastDateChange(of: photoId),
                                    changeDate: { datedPhoto = info.photo },
                                    changeRollDate: { datedRoll = DatedRoll(photo: info.photo, roll: $0) },
                                    undoDateChange: { undoneChange = $0 },
                                    changeTags: { taggedPhoto = info.photo },
                                    editMemo: {
                                        editedMemo = AttachmentTarget(owner: .photo(attachmentOwnerId), item: $0, items: info.memos)
                                    },
                                    editLink: {
                                        editedLink = AttachmentTarget(owner: .photo(attachmentOwnerId), item: $0, items: info.links)
                                    },
                                    removedMemo: editor.lastRemoved(.memo, of: .photo(attachmentOwnerId)),
                                    removedLink: editor.lastRemoved(.link, of: .photo(attachmentOwnerId)),
                                    undoRemoval: { removed in Task { await editor.undo(removed) } },
                                    turnLiveVideo: { isOn in
                                        // 여러 장 끄기는 아직 없다. 보고 있는 한 장만 보내고, 되돌리기는 탭 아래 알림이 맡는다.
                                        let target = BatchTarget(action: .liveVideo(isOn), photos: [info.photo])
                                        liveVideoForm = BatchForm(target: target, editor: editor)
                                    },
                                    placeSuggestions: library.placeSuggestions(for: photoId),
                                    borrowPlace: {
                                        // 묶음은 날짜처럼 함께 바꾼다. 한쪽만 위치가 생기면 지도에서 갈라진다.
                                        let places = library.placeSuggestions(for: photoId)
                                        guard !places.isEmpty else { return }
                                        borrowedPlace = PlaceBorrowTarget(photos: bundle(of: info.photo), places: places)
                                    }
                                )
                            } else {
                                MessageText("사진을 찾을 수 없어요")
                                    .padding(.top, 16)
                            }
                        }
                    }
                    .accessibilityIdentifier("사진 정보")
                    // 다른 사진의 정보는 맨 위부터 보여준다. 묶음에서 JPEG와 RAW를 바꿔도 같다.
                    .id(shownId)
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(Theme.Colors.paper)
        // 사진이 막대 뒤까지 차고, 버튼만 사진 위에 뜬다. 제목은 보이지 않게 두고 다음 화면의 뒤로 버튼과 길게 눌러 고르는 목록에만 쓴다.
        .navigationTitle("사진")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PhotoBarBackground())
        .toolbar {
            ToolbarItem(placement: .principal) { Text(verbatim: "").accessibilityHidden(true) }
            controls
        }
        // 사진을 크게 보면 정보가 사라지고, 넘기면 새로 만들어진다. 그래도 읽기와 별은 이어져야 해서 화면에 단다.
        .loads(loader)
        .sheet(item: $datedPhoto) { photo in
            // 묶음은 한 장처럼 다뤄 날짜를 함께 바꾼다. 한쪽만 바뀌면 그리드에서 두 칸으로 갈라진다.
            let photos = bundle(of: photo)
            DateSheet(
                dayTitle: "날짜 바꾸기", dayForm: TakenDateForm(photo: photo),
                target: TimeShiftTarget(photo: photo, photos: photos), shift: shiftTime
            ) { form, showShift in
                TakenDateSheet(photo: photo, form: form, count: photos.count, showShift: showShift) {
                    try await editor.save(PhotoEdits(takenAtOverride: $0), for: photos.map(\.id), confirmedCount: photos.count)
                }
            }
        }
        .sheet(item: $datedRoll) { dated in
            DateSheet(
                dayTitle: "롤 날짜 바꾸기", dayForm: RollDateForm(photo: dated.photo, roll: dated.roll),
                target: TimeShiftTarget(photo: dated.photo, roll: dated.roll), shift: shiftTime
            ) { form, showShift in
                RollDateSheet(form: form, showShift: showShift) { day, confirmed in
                    try await editor.moveRoll(of: dated.photo.id, to: day, confirmed: confirmed)
                }
            }
        }
        .sheet(item: $undoneChange) { change in
            UndoSheet(
                title: change.undoTitle, detail: change.undoDetail, count: change.photoIds.count,
                laterChange: DateChange.laterChange, fileName: { loader.value?.info(of: $0)?.photo.fileName }
            ) {
                try await editor.undo(change)
            }
        }
        .sheet(item: $taggedPhoto) { TagSheet(photoId: $0.id, alsoFor: bundle(of: $0).map(\.id), loader: loader, editor: editor) }
        .sheet(item: $trashForm) { form in
            BatchSheet(form: form) { leaveIfEmptied(by: form.target) }
                .onDisappear { if form.isUncertain { reload() } }
        }
        .sheet(item: $liveVideoForm) { form in
            BatchSheet(form: form) {}
                .onDisappear { if form.isUncertain { reload() } }
        }
        .sheet(item: $borrowedPlace) { target in
            PlaceBorrowSheet(target: target, editor: editor, reload: reload)
        }
        // 고르기만 하는 자리라 시트 대신 iOS 메뉴로 묻는다. 고른 뒤의 장 수 확인과 되돌리기는 다른 삭제와 같은 `trashForm`이다.
        .dialogs { anchor in
            anchor.confirmationDialog(
                BundleTrashChoice.title, isPresented: Binding(get: { trashChoice != nil }, set: { if !$0 { trashChoice = nil } }),
                titleVisibility: .visible, presenting: trashChoice
            ) { choice in
                ForEach(BundleTrashChoice.Option.allCases, id: \.self) { option in
                    Button(choice.title(option), role: .destructive) {
                        trashForm = BatchForm(target: choice.target(option), editor: editor)
                    }
                }
            } message: { _ in
                Text(BundleTrashChoice.message)
            }
        }
        // 묶음의 표지를 휴지통에 보내면 장의 id가 남은 사진으로 바뀐다. 보던 자리를 그 사진으로 옮긴다.
        .onChange(of: pageIds) { followPage() }
        .onAppear(perform: followPage)
        .sheet(item: $editedMemo) { MemoSheet(target: $0, editor: editor, reload: reload) }
        .sheet(item: $editedLink) { LinkSheet(target: $0, editor: editor, reload: reload) }
    }

    private func reload() { Task { await loader.load() } }

    /// 장의 id가 묶음의 표지로 바뀌면 보던 자리를 그리로 옮긴다. 들어올 때 누른 사진이 RAW였거나(RAW만 보이는 그리드),
    /// 보던 표지를 휴지통에 보내 남은 사진이 장을 이을 때다. 누른 사진은 그대로 보여 준다.
    private func followPage() {
        guard !pageIds.contains(photoId), let next = pageIds([photoId]).first, pageIds.contains(next) else { return }
        shownMembers[next] = photoId
        photoId = next
    }

    /// 지금 장의 묶음. 날짜와 태그는 묶음 전체에 쓴다. 묶음이 아니거나 아직 읽지 않았으면 그 사진 한 장이다.
    private func bundle(of photo: Photo) -> [Photo] {
        let members = loader.value?.bundleMembers(of: photo.id) ?? []
        return members.contains(where: { $0.id == photo.id }) ? members : [photo]
    }

    /// 메모와 링크를 두는 사진. 묶음은 표지 한 곳에 둔다. 두 사진에 복사하면 고치거나 지울 때 짝을 맞출 수 없다.
    private var attachmentOwnerId: Photo.ID { members.first?.id ?? shownId }

    /// 보고 있는 파일의 정보에, 묶음이 함께 쓰는 메모와 링크를 얹는다.
    private func bundleInfo(_ library: PhotoLibrary, shown photoId: Photo.ID) -> PhotoInfo? {
        guard let info = library.info(of: photoId, unsavedTags: editor.unsavedTags[photoId] ?? [:]) else { return nil }
        let ownerId = attachmentOwnerId
        guard ownerId != photoId, let owner = library.info(of: ownerId) else { return info }
        return PhotoInfo(
            photo: info.photo, folderPath: info.folderPath, tags: info.tags, memos: owner.memos, links: owner.links, roll: info.roll
        )
    }

    /// 이 장에 남은 사진을 모두 휴지통에 보냈으면 들어온 화면으로 돌아간다. 하나만 보냈으면 남은 사진을 보여준다.
    private func leaveIfEmptied(by target: BatchTarget) {
        let trashed = Set(target.photos.map(\.id))
        if members.allSatisfy({ trashed.contains($0.id) }) { dismiss() }
    }

    /// 비슷한 사진 묶음에서 찾는 사진. RAW와 함께 찍은 사진은 표지만 묶음에 든다(`SimilarLibrary.candidates`).
    private var similarPhotoId: Photo.ID { members.first?.id ?? shownId }

    /// 겹친 묶음의 사진이면 대표로 삼거나 묶음에서 뺀다. 이 앱은 RAW와 JPEG 짝도 묶음이라 불러 글자에는 "비슷한 사진"을 쓴다. 장 수를 묻지 않고 바로 하고, 되돌리기는 탭 아래 알림이 맡는다.
    /// 시안이 없어 위 버튼과 같은 모양으로 둔다(docs/DESIGN.md "비슷한 사진 묶음 관리").
    private func similarRow(_ group: SimilarGroup, count: Int) -> some View {
        let photoId = similarPhotoId
        let isCover = group.coverPhotoId == photoId
        return AdaptiveStack(spacing: 8) {
            Text(isCover ? "비슷한 사진 \(count.photoCountText) · 대표" : "비슷한 사진 \(count.photoCountText)")
                .font(Theme.Fonts.label)
                .foregroundStyle(Theme.Colors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
            if !isCover {
                Button("대표로 삼기") { Task { await editor.editSimilar(.cover(group.id, photoId)) } }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
            }
            Button("비슷한 사진에서 빼기") { Task { await editor.editSimilar(.remove(group.id, photoId)) } }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.label)))
        }
        .disabled(editor.isSavingSimilar)
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 12)
    }

    /// 묶음에서 볼 사진을 고른다. "JPEG · RAW"
    private var memberPicker: some View {
        let members = members
        return SegmentPicker(
            options: members.map(\.id),
            selection: Binding(get: { shownId }, set: { shownMembers[photoId] = $0 }),
            title: { id in members.first { $0.id == id }?.formatTitle ?? "" }
        )
        .padding(.horizontal, Theme.Spacing.screenMargin)
        .padding(.top, 12)
    }

    private func shiftTime(byMinutes minutes: Int, confirmed: TimeShiftTarget) async throws {
        try await editor.shiftTime(of: confirmed, byMinutes: minutes)
    }

    /// 내보내기, 삭제, 즐겨찾기는 내비게이션 막대 오른쪽 아이콘으로 둔다. 뒤로는 시스템 버튼이다.
    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        if let photo = loader.value?.info(of: shownId)?.photo {
            // 내보내기와 즐겨찾기는 그리드처럼 묶음 전체에 한다. 묶음 전체가 한 칸이라 표지의 별이 묶음의 별이다.
            let members = members.isEmpty ? [photo] : members
            let cover = members[0]
            let isFavorite = editor.unsavedFavorites[cover.id] ?? cover.favorite

            ToolbarItemGroup(placement: .topBarTrailing) {
                Group {
                    Button { exportPhotos(members) } label: {
                        HeaderIcon(members.count > 1 ? "이 묶음 내보내기" : "이 사진 내보내기", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        if members.count > 1 {
                            for member in members { trashedBundles[member.id] = members.map(\.id) }
                            trashChoice = BundleTrashChoice(members: members, shown: photo)
                        } else {
                            trashForm = BatchForm(target: BatchTarget(action: .trash, photos: [photo]), editor: editor)
                        }
                    } label: {
                        HeaderIcon(members.count > 1 ? "이 묶음 삭제" : "이 사진 삭제", systemImage: "trash")
                    }
                    Button {
                        for member in members { editor.setFavorite(!isFavorite, for: member.id) }
                    } label: {
                        // 막대의 버튼은 VoiceOver에 선택 상태를 넘기지 않아, 사진 앱처럼 이름으로 지금 상태를 알린다.
                        HeaderIcon(isFavorite ? "즐겨찾기 해제" : "즐겨찾기", systemImage: isFavorite ? "star.fill" : "star")
                    }
                }
                .barTint()
            }
        }
    }
}

/// iOS 26은 막대 바탕을 숨겨 사진이 막대 뒤까지 차고, 버튼은 유리 동그라미 위에 떠서 어떤 사진 위에서도 보인다.
/// 그 아래는 유리 동그라미가 없어 어두운 사진 위에서 ink 아이콘이 묻히므로 막대 바탕(흐린 막)을 그대로 둔다.
private struct PhotoBarBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.toolbarBackground(.hidden, for: .navigationBar)
        } else {
            content.toolbarBackground(.visible, for: .navigationBar)
        }
    }
}
