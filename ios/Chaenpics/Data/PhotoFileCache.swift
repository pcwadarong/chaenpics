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
/// | 편집을 입힌 작은 썸네일 | `kept`의 `edited_thumb_sm` | 받아 둔 목록의 사진과 그 편집 글자에 맞는 것만(`removeEdited(keeping:)`) |
/// | 편집을 입힌 큰 썸네일 | `purgeable`의 `edited_thumb_lg` | 큰 썸네일과 같이 `largeLimit` 안 |
///
/// 서버가 꺼져 있어도 폴더의 사진 칸은 작은 썸네일로 그린다. 큰 썸네일은 한 장씩 볼 때만 쓰고 2만 장이면 수 GB라 한도를 둔다.
/// 편집을 입힌 파일은 원본 썸네일에서 다시 그릴 수 있는 사본이다(docs/PHOTO_EDIT.md 2절). 분석은 이 파일을 읽지 않는다.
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

    /// 편집을 입힌 썸네일의 자리. 이름에 편집 글자의 해시가 들어가서, 서버의 편집이 바뀌면 옛 그림을 쓰지 않는다.
    func url(ofEdited photoId: Photo.ID, editJson: String, _ file: File) -> URL {
        editedFolder(of: file).appending(path: Self.editedFileName(of: photoId, editJson: editJson))
    }

    /// 편집을 입힌 썸네일을 쓰고, 같은 사진의 다른 편집으로 그린 옛 파일을 지운다.
    func saveEdited(_ data: Data, of photoId: Photo.ID, editJson: String, _ file: File) throws {
        let folder = editedFolder(of: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.editedFileName(of: photoId, editJson: editJson)
        try data.write(to: folder.appending(path: name), options: .atomic)
        let prefix = Self.fileName(of: photoId) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for old in names where old.hasPrefix(prefix) && old != name {
            try? FileManager.default.removeItem(at: folder.appending(path: old))
        }
    }

    /// 편집을 입힌 썸네일 중 `photos`의 지금 편집에 맞지 않는 것을 지운다. 목록에서 빠진 사진, 편집이 바뀌었거나 원래대로 한 사진의 파일이다.
    /// `removeAll(except:)`처럼 끝까지 받은 목록(휴지통 포함)으로만 부른다.
    func removeEdited(keeping photos: [Photo]) {
        let keep = Set(photos.compactMap { photo in photo.editJson.map { Self.editedFileName(of: photo.id, editJson: $0) } })
        for file in [File.thumbSm, .thumbLg] {
            let folder = editedFolder(of: file)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { continue }
            for name in names where !keep.contains(name) {
                try? FileManager.default.removeItem(at: folder.appending(path: name))
            }
        }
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

    /// 큰 썸네일(편집을 입힌 것 포함)이 `limit`를 넘으면 먼저 받은 것부터 지워 그 아래로 맞춘다.
    func trimLarge(to limit: Int = Self.largeLimit) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .creationDateKey]
        let files = [folder(of: .thumbLg), editedFolder(of: .thumbLg)].flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        }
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

    /// `thumb_sm`과 나란히 둔다. `thumb_sm` 안에 두면 `removeAll(except:)`가 폴더째 지운다.
    private func editedFolder(of file: File) -> URL {
        (file == .thumbSm ? kept : purgeable).appending(path: "edited_\(file.rawValue)", directoryHint: .isDirectory)
    }

    private static func fileName(of photoId: Photo.ID) -> String { sha256(photoId) }

    /// `{사진 id의 해시}-{편집 글자의 해시}.jpg`. 편집 글자는 서버가 정규화한 그대로 해시한다(docs/PHOTO_EDIT.md 1-3).
    static func editedFileName(of photoId: Photo.ID, editJson: String) -> String {
        "\(fileName(of: photoId))-\(sha256(editJson)).jpg"
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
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
