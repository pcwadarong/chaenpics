import SwiftUI

/// 칸을 가득 채우는 썸네일. 크기는 쓰는 쪽에서 정한다.
struct ThumbnailView: View {
    let photoId: Photo.ID
    /// 사진의 `editJson`. 돌리기와 자르기를 입혀 보인다(docs/PHOTO_EDIT.md 2절). 얼굴 칸은 nil이다.
    let editJson: String?
    let repository: any PhotoRepository
    /// 큰 썸네일이면 작은 것을 먼저 보여 주고, 칸이 잠시 머문 뒤에 큰 것으로 바꾼다.
    var size: ThumbnailSize = .small
    /// 칸의 픽셀 크기. 주면 작은 썸네일을 칸을 덮는 크기로 줄여 들고 있는다. 칸이 수백 개인 그리드에 쓴다.
    var pixelSize: CGSize?
    /// 칸을 채우려고 자르지 않고 사진 전체를 칸 안에 맞춘다. 남는 곳은 화면 바탕이 보인다.
    var fitsInside = false
    /// 넘기면 사진 전체 대신 이 얼굴 둘레를 잘라 보여준다(`FaceCrop`).
    var face: FaceBox? = nil
    /// 얼굴 자리에 민트 테두리를 그린다. 이름을 묻는 얼굴에만 켠다. 옆 사람이 같이 잘려 들어와도 어느 얼굴인지 보이게 한다.
    var outlinesFace = false
    /// 사진만 흰 60%로 흐리고 테두리는 흐리지 않는다. 고르지 않은 칸도 어느 얼굴인지는 보여야 해서다.
    var dimsPhoto = false

    /// 편집을 받아 사진 칸에 쓴다. 편집이 있는 칸은 꼭 넘겨야 해서 기본값을 두지 않는다.
    init(
        photoId: Photo.ID, editJson: String?, repository: any PhotoRepository, size: ThumbnailSize = .small,
        pixelSize: CGSize? = nil, fitsInside: Bool = false
    ) {
        self.photoId = photoId
        self.editJson = editJson
        self.repository = repository
        self.size = size
        self.pixelSize = pixelSize
        self.fitsInside = fitsInside
    }

    /// 얼굴 칸. 얼굴 `bbox`가 원본 공간이라 편집 없이 원본으로 그린다(docs/PHOTO_EDIT.md 2절).
    init(photoId: Photo.ID, repository: any PhotoRepository, face: FaceBox?, outlinesFace: Bool, dimsPhoto: Bool = false) {
        self.photoId = photoId
        editJson = nil
        self.repository = repository
        self.face = face
        self.outlinesFace = outlinesFace
        self.dimsPhoto = dimsPhoto
    }

    /// 받은 그림과 그 사진. 칸이 다른 사진으로 바뀌었는데 앞 사진의 그림을 남기지 않게 같이 둔다.
    /// `shrunkTo`는 줄여 둔 칸 크기다. 칸이 커지면 다시 읽는다. `editJson`은 그 그림에 입힌 편집이다.
    /// 편집이 바뀌면 새 그림을 그리는 동안 앞의 그림을 그대로 둔다.
    @State private var shown: (photoId: Photo.ID, editJson: String?, size: ThumbnailSize, image: UIImage, shrunkTo: CGSize?)?
    @Environment(\.serverReloads) private var reloads
    /// 스크롤 뷰의 보이는 곳과 겹치는지. 그리드는 위아래에 칸을 미리 그려 두는데, 그 칸까지 큰 파일을 받지 않는다.
    @State private var isOnScreen = false

    /// 큰 썸네일로 바꾸기 전에 칸이 머물러야 하는 시간. 빠르게 넘기는 동안 지나가는 칸마다 큰 파일을 받지 않게 한다.
    private static let largeDelay: Duration = .milliseconds(350)

