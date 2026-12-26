import Foundation
import ImageIO
import Observation
import UIKit

/// 크게 키운 사진의 원본 그림. 1600px 썸네일로는 흐려질 만큼 키웠을 때만 받고, 보이는 사진 한 장의 것만 들고 있는다.
/// 원본은 캐시에 두지 않는다. 받은 파일은 그림으로 읽자마자 지우고, 다른 사진으로 넘기거나 화면을 닫으면 그림도 놓는다.
@MainActor @Observable
final class ZoomedOriginal {
    private(set) var photoId: Photo.ID?
    private(set) var image: UIImage?

    private let fetch: @Sendable (Photo) async throws -> UIImage
    private var read: Task<Void, Never>?
    /// 이 사진의 원본을 받지 못했다. 같은 사진에서 끌 때마다 다시 요청하지 않게, 새로 키우기 시작하거나(`beginZoom`) 놓을 때(`release`)까지 기다린다.
    private(set) var failed = false

    init(fetch: @escaping @Sendable (Photo) async throws -> UIImage) {
        self.fetch = fetch
    }

    convenience init(repository: any PhotoRepository) {
        if !Self.leftoversRemoved {
            Self.leftoversRemoved = true
            try? FileManager.default.removeItem(at: Self.directory)
        }
        self.init { photo in
            let url = Self.directory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
            try await repository.copyOriginal(of: photo, to: url)
            guard let image = Self.decode(url, maxPixels: Self.maxPixels(of: photo)) else { throw CocoaError(.fileReadCorruptFile) }
            return image
        }
    }

    nonisolated private static let directory = URL.temporaryDirectory.appending(path: "ZoomedOriginals", directoryHint: .isDirectory)
    /// 받다가 앱이 꺼지면 남은 파일을 지울 사람이 없다. 앱을 켠 뒤 처음 사진 화면을 열 때 한 번 비운다.
    private static var leftoversRemoved = false

    /// 긴 변을 이만큼까지만 읽는다. 1200만 화소 사진은 그대로고, 그보다 큰 사진은 줄여서 한 장이 64MB를 넘지 않는다.
    nonisolated static let maxEdge = 4096

    nonisolated static func maxPixels(of photo: Photo) -> Int { min(max(photo.width, photo.height), maxEdge) }

    /// 이 사진의 원본 그림. 받은 적이 없거나 다른 사진의 것이면 nil이다.
    func image(of photoId: Photo.ID) -> UIImage? { self.photoId == photoId ? image : nil }

    /// 동영상은 원본이 그림이 아니라 받지 않는다. 같은 사진을 받는 중이거나 받았으면 다시 받지 않는다.
    /// 받지 못하면 알리지 않고 썸네일을 그대로 보여 준다. 다른 사진으로 넘겼다 오거나 원래 크기에서 다시 키우기 시작하면 한 번 더 받는다.
    func load(_ photo: Photo) {
        guard !photo.isVideoFile, photoId != photo.id || (image == nil && read == nil && !failed) else { return }
        release()
        photoId = photo.id
        read = Task { [weak self, fetch] in
            let image = try? await fetch(photo)
            // 넘기거나 닫은 뒤에 끝난 받기는 버린다. 다른 사진 위에 이 그림이 그려지면 안 된다.
            guard let self, !Task.isCancelled, photoId == photo.id else { return }
            self.image = image
            failed = image == nil
            read = nil
        }
    }

    func release() {
        read?.cancel()
        read = nil
        photoId = nil
        image = nil
        failed = false
    }

    /// 원래 크기에서 새로 키우기 시작했다. 실패를 언제 알았든(원래 크기로 돌아온 뒤에 실패가 와도, 정보를 열어 확대가 풀렸어도)
    /// 이번 확대에서는 한 번 더 받는다. 받는 중이면 그대로 둔다.
    func beginZoom() { failed = false }

    /// 방향을 맞춰 긴 변이 `maxPixels`를 넘지 않게 읽는다. 큰 원본을 통째로 풀지 않아 메모리를 아낀다.
    nonisolated static func decode(_ url: URL, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
