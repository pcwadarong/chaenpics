import CryptoKit
import Foundation

/// 서버에서 받은 사진 파일을 사진 id와 파일 종류로 폰에 둔다(api/README "앱이 지킬 것").
/// 서명된 주소는 요청마다 달라 URLCache로는 다시 찾을 수 없다. 한 번 받은 파일은 바뀌지 않아서 다시 확인하지 않는다.
///
/// | 파일 | 자리 | 한도 |
/// | --- | --- | --- |
/// | 작은 썸네일 | `kept`. 폰이 공간이 모자라도 지우지 않는다 | 받아 둔 목록에 있는 사진만. 목록에서 빠진 사진의 것은 지운다(`removeAll(except:)`) |
/// | 큰 썸네일 | `purgeable`(Caches). 폰이 공간이 모자라면 지울 수 있다 | `largeLimit`. 넘으면 먼저 받은 것부터 지운다(`trimLarge`) |
///
/// 서버가 꺼져 있어도 폴더의 사진 칸은 작은 썸네일로 그린다. 큰 썸네일은 한 장씩 볼 때만 쓰고 2만 장이면 수 GB라 한도를 둔다.
struct PhotoFileCache: Sendable {
    /// 서버의 `GET /photos/:id/:file` 이름과 같다.
    enum File: String, Sendable {
        case thumbSm = "thumb_sm"
        case thumbLg = "thumb_lg"
    }

    let kept: URL
    let purgeable: URL

    /// 큰 썸네일을 둘 크기. 1600px JPEG 한 장이 300KB쯤이라 1,000장 남짓이다(어림).
    static let largeLimit = 300 * 1024 * 1024

    /// 작은 썸네일은 백업에서 빠지는 `LibraryCache` 폴더 안에 둔다.
    static let standard = PhotoFileCache(
        kept: LibraryCache.standardDirectory.appending(path: "PhotoFiles", directoryHint: .isDirectory),
        purgeable: URL.cachesDirectory.appending(path: "PhotoFiles", directoryHint: .isDirectory)
    )

    init(kept: URL, purgeable: URL) {
        self.kept = kept
        self.purgeable = purgeable
    }

    /// 두 종류를 한 폴더에 둔다. 테스트가 쓴다.
    init(directory: URL) {
        self.init(kept: directory, purgeable: directory)
    }

    /// 사진 id는 서버가 정한 글자라 파일 이름에 그대로 쓰지 않는다. `/`나 `..`가 들어 있으면 다른 자리를 가리킨다.
    func url(of photoId: Photo.ID, _ file: File) -> URL {
        folder(of: file).appending(path: Self.fileName(of: photoId))
    }

    func prepare(_ file: File) throws {
        try FileManager.default.createDirectory(at: folder(of: file), withIntermediateDirectories: true)
    }

    /// `photoIds`에 없는 사진의 작은 썸네일을 지운다. 끝까지 받은 목록(휴지통 포함)으로만 부른다.
    /// 받다 만 목록으로 부르면 아직 받지 못한 사진의 썸네일까지 지워 서버가 꺼졌을 때 빈 칸이 된다.
    func removeAll(except photoIds: Set<Photo.ID>) {
        let keep = Set(photoIds.map(Self.fileName))
        let folder = folder(of: .thumbSm)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        for name in names where !keep.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    /// 큰 썸네일이 `limit`를 넘으면 먼저 받은 것부터 지워 그 아래로 맞춘다.
    func trimLarge(to limit: Int = Self.largeLimit) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder(of: .thumbLg), includingPropertiesForKeys: Array(keys)
        ) else { return }
        let sized = files.compactMap { url -> (url: URL, size: Int, created: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.creationDate ?? .distantPast)
        }
        var total = sized.reduce(0) { $0 + $1.size }
        for file in sized.sorted(by: { $0.created < $1.created }) {
            guard total > limit else { return }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    private func folder(of file: File) -> URL {
        (file == .thumbSm ? kept : purgeable).appending(path: file.rawValue, directoryHint: .isDirectory)
    }

    private static func fileName(of photoId: Photo.ID) -> String {
        SHA256.hash(data: Data(photoId.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension ThumbnailSize {
    var file: PhotoFileCache.File {
        switch self {
        case .small: .thumbSm
        case .large: .thumbLg
        }
    }
}
