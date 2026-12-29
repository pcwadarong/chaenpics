import Foundation
import ImageIO
import Observation
import UIKit

/// 크게 키운 사진의 원본 그림. 1600px 썸네일로는 흐려질 만큼 키웠을 때만 받고, 보이는 사진 한 장의 것만 들고 있는다.
/// 다른 사진으로 넘기거나 화면을 닫으면 그림을 놓는다. 받은 원본 파일은 서버 저장소가 최근 20장까지 남겨
/// 같은 사진을 다시 확대할 때 다시 받지 않는다(`HTTPPhotoRepository.viewOriginal`, docs/CACHING.md 7절).
/// 편집한 사진은 원본에 같은 편집을 입혀 그린다(docs/PHOTO_EDIT.md 2절 "확대").
@MainActor @Observable
final class ZoomedOriginal {
    private(set) var photoId: Photo.ID?
    /// 그림에 입힌 편집. 사진의 편집이 이와 다르면 그림을 보이지 않는다.
    private(set) var editJson: String?
    private(set) var image: UIImage?

    private let fetch: @Sendable (Photo) async throws -> UIImage
    private var read: Task<Void, Never>?
    /// 이 사진의 원본을 받지 못했다. 같은 사진에서 끌 때마다 다시 요청하지 않게, 새로 키우기 시작하거나(`beginZoom`) 놓을 때(`release`)까지 기다린다.
    private(set) var failed = false

    init(fetch: @escaping @Sendable (Photo) async throws -> UIImage) {
        self.fetch = fetch
    }

    /// `appliesEdit`가 false면 편집을 입히지 않고 원본 그대로 읽는다. 얼굴을 크게 볼 때 쓴다. 얼굴 위치(`FaceBox`)가 편집 전 원본의 것이다.
    convenience init(repository: any PhotoRepository, appliesEdit: Bool = true) {
        if !Self.leftoversRemoved {
            Self.leftoversRemoved = true
            try? FileManager.default.removeItem(at: Self.directory)
        }
        self.init { photo in
            let maxPixels = Self.maxPixels(of: photo)
            let read = try await repository.viewOriginal(of: photo) { url in
                appliesEdit ? Self.decode(url, photo: photo) : Self.decode(url, maxPixels: maxPixels)
            }
            guard let image = read else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return image
        }
    }

    /// 폰에 남기지 않는 저장소(`PhotoRepository.viewOriginal`의 기본)가 잠깐 받아 두는 곳.
    nonisolated static let directory = URL.temporaryDirectory.appending(path: "ZoomedOriginals", directoryHint: .isDirectory)
    /// 받다가 앱이 꺼지면 남은 파일을 지울 사람이 없다. 앱을 켠 뒤 처음 사진 화면을 열 때 한 번 비운다.
    private static var leftoversRemoved = false

    /// 긴 변을 이만큼까지만 읽는다. 1200만 화소 사진은 그대로고, 그보다 큰 사진은 줄여서 한 장이 64MB를 넘지 않는다.
    nonisolated static let maxEdge = 4096

    nonisolated static func maxPixels(of photo: Photo) -> Int { min(max(photo.width, photo.height), maxEdge) }

    /// 편집한 사진의 원본을 풀 때 픽셀 수의 상한. 많이 자른 사진은 남는 부분을 또렷하게 보이려고 긴 변 `maxEdge`보다 크게 풀 수 있어서,
    /// 길이 대신 넓이로 막는다. 4,800만 화소 원본도 이만큼(64MB)만 풀고, 편집을 입힌 그림은 긴 변 `maxEdge` 안이다.
    nonisolated static let maxDecodedPixels = maxEdge * maxEdge

    /// 확대해 보일 그림의 긴 변. 편집한 사진은 자른 뒤의 크기다. 썸네일로 흐린지 견줄 때 쓴다.
    nonisolated static func shownEdge(of photo: Photo) -> Int {
        guard case .edited(let edit) = photo.edit, edit.changesGeometry else { return maxPixels(of: photo) }
        let output = edit.croppedSize(of: CGSize(width: photo.width, height: photo.height))
        return min(Int(max(output.width, output.height).rounded()), maxEdge)
    }

    /// 이 사진의 원본 그림. 받은 적이 없거나, 다른 사진의 것이거나, 다른 편집으로 그린 것이면 nil이다.
    /// `editJson`은 지금 사진의 편집이다. 편집이 바뀐 직후 옛 편집의 그림이 보이지 않는다.
    func image(of photoId: Photo.ID, editJson: String?) -> UIImage? {
        self.photoId == photoId && self.editJson == editJson ? image : nil
    }

