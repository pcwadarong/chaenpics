import SwiftUI

struct FavoritesScreen: View {
    let repository: any PhotoRepository

    @State private var loader: Loader<[Photo]>

    init(repository: any PhotoRepository) {
        self.repository = repository
        _loader = State(initialValue: Loader {
            try await repository.allPhotos().favoritesByNewest
        })
    }

    var body: some View {
        SubScreen(title: "즐겨찾기", meta: loader.value?.count.photoCountText) {
            LoadableView(loader: loader, failureMessage: "즐겨찾기를 불러오지 못했어요") { photos in
                if photos.isEmpty {
                    MessageText("즐겨찾기한 사진이 없어요")
                } else {
                    PhotoGrid(photos: photos, repository: repository)
                }
            }
        }
    }
}

extension [Photo] {
    /// 즐겨찾기한 사진. 최근에 찍은 순서다.
    var favoritesByNewest: [Photo] {
        filter(\.favorite).sorted { ($0.takenAt, $0.id) > ($1.takenAt, $1.id) }
    }
}
