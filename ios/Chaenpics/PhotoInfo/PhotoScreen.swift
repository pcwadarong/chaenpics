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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.exportPhotos) private var exportPhotos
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

    var body: some View {
        GeometryReader { geometry in
            let statusBar = geometry.safeAreaInsets.top

            VStack(spacing: 0) {
                PhotoPager(
                    photoIds: photoIds,
                    photoId: $photoId,
                    thumbnails: thumbnails,
                    liveVideos: liveVideos,
                    showsWholePhoto: showsWholePhoto,
                    photo: { loader.value?.info(of: $0)?.photo },
                    toggleSize: { withAnimation(.easeOut(duration: 0.2)) { showsWholePhoto.toggle() } }
                )
                .overlay(alignment: .bottom) {
                    // 크게 볼 때는 바로 아래 탭 막대의 선과 겹쳐 두 줄로 보인다.
                    if !showsWholePhoto { Theme.Colors.ink.frame(height: Theme.Shape.outline) }
                }
                .overlay(alignment: .top) {
                    controls
                        .padding(.horizontal, 16)
                        .padding(.top, statusBar)
                }
                .frame(height: showsWholePhoto ? geometry.size.height + statusBar : Self.photoHeight + statusBar)
                if !showsWholePhoto {
                    ScrollView {
                        LoadableContent(loader: loader, failureMessage: "사진 정보를 불러오지 못했어요") { library in
                            if let info = library.info(of: photoId, unsavedTags: editor.unsavedTags[photoId] ?? [:]) {
                                PhotoInfoView(
                                    info: info,
                                    dateChange: editor.lastDateChange(of: photoId),
                                    changeDate: { datedPhoto = info.photo },
                                    changeRollDate: { datedRoll = DatedRoll(photo: info.photo, roll: $0) },
                                    undoDateChange: { undoneChange = $0 },
                                    changeTags: { taggedPhoto = info.photo },
                                    editMemo: {
                                        editedMemo = AttachmentTarget(owner: .photo(info.photo.id), item: $0, items: info.memos)
                                    },
                                    editLink: {
                                        editedLink = AttachmentTarget(owner: .photo(info.photo.id), item: $0, items: info.links)
                                    },
                                    removedMemo: editor.lastRemoved(.memo, of: .photo(photoId)),
                                    removedLink: editor.lastRemoved(.link, of: .photo(photoId)),
                                    undoRemoval: { removed in Task { await editor.undo(removed) } }
                                )
                            } else {
                                MessageText("사진을 찾을 수 없어요")
                                    .padding(.top, 16)
                            }
                        }
                    }
                    .accessibilityIdentifier("사진 정보")
                    // 다른 사진의 정보는 맨 위부터 보여준다.
                    .id(photoId)
                }
            }
            .ignoresSafeArea(edges: .top)
        }
        .background(Theme.Colors.paper)
        // 사진을 크게 보면 정보가 사라지고, 넘기면 새로 만들어진다. 그래도 읽기와 별은 이어져야 해서 화면에 단다.
        .loads(loader)
        .sheet(item: $datedPhoto) { photo in
            DateSheet(target: TimeShiftTarget(photo: photo, photos: [photo]), shift: shiftTime) { showShift in
                TakenDateSheet(photo: photo, showShift: showShift) {
                    try await editor.save(PhotoEdits(takenAtOverride: $0), for: photo.id)
                }
            }
        }
        .sheet(item: $datedRoll) { dated in
            DateSheet(target: TimeShiftTarget(photo: dated.photo, roll: dated.roll), shift: shiftTime) { showShift in
                RollDateSheet(photo: dated.photo, roll: dated.roll, showShift: showShift) { day, confirmed in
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
        .sheet(item: $taggedPhoto) { TagSheet(photoId: $0.id, loader: loader, editor: editor) }
        .sheet(item: $editedMemo) { MemoSheet(target: $0, editor: editor, reload: reload) }
        .sheet(item: $editedLink) { LinkSheet(target: $0, editor: editor, reload: reload) }
    }

    private func reload() { Task { await loader.load() } }

    private func shiftTime(byMinutes minutes: Int, confirmed: TimeShiftTarget) async throws {
        try await editor.shiftTime(of: confirmed, byMinutes: minutes)
    }

    private var controls: some View {
        HStack(alignment: .top, spacing: 8) {
            Button {
                dismiss()
            } label: {
                Text("← \(origin)")
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                    .accessibilityLabel("\(origin) 화면으로 돌아가기")
            }
            .buttonStyle(OutlineButtonStyle(height: 36, horizontalPadding: 10, typeface: .meta))
            .frame(maxWidth: .infinity, alignment: .leading)
            if let photo = loader.value?.info(of: photoId)?.photo {
                let isFavorite = editor.unsavedFavorites[photoId] ?? photo.favorite

                Button { exportPhotos([photo]) } label: {
                    Text("내보내기")
                        .minimumScaleFactor(0.5)
                        .accessibilityLabel("이 사진 내보내기")
                }
                .buttonStyle(OutlineButtonStyle(height: 36, horizontalPadding: 10, typeface: .body(Theme.Fonts.label)))
                Button {
                    editor.setFavorite(!isFavorite, for: photoId)
                } label: {
                    Text(isFavorite ? "★" : "☆")
                        .frame(minWidth: Theme.Spacing.minTouchTarget - Theme.Shape.outline * 2)
                        .accessibilityLabel("즐겨찾기")
                }
                .buttonStyle(OutlineButtonStyle(
                    height: 36,
                    horizontalPadding: 0,
                    prominence: isFavorite ? .selected : .normal,
                    typeface: .body(Theme.Fonts.symbol)
                ))
                .accessibilityAddTraits(isFavorite ? .isSelected : [])
            }
        }
    }
}
