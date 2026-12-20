import SwiftUI

/// 세 칸짜리 사진 그리드.
struct PhotoGrid: View {
    let photos: [Photo]
    let repository: any PhotoRepository

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Spacing.photoGrid), count: 3),
            spacing: Theme.Spacing.photoGrid
        ) {
            ForEach(photos) { photo in
                ThumbnailView(photoId: photo.id, repository: repository)
                    .aspectRatio(1, contentMode: .fit)
                    // 썸네일에 바로 달면 VoiceOver 영역이 잘리기 전 사진 크기로 잡혀 옆 칸과 겹친다.
                    .overlay {
                        Color.clear
                            .accessibilityElement()
                            .accessibilityLabel(photo.spokenSummary)
                            .accessibilityAddTraits(.isImage)
                    }
            }
        }
    }
}
