import SwiftUI

/// 사진 한 장을 크게 보고 정보를 읽는다. 들어온 화면에 보이던 순서대로 좌우로 넘긴다.
/// 사진 앱처럼 들어오면 사진만 보이고, 위로 쓸거나 막대의 i를 누르면 사진이 위로 작아지며 정보가 올라온다(소유자 결정, 2026-12-26).
/// 정보가 열리면 사진과 정보가 한 스크롤로 함께 올라가고, 빠르게 내리면 닫히고 천천히 내리면 스크롤된다(소유자 결정, 2026-12-27).
struct PhotoScreen: View {
    /// 들어온 순간의 목록. 날짜나 즐겨찾기를 바꿔도 보던 사진의 앞뒤가 바뀌지 않게 그대로 둔다.
    let photoIds: [Photo.ID]
    /// 돌아갈 화면의 이름.
    let origin: String
    let repository: any PhotoRepository
    let editor: PhotoEditor

    @Environment(\.dismiss) private var dismiss
    @Environment(\.exportPhotos) private var exportPhotos
    /// 이 화면이 떠 있는 동안 탭 막대를 숨기게 알린다.
    @Environment(\.photoScreenPresence) private var photoScreenPresence
    @State private var presenceId = UUID()
    @Environment(\.photoScreenShown) private var photoScreenShown
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// 칸에서 커져 들어왔으면 있다. 아래로 끌거나 오므려 그 칸으로 돌아간다.
    @Environment(\.photoZoomNamespace) private var zoomNamespace
    @State private var photoId: Photo.ID
    @State private var panel: InfoPanel
    /// 정보가 열린 동안 사진과 정보를 함께 움직이는 바깥 스크롤.
    @State private var infoScroll = InfoScroll()
    @State private var loader: Loader<PhotoLibrary>
    @State private var thumbnails: LargeThumbnails
    @State private var liveVideos: LiveVideos
    /// 동영상 장에서 재생을 누르면 트는 원본. 보이는 장 하나의 것만 든다.
    @State private var videos: PhotoVideos
    @Environment(\.scenePhase) private var scenePhase
    @State private var zoomedOriginal: ZoomedOriginal
    @State private var datedPhoto: Photo?
    @State private var datedRoll: DatedRoll?
    @State private var undoneChange: DateChange?
    @State private var taggedPhoto: Photo?
    @State private var editedMemo: AttachmentTarget<Memo>?
    @State private var editedLink: AttachmentTarget<PhotoLink>?
    /// 정보에서 직접 고른 묶음의 사진(JPEG 또는 RAW). 정보가 열린 동안만 기본값(`defaultMember`)을 이기고, 닫으면 모두 비운다.
    @State private var shownMembers: [Photo.ID: Photo.ID] = [:]
    /// 들어올 때 누른 사진. 그 장은 화면을 나갈 때까지 이 파일을 가리켜 누른 파일과 지워지는 파일이 같다.
    /// 지운 뒤 장이 옮겨 가거나 되돌리기로 돌아와도 새로 적지 않는다.
    private let enteredId: Photo.ID
    /// 장이 넘어가는 동안 true다. 그동안 `photoId`는 아직 앞 장이라, 막대와 정보가 보이는 사진이 아닌 앞 사진을 고친다.
    @State private var isTurning = false
    /// 삭제 버튼에 붙은 확인 창이 묻는 것. 연 순간 보이던 사진으로 정해 두어, 넘어가는 중이나 저장하는 중에 다시 눌러도 다른 사진을 지우지 않는다.
    @State private var trashRequest: PhotoTrashRequest?
    /// 이 화면에서 휴지통으로 보낸 것. 보내기는 `BatchSender`가 줄에서 하고, 끝나면 돌아온 장을 여기서 찾는다.
    @State private var sentTrashes: [SentTrash] = []
    /// 가운데로 줄며 사라지는 중인 장. 다 사라질 때까지는 목록에 남긴다.
    @State private var vanishingId: Photo.ID?
    /// 마지막 장이 다 사라졌는데 아직 저장 중이다. 저장되면 들어온 화면으로 돌아가고, 실패하면 그 장이 돌아온다.
    @State private var leavesAfterTrash = false
    /// 지운 장에서 저절로 옮겨 간 장. 저장에 실패해 지운 장이 돌아오면, 그사이 넘기지 않았을 때만 그 장으로 되돌아간다.
    @State private var landedAfterTrash: (from: Photo.ID, to: Photo.ID)?
    @State private var liveVideoForm: BatchForm?
    @State private var borrowedPlace: PlaceBorrowTarget?
    /// 정보의 폴더 줄에서 옮길 사진. 묶음은 함께 옮긴다.
    @State private var movingPhotos: MovingPhotos?
    /// 편집 화면. 들어갈 때의 사진 한 장을 들고, 장이 넘어가도 따라가지 않는다.
    @State private var editSession: PhotoEditSession?
    /// 지우려던 묶음의 사진마다 그 묶음의 사진 전부. 다시 읽은 목록에는 휴지통에 간 사진이 없어, 남은 사진을 여기서 찾는다.
    @State private var trashedBundles: [Photo.ID: [Photo.ID]] = [:]
    /// 앱이 같이 쓰는 인물 값(`RootView.people`). 얼굴에 이름을 붙이고 떼며, 탭의 알림이 되돌린다.
    @Environment(\.peopleModel) private var sharedPeople
    /// 탭이 인물 값을 두지 않았을 때(이 화면만 띄운 시험) 얼굴을 처음 누르면 만든다.
    @State private var ownPeople: PeopleModel?
    /// 이름을 붙이려고 누른 얼굴. 누른 순간의 얼굴로 정해 두어, 그 뒤 사진을 넘겨도 이 얼굴에만 붙는다.
    @State private var namedFace: FaceNaming?