    /// 동영상은 원본이 그림이 아니라 받지 않는다. 같은 사진을 받는 중이거나 받았으면 다시 받지 않는다.
    /// 받지 못하면 알리지 않고 썸네일을 그대로 보여 준다. 다른 사진으로 넘겼다 오거나 원래 크기에서 다시 키우기 시작하면 한 번 더 받는다.
    func load(_ photo: Photo) {
        let isSame = photoId == photo.id && editJson == photo.editJson
        // 동영상은 원본을 받지 않지만, 앞 사진의 원본과 받기는 놓는다. 남으면 다른 장 위에 앞 사진이 그려질 수 있다.
        if photo.isVideoFile {
            if photoId != nil, photoId != photo.id { release() }
            return
        }
        guard !isSame || (image == nil && read == nil && !failed) else { return }
        release()
        photoId = photo.id
        editJson = photo.editJson
        read = Task { [weak self, fetch] in
            let image = try? await fetch(photo)
            // 넘기거나 닫은 뒤, 편집이 바뀐 뒤에 끝난 받기는 버린다. 다른 사진 위에 이 그림이 그려지면 안 된다.
            guard let self, !Task.isCancelled, photoId == photo.id, editJson == photo.editJson else { return }
            self.image = image
            failed = image == nil
            read = nil
        }
    }

    func release() {
        read?.cancel()
        read = nil
        photoId = nil
        editJson = nil
        image = nil
        failed = false
    }

    /// 원래 크기에서 새로 키우기 시작했다. 실패를 언제 알았든(원래 크기로 돌아온 뒤에 실패가 와도, 정보를 열어 확대가 풀렸어도)
    /// 이번 확대에서는 한 번 더 받는다. 받는 중이면 그대로 둔다.
    func beginZoom() { failed = false }

    /// 사진의 편집을 입혀 읽는다. 편집이 없거나 앱이 모르는 편집이면 지금처럼 원본을 그대로 읽는다.
    nonisolated static func decode(_ url: URL, photo: Photo) -> UIImage? {
        guard case .edited(let edit) = photo.edit, edit.changesPicture else { return decode(url, maxPixels: maxPixels(of: photo)) }
        return autoreleasepool { decode(url, edit: edit) }
    }

    /// 원본을 통째로 풀어 자르지 않는다. 편집한 그림(긴 변 `maxEdge` 안)에 필요한 만큼만 줄여 풀고, 그 위에 편집을 입힌다.
    /// 다 줄인 뒤 자르면 많이 자른 사진이 흐려서, 줄이는 정도를 자른 뒤의 크기로 정한다.
    nonisolated static func decode(_ url: URL, edit: PhotoEdit) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let oriented = orientedSize(of: source)
        else { return nil }
        let edge = decodedEdge(of: oriented, edit: edit)
        guard let decoded = thumbnail(of: source, maxPixels: edge) else { return nil }
        let image = CIImage(cgImage: decoded)
        let pixels = edit.outputPixels(of: oriented, maxEdge: CGFloat(maxEdge))
        return PhotoEdit.render(edit.applied(to: image, pixels: pixels), colorSpace: edit.outputColorSpace(decoded.colorSpace)).map { UIImage(cgImage: $0) }
    }

    /// 원본을 풀 긴 변. 편집한 그림의 한 픽셀이 푼 그림의 한 픽셀쯤 되게 하고, 원본보다 크거나 `maxDecodedPixels`를 넘지 않는다.
    /// 각도를 주면 그림을 `s`배 키워 틀에 보이는 원본이 `1/s`로 줄어든다. 같은 출력 픽셀을 채우려면 `s`배 더 풀어야 한다.
    nonisolated static func decodedEdge(of oriented: CGSize, edit: PhotoEdit) -> Int {
        let longest = max(oriented.width, oriented.height)
        let output = edit.croppedSize(of: oriented)
        let shrink = min(1, CGFloat(maxEdge) / max(output.width, output.height))
        let needed = (longest * shrink * edit.angleScale(in: edit.turnedSize(of: oriented))).rounded(.up)
        let budget = (longest * (CGFloat(maxDecodedPixels) / (oriented.width * oriented.height)).squareRoot()).rounded(.down)
        return max(1, Int(min(needed, longest, budget)))
    }

    /// 방향을 적용한 원본의 크기.
    nonisolated private static func orientedSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return nil }
        // 5~8은 90도 돌아간 방향이라 가로세로가 바뀐다.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// 방향을 맞춰 긴 변이 `maxPixels`를 넘지 않게 읽는다. 큰 원본을 통째로 풀지 않아 메모리를 아낀다.
    nonisolated static func decode(_ url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return thumbnail(of: source, maxPixels: maxPixels).map { UIImage(cgImage: $0) }
    }

    nonisolated private static func thumbnail(of source: CGImageSource, maxPixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
