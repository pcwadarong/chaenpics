import SwiftUI

struct FavoritesScreen: View {
    let repository: any PhotoRepository
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<FavoritePhotos>

    init(repository: any PhotoRepository, editor: PhotoEditor, open: @escaping (FolderRoute) -> Void) {
        self.repository = repository
        self.open = open
        _loader = State(initialValue: Loader(editor: editor) {
            try await FavoritePhotos(all: repository.allPhotos())
        })
    }

    var body: some View {
        SubScreen(title: "즐겨찾기", meta: loader.value?.photos.count.photoCountText) {
            LoadableView(loader: loader, failureMessage: "즐겨찾기를 불러오지 못했어요") { favorites in
                let photos = favorites.photos
                if photos.isEmpty {
                    MessageText("즐겨찾기한 사진이 없어요")
                } else {
                    PhotoGrid(photos: photos, repository: repository, editCount: loader.appliedEditCount) {
                        open(.photo($0.id, in: photos.map(\.id), from: "즐겨찾기"))
                    }
                }
            }
        }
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
