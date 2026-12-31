import SwiftUI

struct FavoritesScreen: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor
    /// 위젯으로 즐겨찾기 안의 사진을 열 때만 있다.
    @Binding var opening: InPlaceOpening?
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<FavoritePhotos>
    /// 위젯으로 연 사진의 칸. 넘겨 보다 돌아오면 마지막 사진의 칸으로 바뀐다.
    @State private var reveal: GridReveal?

    init(
        repository: any PhotoRepository, editor: PhotoEditor, opening: Binding<InPlaceOpening?> = .constant(nil),
        open: @escaping (FolderRoute) -> Void
    ) {
        self.repository = repository
        self.editor = editor
        _opening = opening
        self.open = open
        _loader = State(initialValue: Loader(editor: editor) {
            try await FavoritePhotos(all: repository.allPhotos())
        })
    }

    var body: some View {
        // 휴지통으로 보내는 중인 사진은 칸과 장 수에서 뺀다. 실패하면 돌아온다(`BatchSender`).
        let trashing = editor.batchSender.trashingIds(shownEditCount: loader.appliedEditCount)
        let shown = loader.value?.photos.filter { !trashing.contains($0.id) }
        SubScreen(title: "즐겨찾기", meta: shown?.count.photoCountText) {
            LoadableView(loader: loader, failureMessage: "즐겨찾기를 불러오지 못했어요") { _ in
                let photos = shown ?? []
                if photos.isEmpty {
                    MessageText("즐겨찾기한 사진이 없어요")
                } else {
                    PhotoGrid(
                        sections: Self.sections(photos), repository: repository, editCount: loader.appliedEditCount,
                        actions: .init(open: { open(Self.route($0.id, in: photos)) }, toggleStack: { _ in }),
                        reveal: reveal,
                        revealed: { reveal = nil }
                    )
                }
            }
        }
        .opensInPlace($opening, sections: shown.map(Self.sections), reveal: $reveal) { photoId, isAlone in
            open(isAlone ? .photo(photoId, in: [photoId], from: Self.origin) : Self.route(photoId, in: shown ?? []))
        }
    }

    private static let origin = "즐겨찾기"

    /// 머리글 없이 사진만 늘어놓는다. RAW와 함께 찍은 사진은 한 칸이다.
    private static func sections(_ photos: [Photo]) -> [PhotoGridSection] {
        [PhotoGridSection(id: "photos", cells: PhotoGridCell.cells(photos))]
    }

    private static func route(_ photoId: Photo.ID, in photos: [Photo]) -> FolderRoute {
        .photo(photoId, in: photos.map(\.id), from: origin)
    }
}

/// 즐겨찾기를 켜거나 끈 사진이 다시 읽지 않아도 들어오고 빠지게 모든 사진을 들고 있는다.
struct FavoritePhotos: Sendable, PhotoEditable {
    private var all: [Photo]
    private(set) var photos: [Photo]

    init(all: [Photo]) {
        self.all = all
        photos = all.favoritesByNewest
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        all.apply(savedEdits)
        photos = all.favoritesByNewest
    }
}

extension [Photo] {
    /// 즐겨찾기한 사진. 최근에 찍은 순서다.
    var favoritesByNewest: [Photo] {
        filter(\.favorite).sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
    }
}