    private struct FaceNaming: Identifiable {
        let face: PhotoFace
        let model: PeopleModel

        var id: Face.ID { face.id }
    }

    private struct SentTrash {
        /// 확인 창을 연 순간의 장.
        let pageId: Photo.ID
        let ids: Set<Photo.ID>
    }

    private struct MovingPhotos: Identifiable {
        let photos: [Photo]

        var id: Photo.ID { photos[0].id }
    }

    /// 롤 날짜를 바꾸러 들어온 사진과 그 롤.
    private struct DatedRoll: Identifiable {
        let photo: Photo
        let roll: FilmRoll

        var id: Photo.ID { photo.id }
    }

    /// 정보가 열렸을 때의 사진 높이. 시안의 사진 높이 210pt에서 상태 막대 47pt를 뺀 높이다.
    private static let photoHeight: CGFloat = 210 - 47

    /// `showsInfo`면 정보가 열린 채로 시작한다. 메모 모아보기처럼 정보를 보러 들어오는 길에서 쓴다.
    init(
        photoId: Photo.ID, photoIds: [Photo.ID], origin: String, repository: any PhotoRepository, editor: PhotoEditor,
        showsInfo: Bool = false
    ) {
        self.photoIds = photoIds
        self.origin = origin
        self.repository = repository
        self.editor = editor
        _photoId = State(initialValue: photoId)
        enteredId = photoId
        _panel = State(initialValue: InfoPanel(isOpen: showsInfo))
        _loader = State(initialValue: PhotoLibrary.loader(repository: repository, editor: editor))
        _thumbnails = State(initialValue: LargeThumbnails(repository: repository))
        _liveVideos = State(initialValue: LiveVideos(repository: repository))
        _videos = State(initialValue: PhotoVideos(repository: repository))
        _zoomedOriginal = State(initialValue: ZoomedOriginal(repository: repository))
    }

    /// 넘겨 볼 장. 묶음은 표지 한 장이고, 표지가 휴지통에 가면 남은 사진이 그 자리를 잇는다.
    private var pageIds: [Photo.ID] { pageIds(photoIds) }

    private func pageIds(_ photoIds: [Photo.ID]) -> [Photo.ID] {
        guard let library = loader.value else { return photoIds }
        // 줄을 돌아 만드는 값이라 장마다 다시 만들지 않는다.
        let trashing = trashingIds
        return library.pageIds(photoIds.map { id in
            guard let bundle = trashedBundles[id], library.info(of: id) == nil else { return id }
            return bundle.first { library.info(of: $0) != nil } ?? id
        })
        .filter { id in
            // 사라지는 중인 장은 저장이 먼저 끝나도 다 사라질 때까지 남긴다.
            if id == vanishingId { return true }
            // 휴지통에 갔거나 보내는 중인 사진만 남은 장은 뺀다.
            let members = library.bundleMembers(of: id)
            return !members.isEmpty && !members.allSatisfy { trashing.contains($0.id) }
        }
    }

    /// 휴지통으로 보내는 중이거나, 끝났지만 이 화면이 아직 결과를 넣지 않은 사진. 다른 화면에서 보낸 것도 든다.
    /// 실패하면 빠져 장이 제자리로 돌아온다. 사진 정보에서 옮긴 사진은 들지 않아 보던 장에 남는다.
    private var trashingIds: Set<Photo.ID> { editor.batchSender.trashingIds(shownEditCount: loader.appliedEditCount) }

    /// 지금 장의 묶음에서 휴지통 밖에 있는 사진. 묶음이 아니면 한 장이다.
    private var members: [Photo] { loader.value?.bundleMembers(of: photoId) ?? [] }

