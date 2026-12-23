import SwiftUI

/// 칸을 가득 채우는 썸네일. 크기는 쓰는 쪽에서 정한다.
struct ThumbnailView: View {
    let photoId: Photo.ID
    let repository: any PhotoRepository
    /// 넘기면 사진 전체 대신 이 얼굴 둘레를 잘라 보여준다(`FaceCrop`).
    var face: FaceBox? = nil

    /// 받은 그림과 그 사진. 칸이 다른 사진으로 바뀌었는데 앞 사진의 그림을 남기지 않게 같이 둔다.
    @State private var shown: (photoId: Photo.ID, image: UIImage)?
    @Environment(\.serverReloads) private var reloads

    var body: some View {
        Theme.Colors.line
            .overlay {
                if let shown, shown.photoId == photoId {
                    Group {
                        if let face {
                            FaceImage(image: shown.image, face: face)
                        } else {
                            Image(uiImage: shown.image)
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    // clipped는 그림만 자른다. 칸 밖으로 넘친 부분이 옆 칸의 터치를 가로채지 않게 한다.
                    .allowsHitTesting(false)
                }
            }
            .clipped()
            // 서버가 꺼져 못 받은 칸은 다시 연결하거나 서버가 저절로 돌아오면(`serverReloads`) 다시 받는다.
            .task(id: Read(photoId: photoId, reloads: reloads)) {
                // 받은 파일은 바뀌지 않아 다시 받지 않는다.
                if shown?.photoId == photoId { return }
                // 한 장을 못 읽어도 나머지 화면은 쓸 수 있게 회색 칸으로 남긴다.
                guard let image = try? await repository.thumbnail(for: photoId, size: .small) else { return }
                // 칸이 다른 사진으로 바뀌어 취소된 읽기가 늦게 끝나면, 새 사진의 결과를 덮지 않는다.
                guard !Task.isCancelled else { return }
                shown = (photoId, image)
            }
            .accessibilityHidden(true)
    }

    /// 얼굴 둘레가 칸을 채우게 그림을 키우고 민다. 자를 수 없는 위치면 사진 전체를 채운다.
    private struct FaceImage: View {
        let image: UIImage
        let face: FaceBox

        var body: some View {
            GeometryReader { proxy in
                if let crop = FaceCrop.rect(of: face, in: image.size, aspect: proxy.size.width / proxy.size.height) {
                    let scale = proxy.size.width / crop.width
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .offset(x: -crop.minX * scale, y: -crop.minY * scale)
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
            }
        }
    }

    private struct Read: Equatable {
        let photoId: Photo.ID
        let reloads: Int
    }
}
