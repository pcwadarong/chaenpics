import SwiftUI

/// 칸을 가득 채우는 썸네일. 크기는 쓰는 쪽에서 정한다.
struct ThumbnailView: View {
    let photoId: Photo.ID
    let repository: any PhotoRepository

    @State private var image: UIImage?

    var body: some View {
        Theme.Colors.line
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        // clipped는 그림만 자른다. 칸 밖으로 넘친 부분이 옆 칸의 터치를 가로채지 않게 한다.
                        .allowsHitTesting(false)
                }
            }
            .clipped()
            .task(id: photoId) {
                // 한 장을 못 읽어도 나머지 화면은 쓸 수 있게 회색 칸으로 남긴다.
                image = try? await repository.thumbnail(for: photoId, size: .small)
            }
            .accessibilityHidden(true)
    }
}