    /// 정보, 막대의 문구, 지워지는 파일이 모두 이 값을 쓴다. 정보가 열린 동안 정보에서 고른 것이 있으면 그것이고,
    /// 아니면 기본값이다. 기본값은 들어올 때 누른 사진이 이 장에 남아 있으면 그 사진, 아니면 표지다.
    private var shownId: Photo.ID {
        let members = members
        let chosen = panel.showsInfo ? shownMembers[photoId] : nil
        if let chosen, members.contains(where: { $0.id == chosen }) { return chosen }
        if members.contains(where: { $0.id == enteredId }) { return enteredId }
        return members.first?.id ?? photoId
    }

    var body: some View {
        GeometryReader { geometry in
            let statusBar = geometry.safeAreaInsets.top
            // 아래 막대는 안전 영역에 들어 있어, 사진만 볼 때도 사진이 아래 막대 위에서 끝난다.
            let wholeHeight = geometry.size.height + statusBar
            let openHeight = Self.photoHeight + statusBar
            let progress = panel.progress
            // 끝을 넘겨 끌 때도 사진이 사진만인 자리보다 커지거나 열린 자리보다 작아지지 않게 둔다.
            let photoHeight = wholeHeight - (wholeHeight - openHeight) * min(max(progress, 0), 1)

            // 정보가 열린 동안만 스크롤된다. 사진만 볼 때는 위아래 끌기를 사진 칸(`Pager`)이 받아 정보를 올리거나 iOS의 닫기에 넘긴다.
            ScrollView {
                VStack(spacing: 0) {
                    PhotoPager(
                        photoIds: pageIds,
                        photoId: $photoId,
                        thumbnails: thumbnails,
                        liveVideos: liveVideos,
                        videos: videos,
                        original: zoomedOriginal,
                        fill: progress,
                        photo: { loader.value?.info(of: $0)?.photo },
                        bundle: { loader.value?.bundleMembers(of: $0) ?? [] },
                        // 사진 앱처럼 정보가 열렸을 때 사진을 누르면 닫힌다. 사진만 볼 때 손가락으로 누르는 일은 아직 없다.
                        tap: .init(
                            touch: panel.isOpen ? { closeInfo() } : nil,
                            voiceOver: { toggleInfo() },
                            hint: panel.isOpen ? "두 번 탭하면 정보를 닫아요" : "두 번 탭하면 정보를 열어요"
                        ),
                        isTurning: $isTurning,
                        // 정보가 열린 동안의 위아래 끌기는 바깥 스크롤이 받는다.
                        verticalDrag: panel.isOpen ? nil : (
                            changed: { panel.drag(lift: $0, over: wholeHeight - openHeight) },
                            ended: { velocity in releaseDrag(velocity: velocity, over: wholeHeight - openHeight) },
                            cancelled: { cancelDrag() }
                        ),
                        dismiss: PhotoZoomTransition.isActive(namespace: zoomNamespace, reduceMotion: reduceMotion) ? { dismiss() } : nil,
                        vanishing: vanishingId
                    )
                    // 사라지는 동안은 넘기거나 누르지 않는다. 그 장은 이미 지운 사진이다.
                    .allowsHitTesting(vanishingId == nil)
                    .overlay(alignment: .bottom) {
                        // 사진만 볼 때는 사진이 아래 막대 바로 위까지 차서 경계선 없이 이어진다.
                        if panel.showsInfo { Theme.Colors.rule.frame(height: Theme.Shape.outline) }
                    }
                    .frame(height: photoHeight)
                    if panel.showsInfo { info }
                }
                .offset(y: -panel.shift)
                // 스크롤 안에서도 사진이 상태 막대 뒤까지 찬다. 스크롤이 위 안전 영역만큼 내용을 내리지 않게 한다.
                .ignoresSafeArea(edges: .top)
                .background {
                    InfoScrollAnchor(
                        scroll: infoScroll,
                        pulled: { panel.drag(lift: -$0, over: wholeHeight - openHeight) },
                        released: { scrolled, pulled, velocity in
                            let distance = wholeHeight - openHeight
                            release(InfoPanel.release(pulled: pulled, over: distance, velocity: velocity), velocity: velocity, over: distance)
                        }
                    )
                    .accessibilityHidden(true)
                }
            }
            .scrollDisabled(!panel.isOpen)
            // 정보가 짧아도(읽는 중, 읽기 실패 포함) 위아래로 끌 수 있어야 내려서 닫힌다. 크기에 따라 끄면 스크롤이 끌기를 시작하지 않는다.
            // 짧을 때 위로 튀는 것은 `InfoScroll`이 막아 그대로 둔다.
            .scrollBounceBehavior(.always)
            .scrollIndicators(panel.isOpen ? .automatic : .hidden)
            .modifier(NoTopEdgeEffect())
            .accessibilityIdentifier("사진 화면")
            .ignoresSafeArea(edges: .top)
            // 시트에서 키보드가 올라와도 정보의 기본 높이가 바뀌지 않게 한다.
            .ignoresSafeArea(.keyboard)
            // 사진 앱처럼 이 화면에서는 탭 막대를 숨기고 아래 막대를 쓴다. 되돌리기 알림은 아래 막대 위에 뜨게 그 높이를 알린다.
            .onAppear { photoScreenPresence(presenceId, geometry.safeAreaInsets.bottom) }
            .onChange(of: geometry.safeAreaInsets.bottom) { photoScreenPresence(presenceId, geometry.safeAreaInsets.bottom) }
            .onDisappear { photoScreenPresence(presenceId, nil) }
        }
        .onChange(of: photoId, initial: true) { photoScreenShown(photoId) }
        .background(Theme.Colors.paper)
        // 손을 떼거나 i를 누른 뒤 정보가 움직이는 동안 그릴 때마다 자리를 센다(`InfoSpring`).
        .background {
            if panel.isMoving {
                FrameTicker { panel.tick(at: $0) }.accessibilityHidden(true)
            }
        }
        // 정보가 열린 동안은 아래로 끌어도 정보만 닫거나 스크롤하고, 장이 넘어가는 동안은 아직 앞 사진의 칸으로 돌아가게 되어
        // iOS의 닫는 손가락을 끈다. 뒤로 버튼과 왼쪽 끝 돌아가기는 그대로다.
        // 동영상의 진행 막대를 끄는 손가락으로도 닫히지 않는다.
        .background { DismissLock(isLocked: panel.showsInfo || isTurning || videos.isScrubbing).accessibilityHidden(true) }
        .photoZoomDestination(photoId)
        // 사진이 막대 뒤까지 차고, 버튼만 사진 위에 뜬다. 제목은 보이지 않게 두고 다음 화면의 뒤로 버튼과 길게 눌러 고르는 목록에만 쓴다.
        .navigationTitle("사진")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(PhotoBarBackground())
        .toolbar {
            // 사진 앱처럼 가운데에 찍은 날과 시각을 둔다. 읽기 전과 정보가 열린 동안은 비워 둔다.
            // 정보가 열리면 작아진 사진이 막대 뒤에 오고, 찍은 날은 정보의 첫 칸이 보여 준다.
            ToolbarItem(placement: .principal) { takenTitle(panel.showsInfo ? nil : loader.value?.info(of: shownId)?.photo) }
            controls
        }
        .toolbar(.visible, for: .bottomBar)
        // 정보는 닫히면 사라지고, 넘기면 새로 만들어진다. 그래도 읽기와 별은 이어져야 해서 화면에 단다.
        .loads(loader)
        // 사진 정보에서 새 폴더로 옮긴 것은 시트가 닫힌 뒤 서버에 들어가고, 저장된 수정은 폴더 id만 바꾼다.
        // 이 화면이 모르는 폴더가 생겼을 때만 다시 읽어 폴더 줄에 새 폴더 이름이 나온다. 그사이 다른 장으로 넘겨도 같다.
        // 쓸 때마다 읽으면 이어 지우는 동안 목록 전체를 거듭 받는다. 보던 장은 들어올 때의 목록(`photoIds`)이라 넘어가지 않는다.
        .onChange(of: loader.appliedEditCount) {
            if loader.value?.hasUnknownFolder(among: photoIds) == true { reload() }
        }
        .onChange(of: trashingIds) { settleTrashes() }
        // 확인 창은 연 장에만 묶는다. 앞 장의 삭제가 실패해 화면이 그 장으로 돌아가면 창을 닫아, 보이는 사진과 지울 사진이 어긋나지 않게 한다.
        .onChange(of: photoId) { if trashRequest?.pageId != photoId { trashRequest = nil } }
        .sheet(item: $movingPhotos) { moving in
            PhotoMoveSheet(photos: moving.photos, repository: repository, editor: editor)
        }
        .sheet(item: $datedPhoto) { photo in
            // 묶음은 한 장처럼 다뤄 날짜를 함께 바꾼다. 한쪽만 바뀌면 그리드에서 두 칸으로 갈라진다.
            let photos = bundle(of: photo)
            DateSheet(
                dayTitle: "날짜 바꾸기", dayForm: TakenDateForm(photo: photo),
                target: TimeShiftTarget(photo: photo, photos: photos), shift: shiftTime
            ) { form, showShift in
                TakenDateSheet(photo: photo, form: form, count: photos.count, showShift: showShift, repository: repository) {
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
        .sheet(item: $liveVideoForm) { form in
            BatchSheet(form: form) {}
                .onDisappear { if form.isUncertain { reload() } }
        }
        .sheet(item: $borrowedPlace) { target in
            PlaceBorrowSheet(target: target, editor: editor, reload: reload)
        }
        // 보던 장이 빠지면 다음 장으로 간다. 묶음의 표지만 휴지통에 갔으면 남은 사진이 그 자리를 잇는다.
        .onChange(of: pageIds) { before, after in followRemoval(before: before, after: after) }
        // 끌다 말거나 열었다 닫아도 정보에서 고른 것만 비운다. 들어올 때 누른 사진은 그대로다.
        .onChange(of: panel.showsInfo) { _, shows in if !shows { shownMembers = [:] } }
        // 다른 사진의 정보는 맨 위부터 보여준다. 묶음에서 JPEG와 RAW를 바꿔도 같다.
        .onChange(of: shownId) { infoScroll.scrollToTop() }
        .onAppear(perform: followPage)
        // 편집 화면을 열거나 지우는 중이면 놓고, 삭제를 묻는 동안은 멈춘다. 앱이 뒤로 가면 놓고, 잠깐 가려지면 멈춘다.
        .onChange(of: editSession != nil || vanishingId != nil) { _, leaves in if leaves { videos.release() } }
        .onChange(of: trashRequest != nil) { _, asks in if asks { videos.pause() } }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: videos.release()
            case .inactive: videos.pause()
            default: break
            }
        }
        .fullScreenCover(item: $editSession) { PhotoEditScreen(session: $0, repository: repository) }
        .sheet(item: $namedFace) { PhotoFaceSheet(target: $0.face, model: $0.model, repository: repository) }
        .sheet(item: $editedMemo) { MemoSheet(target: $0, editor: editor, reload: reload) }
        .sheet(item: $editedLink) { LinkSheet(target: $0, editor: editor, reload: reload) }
    }

    private func reload() { Task { await loader.load() } }

    /// 정보를 열고 닫는다. 놓은 빠르기(pt/초, 위로가 +)를 이어받아 멈추고, 움직이는 중에 다시 잡을 수 있다.
    /// 움직임 줄이기를 켰으면 미끄러지지 않고 바로 바뀐다.
    private func move(open: Bool, velocity: CGFloat = 0, over distance: CGFloat = 1) {
        if reduceMotion { return panel.jump(open: open) }
        panel.move(open: open, velocity: velocity, over: distance, at: Date.timeIntervalSinceReferenceDate)
    }

    private func toggleInfo() {
        if panel.isOpen { closeInfo() } else { move(open: true) }
    }

    /// 사진만 보이던 데서 끌던 손을 뗐다.
    private func releaseDrag(velocity: CGFloat, over distance: CGFloat) {
        guard let progress = panel.dragProgress else { return }
        move(open: InfoPanel.opens(at: progress, velocity: velocity), velocity: velocity, over: distance)
    }

    /// 둘째 손가락이 닿아 끌기를 거뒀다. 놓은 자리가 아니라 잡기 전에 가던 쪽으로 돌아간다.
    private func cancelDrag() {
        guard panel.dragProgress != nil else { return }
        if reduceMotion { return panel.jump(open: panel.isOpen) }
        panel.cancelDrag(at: Date.timeIntervalSinceReferenceDate)
    }

    /// 정보를 닫는다. 정보를 더 올려 봤으면 스크롤을 맨 위로 되돌리되 그만큼 위로 옮겨 그려, 보이던 자리에서 닫히기 시작한다.
    /// 옮겨 그린 거리는 닫히는 만큼 함께 줄어든다(`InfoPanel.shift`).
    private func closeInfo(velocity: CGFloat = 0, over distance: CGFloat = 1) {
        let scrolled = infoScroll.offset
        if scrolled > 0 {
            infoScroll.scrollToTop()
            panel.keepPlace(scrolledBack: scrolled)
        }
        move(open: false, velocity: velocity, over: distance)
    }

    /// 정보가 열린 채 끌던 손을 뗐다.
    private func release(_ release: InfoPanel.Release, velocity: CGFloat, over distance: CGFloat) {
        switch release {
        case .close: closeInfo(velocity: velocity, over: distance)
        case .open: move(open: true, velocity: velocity, over: distance)
        // 기본 높이 아래로 내렸다가 다시 올라와 스크롤로 끝났다.
        case .scroll: if panel.dragProgress != nil { panel.settle(.scroll) }
        }
    }

    private var info: some View {
        VStack {
            LoadableContent(loader: loader, failureMessage: "사진 정보를 불러오지 못했어요") { library in
                let photoId = shownId
                if members.count > 1 { memberPicker }
                if let stack = library.stack(of: similarPhotoId) { similarRow(stack.group, count: stack.count) }
                if let info = bundleInfo(library, shown: photoId) {
                    PhotoInfoView(
                        info: info,
                        repository: repository,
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
                        },
                        moveFolder: { movingPhotos = MovingPhotos(photos: bundle(of: info.photo)) },
                        nameFace: { namedFace = FaceNaming(face: $0, model: people()) },
                        unnameFace: { unname($0, in: library) },
                        unnamingFaceIds: (sharedPeople ?? ownPeople)?.unnamingFaceIds ?? []
                    )
                } else {
                    MessageText("사진을 찾을 수 없어요")
                        .padding(.top, 16)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("사진 정보")
        // 넘어가는 동안 보이는 정보는 앞 사진의 것이다. 모양은 두고 누르기만 막아 빠르게 넘길 때 깜빡이지 않는다.
        .allowsHitTesting(!isTurning)
        // 다른 사진의 정보는 새로 만든다(펼친 EXIF 같은 상태를 잇지 않는다).
        .id(shownId)
    }

    private func people() -> PeopleModel {
        if let sharedPeople { return sharedPeople }
        if let ownPeople { return ownPeople }
        let made = PeopleModel(repository: repository, editor: editor)
        ownPeople = made
        return made
    }

    /// 이름 붙은 얼굴에 "이 사람이 아니에요"를 눌렀다. 연결 보기의 떼기와 같은 길로 보낸다(`PeopleModel.unname`).
    private func unname(_ face: PhotoFace, in library: PhotoLibrary) {
        guard let target = library.unnameTarget(of: face, unsavedTags: editor.unsavedTags[face.photoId] ?? [:]) else { return }
        let model = people()
        Task { await model.unname(target) }
    }

    /// 장의 id가 묶음의 표지로 바뀌면 보던 자리를 그리로 옮긴다. 들어올 때 누른 사진이 RAW였거나(RAW만 보이는 그리드),
    /// 보던 표지를 휴지통에 보내 남은 사진이 장을 이을 때다. 어느 파일을 가리킬지는 `shownId`가 정한다.
    private func followPage() {
        guard !pageIds.contains(photoId), let next = pageIds([photoId]).first, pageIds.contains(next) else { return }
        photoId = next
    }

    /// 보던 장이 목록에서 빠졌다. 묶음의 남은 사진이 잇지 못하면 들어온 순서에서 다음 장, 마지막이었으면 앞 장으로 간다.
    /// 남은 장이 없으면 들어온 화면으로 돌아간다. 보내는 중이면 실패해 돌아올 수 있어 저장이 끝날 때까지 기다린다.
    private func followRemoval(before: [Photo.ID], after: [Photo.ID]) {
        guard !after.contains(photoId) else { return }
        if let successor = pageIds([photoId]).first, after.contains(successor) { return photoId = successor }
        guard let next = PageAfterRemoval.next(from: photoId, before: before, after: after) else {
            leaveIfTrashEmptied()
            return
        }
        // 알림의 다시 시도처럼 이 화면의 삭제 버튼 밖에서 보낸 것도, 실패해 돌아오면 이 장으로 되돌아오게 적어 둔다.
        let hidden = Set(loader.value?.bundleMembers(of: photoId).map(\.id) ?? []).intersection(trashingIds)
        if !hidden.isEmpty, !sentTrashes.contains(where: { $0.pageId == photoId }) {
            sentTrashes.append(SentTrash(pageId: photoId, ids: hidden))
        }
        landedAfterTrash = (photoId, next)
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
            photo: info.photo, folderPath: info.folderPath, tags: info.tags, memos: owner.memos, links: owner.links, roll: info.roll,
            faces: info.faces
        )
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

    /// 찍은 곳 기준의 날짜와 시각 두 줄. "2026.12.18 금", "12:10"
    /// 세로로 꽉 찬 사진은 이 자리까지 올라와서, 뒤로 버튼과 같은 유리 알약 위에 둬 어떤 사진에서도 읽히게 한다.
    @ViewBuilder
    private func takenTitle(_ photo: Photo?) -> some View {
        if let photo {
            let clock = photo.localClock
            VStack(spacing: 0) {
                Text(DayText.withWeekday(clock.gmtDay))
                    .foregroundStyle(.primary)
                Text(clock.gmtClock)
                    .foregroundStyle(.secondary)
            }
            .font(Theme.Fonts.meta(.small))
            .lineLimit(1)
            .modifier(TitleGlass())
            .accessibilityElement(children: .combine)
        } else {
            Text(verbatim: "").accessibilityHidden(true)
        }
    }

    /// 사진 앱처럼 내보내기, 즐겨찾기, 정보, 편집, 삭제를 아래 막대에 고르게 둔다. 위 막대에는 시스템 뒤로 버튼만 남는다.
    @ToolbarContentBuilder
    private var controls: some ToolbarContent {
        ToolbarItemGroup(placement: .bottomBar) {
            Group {
                let photo = loader.value?.info(of: shownId)?.photo
                exportButton(photo)
                Spacer()
                favoriteButton(photo)
                Spacer()
                // 정보를 읽지 못했을 때도 열어서 다시 시도할 수 있어야 해서, 읽기와 상관없이 누를 수 있다.
                // 장이 넘어가는 동안은 앞 사진의 정보가 열려 다른 버튼처럼 듣지 않는다.
                Button {
                    guard !isTurning else { return }
                    toggleInfo()
                } label: {
                    // 막대의 버튼은 VoiceOver에 선택 상태를 넘기지 않아, 즐겨찾기처럼 이름으로 지금 상태를 알린다.
                    HeaderIcon(panel.isOpen ? "정보 닫기" : "정보 보기", systemImage: panel.isOpen ? "info.circle.fill" : "info.circle")
                }
                Spacer()
                editButton(photo)
                Spacer()
                trashButton(photo)
            }
            .barTint()
        }
    }

    /// 내보내기와 즐겨찾기, 삭제는 그리드처럼 묶음 전체에 한다. 묶음 전체가 한 칸이라 표지의 별이 묶음의 별이다.
    /// 읽기 전에는 무엇을 다룰지 몰라 자리만 두고 누를 수 없다. 자리가 비면 i가 옆으로 밀린다.
    /// 장이 넘어가는 동안은 앞 사진을 다루게 되어 누르기를 무시한다(`pressedMembers`). 꺼진 모양으로 바꾸면 빠르게 넘길 때 깜빡여 모양은 둔다.
    private func controlMembers(_ photo: Photo?) -> [Photo] {
        guard let photo else { return [] }
        return members.isEmpty ? [photo] : members
    }

    /// 누른 순간의 대상. 막대의 버튼은 앞서 그린 때의 동작을 들고 있기도 해서, 그린 때의 값을 쓰면 잇달아 누를 때 같은 값을 다시 쓴다.
    /// 장이 넘어가는 동안은 앞 사진이라 nil이다.
    private func pressedMembers() -> (shown: Photo, members: [Photo])? {
        guard !isTurning, vanishingId == nil, let photo = loader.value?.info(of: shownId)?.photo else { return nil }
        return (photo, controlMembers(photo))
    }

    private func isFavorite(_ members: [Photo]) -> Bool {
        members.first.map { editor.unsavedFavorites[$0.id] ?? $0.favorite } ?? false
    }

    private func exportButton(_ photo: Photo?) -> some View {
        let members = controlMembers(photo)
        return Button {
            guard let pressed = pressedMembers() else { return }
            videos.pause()
            exportPhotos(pressed.members)
        } label: {
            HeaderIcon(members.count > 1 ? "이 묶음 내보내기" : "이 사진 내보내기", systemImage: "square.and.arrow.up")
        }
        .disabled(members.isEmpty)
    }

    private func favoriteButton(_ photo: Photo?) -> some View {
        let members = controlMembers(photo)
        let isFavorite = isFavorite(members)
        return Button {
            guard let pressed = pressedMembers() else { return }
            let isOn = !self.isFavorite(pressed.members)
            for member in pressed.members { editor.setFavorite(isOn, for: member.id) }
        } label: {
            // 막대의 버튼은 VoiceOver에 선택 상태를 넘기지 않아, 사진 앱처럼 이름으로 지금 상태를 알린다.
            HeaderIcon(isFavorite ? "즐겨찾기 해제" : "즐겨찾기", systemImage: isFavorite ? "star.fill" : "star")
        }
        .disabled(members.isEmpty)
    }

    /// 사진 앱처럼 정보와 삭제 사이에 둔다. 보이는 파일 한 장을 편집하고, RAW를 보는 동안과 동영상은 누를 수 없다.
    private func editButton(_ photo: Photo?) -> some View {
        Button {
            guard let (photo, _) = pressedMembers(), photo.canEdit else { return }
            editSession = PhotoEditSession(photo: photo, editor: editor)
        } label: {
            HeaderIcon("편집", systemImage: "slider.horizontal.3")
        }
        .disabled(!(photo?.canEdit ?? false))
    }

    /// 사진 앱처럼 버튼에서 작은 확인 창이 나온다(WWDC25 "Build a SwiftUI app with the new design"). 바깥을 누르면 닫힌다.
    private func trashButton(_ photo: Photo?) -> some View {
        let members = controlMembers(photo)
        return Button {
            guard let (photo, members) = pressedMembers() else { return }
            trashRequest = PhotoTrashRequest(pageId: photoId, members: members, shown: photo)
        } label: {
            HeaderIcon(members.count > 1 ? "이 묶음 삭제" : "이 사진 삭제", systemImage: "trash")
        }
        .disabled(members.isEmpty)
        .confirmationDialog(
            "삭제", isPresented: Binding(get: { trashRequest != nil }, set: { if !$0 { trashRequest = nil } }),
            titleVisibility: .hidden, presenting: trashRequest
        ) { request in
            ForEach(request.options, id: \.self) { option in
                Button(request.title(option), role: .destructive) { trash(request, option) }
            }
        } message: { request in
            Text(request.message)
        }
    }

    /// 확인한 사진을 휴지통으로 보낸다. 답을 기다리지 않고 장이 가운데로 줄며 사라지고 다음 사진이 들어온다.
    /// 보내기는 옮기기, 그리드 삭제와 같은 줄(`BatchSender`)에서 차례로 한다. 실패하면 그 사진이 제자리에 돌아오고
    /// 이유와 다시 시도는 아래 막대 위 알림에, 되돌리기도 같은 자리에 나온다.
    private func trash(_ request: PhotoTrashRequest, _ option: PhotoTrashRequest.Option) {
        let form = BatchForm(target: request.target(option), editor: editor)
        let ids = form.target.changingIds
        // 다시 읽은 목록에는 휴지통에 간 사진이 없어, 남은 사진이 장을 이을 수 있게 묶음을 적어 둔다.
        if request.isBundle { for member in request.members { trashedBundles[member.id] = request.members.map(\.id) } }
        sentTrashes.append(SentTrash(pageId: request.pageId, ids: ids))
        editor.batchSender.send(form)
        if request.members.allSatisfy({ ids.contains($0.id) }) { vanish(request.pageId) }
    }

    /// 휴지통으로 보낸 것이 끝났다. 줄은 끝난 결과를 이 화면이 넣은 뒤에 숨김을 풀어, 그때 사진이 남아 있으면 보내지 못한 것이다.
    /// 돌아온 장은 그사이 넘기지 않았을 때만 다시 보여 준다. 다른 장을 보고 있으면 그대로 둔다.
    private func settleTrashes() {
        let trashing = trashingIds
        let done = sentTrashes.filter { $0.ids.isDisjoint(with: trashing) }
        sentTrashes.removeAll { $0.ids.isDisjoint(with: trashing) }
        for trash in done where trash.ids.contains(where: { loader.value?.info(of: $0) != nil }) {
            if vanishingId == trash.pageId {
                vanishingId = nil
                leavesAfterTrash = false
            }
            if let landed = landedAfterTrash, landed.from == trash.pageId, landed.to == photoId {
                photoId = trash.pageId
            }
        }
        leaveIfTrashEmptied()
    }

    /// 남은 장이 없으면 들어온 화면으로 돌아간다. 휴지통으로 보내는 중인 것이 있으면 실패해 돌아올 수 있어 모두 끝날 때까지 기다린다.
    /// 마지막 장이 사라진 채 기다리다 앞의 삭제가 실패해 장이 돌아왔으면 사라진 장을 놓아 그 장이 들어오게 한다.
    private func leaveIfTrashEmptied() {
        guard loader.value != nil else { return }
        if let parked = vanishingId {
            guard leavesAfterTrash else { return }
            if pageIds.contains(where: { $0 != parked }) {
                vanishingId = nil
                leavesAfterTrash = false
                return
            }
        } else if !pageIds.isEmpty {
            return
        }
        if trashingIds.isEmpty { dismiss() }
    }

    /// 장이 가운데로 줄며 사라진 뒤 목록에서 빼, 다음 장이 들어오게 한다. 남는 장이 없으면 저장이 끝날 때까지 사라진 채 기다린다.
    private func vanish(_ pageId: Photo.ID) {
        vanishingId = pageId
        Task {
            try? await Task.sleep(for: .seconds(PhotoPager.vanishDuration(reduceMotion: reduceMotion)))
            guard vanishingId == pageId else { return }
            let isLast = !pageIds.contains { $0 != pageId }
            guard !isLast else {
                leavesAfterTrash = true
                leaveIfTrashEmptied()
                return
            }
            vanishingId = nil
        }
    }
}

/// 위 막대 가운데 날짜의 바탕. iOS 26은 막대의 버튼처럼 유리 알약에 두고, 그 아래는 막대 바탕이 있어 그대로 둔다.
private struct TitleGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
        } else {
            content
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

/// iOS 26은 위 막대 아래로 스크롤된 내용을 흐리게 덮는다. 사진은 늘 막대 뒤까지 차 있어 사진 위쪽이 어둡게 보여, 스크롤로 바꾸기 전처럼 덮지 않는다.
private struct NoTopEdgeEffect: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}