    var body: some View {
        let image = shown.flatMap { $0.photoId == photoId ? $0.image : nil }
        let wanted: ThumbnailSize = size == .large && isOnScreen ? .large : .small

        (fitsInside && image != nil ? Color.clear : Theme.Colors.line)
            .overlay {
                if let image {
                    Group {
                        if let face {
                            FaceImage(image: image, face: face, outlined: outlinesFace, dimmed: dimsPhoto)
                        } else if fitsInside {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                        } else {
                            Image(uiImage: image)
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
            .onGeometryChange(for: Bool.self) { proxy in
                // 작은 썸네일만 쓰는 칸은 볼 필요가 없다. 스크롤 뷰 밖에 놓인 썸네일은 보이는 것으로 친다.
                guard size == .large, let visible = proxy.bounds(of: .scrollView) else { return true }
                return visible.intersects(CGRect(origin: .zero, size: proxy.size))
            } action: { isOnScreen = $0 }
            .task(id: Read(photoId: photoId, editJson: editJson, size: wanted, pixelSize: pixelSize, reloads: reloads)) {
                // 받은 파일은 바뀌지 않아 다시 받지 않는다. 큰 것을 받아 둔 칸은 작게 보여도 그대로 쓴다.
                let isCurrent = shown?.photoId == photoId && shown?.editJson == editJson
                if !isCurrent || shown?.shrunkTo.map({ !Self.covers($0, pixelSize) }) == true {
                    // 한 장을 못 읽어도 나머지 화면은 쓸 수 있게 회색 칸으로 남긴다.
                    guard let image = try? await repository.editedThumbnail(for: photoId, editJson: editJson, size: .small)
                    else { return }
                    var shrunk: UIImage?
                    if let pixelSize { shrunk = await Self.shrink(image, toCover: pixelSize) }
                    // 칸이 다른 사진으로 바뀌어 취소된 읽기가 늦게 끝나면, 새 사진의 결과를 덮지 않는다.
                    guard !Task.isCancelled else { return }
                    shown = (photoId, editJson, .small, shrunk ?? image, shrunk == nil ? nil : pixelSize)
                }
                guard wanted == .large, shown?.size != .large else { return }
                try? await Task.sleep(for: Self.largeDelay)
                // 큰 것을 못 받으면 작은 것을 그대로 둔다.
                guard !Task.isCancelled,
                      let image = try? await repository.editedThumbnail(for: photoId, editJson: editJson, size: .large),
                      !Task.isCancelled
                else { return }
                shown = (photoId, editJson, .large, image, nil)
            }
            .accessibilityHidden(true)
    }

    /// 얼굴 둘레가 칸을 채우게 그림을 키우고 민다. 자를 수 없는 위치면 사진 전체를 채운다.
    /// `image.size`는 EXIF 방향을 세운 크기라, 세운 썸네일에서 찾은 얼굴 위치(`AnalysisImageSource`)와 같은 공간이다.
    private struct FaceImage: View {
        let image: UIImage
        let face: FaceBox
        let outlined: Bool
        let dimmed: Bool

        var body: some View {
            GeometryReader { proxy in
                if let crop = FaceCrop.rect(of: face, in: image.size, aspect: proxy.size.width / proxy.size.height) {
                    let scale = proxy.size.width / crop.width
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: image.size.width * scale, height: image.size.height * scale)
                        .offset(x: -crop.minX * scale, y: -crop.minY * scale)
                    if dimmed { Theme.Colors.surface.opacity(0.6) }
                    if outlined, let mark = FaceCrop.outline(of: face, in: image.size, crop: crop) {
                        Rectangle()
                            .strokeBorder(Theme.Colors.Fixed.accent, lineWidth: Theme.Shape.faceOutline)
                            .frame(width: mark.width * proxy.size.width, height: mark.height * proxy.size.height)
                            .offset(x: mark.minX * proxy.size.width, y: mark.minY * proxy.size.height)
                    }
                } else {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    if dimmed { Theme.Colors.surface.opacity(0.6) }
                }
            }
        }
    }

    private struct Read: Equatable {
        let photoId: Photo.ID
        let editJson: String?
        let size: ThumbnailSize
        let pixelSize: CGSize?
        let reloads: Int
    }

    /// 줄여 둔 크기가 지금 칸을 덮는지. 칸이 작아졌으면 그대로 쓴다.
    private static func covers(_ shrunk: CGSize, _ wanted: CGSize?) -> Bool {
        guard let wanted else { return false }
        return shrunk.width >= wanted.width - 1 && shrunk.height >= wanted.height - 1
    }

    /// 칸을 덮는 크기로 줄인다. 줄일 만큼 크지 않거나 줄이지 못하면 nil이다. 그림을 푸는 일도 메인 스레드 밖에서 한다.
    private static func shrink(_ image: UIImage, toCover pixels: CGSize) async -> UIImage? {
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = max(pixels.width / size.width, pixels.height / size.height)
        guard scale < 0.8 else { return nil }
        return await image.byPreparingThumbnail(ofSize: CGSize(width: (size.width * scale).rounded(.up), height: (size.height * scale).rounded(.up)))
    }
}
