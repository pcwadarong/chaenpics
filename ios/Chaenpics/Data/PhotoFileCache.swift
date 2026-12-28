import CryptoKit
import Foundation

/// 서버에서 받은 사진 파일을 사진 id와 원본의 해시로 폰에 둔다(api/README "앱이 지킬 것", docs/CACHING.md 7절).
/// 서명된 주소는 요청마다 달라 URLCache로는 다시 찾을 수 없다. 한 번 받은 파일은 바뀌지 않아서 다시 확인하지 않는다.
///
/// | 파일 | 자리 | 한도 |
/// | --- | --- | --- |
/// | 작은 썸네일 | `kept`. 폰이 공간이 모자라도 지우지 않는다 | 받아 둔 목록에 있는 사진만. 목록에서 빠진 사진의 것은 지운다(`removeAll(except:)`) |
/// | 큰 썸네일 | `purgeable`(Caches). 폰이 공간이 모자라면 지울 수 있다 | `largeLimit`. 넘으면 마지막으로 본 때가 오래된 것부터 지운다(`trimLarge`) |
/// | 편집을 입힌 작은 썸네일 | `kept`의 `edited_thumb_sm` | 받아 둔 목록의 사진과 그 편집 글자에 맞는 것만(`removeEdited(keeping:)`) |
/// | 편집을 입힌 큰 썸네일 | `purgeable`의 `edited_thumb_lg` | 큰 썸네일과 같이 `largeLimit` 안 |
/// | 확대한 원본 | `purgeable`의 `original` | `originalLimit`, 최근 `originalCount`장. 넘으면 마지막으로 본 때가 오래된 것부터(`trimOriginals`) |
///
/// 이름은 `{사진 id의 해시}-{원본의 sha256}`이다. 같은 id에 다른 사진이 오면(로컬 서버를 다시 채웠을 때처럼) 이름이 달라 옛 그림을 쓰지 않는다.
/// 해시를 넣기 전에 받은 파일(`{사진 id의 해시}`)은 다시 받지 않고 처음 읽을 때 새 이름으로 옮긴다(`existing`).
/// 서버가 꺼져 있어도 폴더의 사진 칸은 작은 썸네일로 그린다. 큰 썸네일은 한 장씩 볼 때만 쓰고 2만 장이면 수 GB라 한도를 둔다.
/// 편집을 입힌 파일은 원본 썸네일에서 다시 그릴 수 있는 사본이다(docs/PHOTO_EDIT.md 2절). 분석은 이 파일을 읽지 않는다.
/// 이 폴더 밖의 파일(올리기를 기다리는 사본, "기기에 보관" 원본)은 읽지도 지우지도 않는다.
struct PhotoFileCache: Sendable {
    /// 서버의 `GET /photos/:id/:file` 이름과 같다.
    enum File: String, Sendable {
        case thumbSm = "thumb_sm"
        case thumbLg = "thumb_lg"
        /// 크게 키워 본 원본. 사진 화면이 확대할 때만 받는다(`HTTPPhotoRepository.viewOriginal`).
        case original
    }

    let kept: URL
    let purgeable: URL

    /// 큰 썸네일을 둘 크기. 1600px JPEG 한 장이 300KB쯤이라 3,000장 남짓이다(어림).
    static let largeLimit = 1024 * 1024 * 1024
    /// 확대한 원본을 둘 크기와 장 수. 같은 사진을 다시 확대할 때 다시 받지 않을 만큼만 둔다. 1200만 화소 HEIC는 2~4MB다.
    static let originalLimit = 500 * 1024 * 1024
    static let originalCount = 20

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

    /// 사진 id와 해시는 서버가 정한 글자라 파일 이름에 그대로 쓰지 않는다. `/`나 `..`가 들어 있으면 다른 자리를 가리킨다.
    func url(of photoId: Photo.ID, sha256: String, _ file: File) -> URL {
        folder(of: file).appending(path: Self.fileName(of: photoId, sha256: sha256))
    }

    /// 받아 둔 파일. 해시를 넣기 전의 이름으로 받아 둔 것이면 새 이름으로 옮겨 준다. 없으면 nil이다.
    /// 큰 썸네일은 본 때를 적어 둔다. `trimLarge`가 오래 안 본 것부터 지운다.
    func existing(_ photoId: Photo.ID, sha256: String, _ file: File) -> URL? {
        let url = url(of: photoId, sha256: sha256, file)
        if Self.exists(url) {
            if file != .thumbSm { Self.touch(url) }
            return url
        }
        // 옛 이름에는 해시가 없어 어느 사진의 그림인지 모른다. 사진 id는 서버가 만든 UUID이고 같은 id의 원본은 바뀌지 않아
        // 이 사진의 그림이다(api/src/routes/photos.ts). 다른 서버의 파일은 `LibraryCache.claim`이 이미 지웠다.
        let legacy = folder(of: file).appending(path: Self.idName(photoId))
        guard (try? FileManager.default.moveItem(at: legacy, to: url)) != nil || Self.exists(url) else { return nil }
        if file != .thumbSm { Self.touch(url) }
        return url
    }

    func prepare(_ file: File) throws {
        try FileManager.default.createDirectory(at: folder(of: file), withIntermediateDirectories: true)
    }

    /// 편집을 입힌 썸네일의 자리. 이름에 편집 글자의 해시가 들어가서, 서버의 편집이 바뀌면 옛 그림을 쓰지 않는다.
    func url(ofEdited photoId: Photo.ID, sha256: String, editJson: String, _ file: File) -> URL {
        editedFolder(of: file).appending(path: Self.editedFileName(of: photoId, sha256: sha256, editJson: editJson))
    }

    /// 그려 둔 편집 썸네일. 해시를 넣기 전의 이름(`{사진 id의 해시}-{편집 글자의 해시}.jpg`)이면 새 이름으로 옮긴다.
    func existingEdited(_ photoId: Photo.ID, sha256: String, editJson: String, _ file: File) -> URL? {
        let url = url(ofEdited: photoId, sha256: sha256, editJson: editJson, file)
        if Self.exists(url) {
            if file == .thumbLg { Self.touch(url) }
            return url
        }
        let legacy = editedFolder(of: file).appending(path: Self.editedFileName(of: photoId, editJson: editJson))
        guard (try? FileManager.default.moveItem(at: legacy, to: url)) != nil || Self.exists(url) else { return nil }
        if file == .thumbLg { Self.touch(url) }
        return url
    }

    /// 편집을 입힌 썸네일을 쓰고, 같은 사진의 다른 편집이나 다른 원본으로 그린 옛 파일을 지운다.
    func saveEdited(_ data: Data, of photoId: Photo.ID, sha256: String, editJson: String, _ file: File) throws {
        let folder = editedFolder(of: file)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = Self.editedFileName(of: photoId, sha256: sha256, editJson: editJson)
        try data.write(to: folder.appending(path: name), options: .atomic)
        let prefix = Self.idName(photoId) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for old in names where old.hasPrefix(prefix) && old != name {
            try? FileManager.default.removeItem(at: folder.appending(path: old))
        }
    }

    /// 편집을 입힌 썸네일 중 `photos`의 지금 편집과 원본에 맞지 않는 것을 지운다. 목록에서 빠진 사진, 편집이 바뀌었거나 원래대로 한 사진의 파일이다.
    /// 해시를 넣기 전의 이름이어도 지금 편집에 맞으면 남긴다. 처음 볼 때 새 이름으로 옮긴다(`existingEdited`).
    /// `removeAll(except:)`처럼 끝까지 받은 목록(휴지통 포함)으로만 부른다. `savedBefore`보다 늦게 쓴 파일은 남긴다.
    func removeEdited(keeping photos: [Photo], savedBefore cutoff: Date = .distantFuture) {
        let keep = Set(photos.flatMap { photo in
            photo.editJson.map { [
                Self.editedFileName(of: photo.id, sha256: photo.sha256, editJson: $0),
                Self.editedFileName(of: photo.id, editJson: $0),
            ] } ?? []
        })
        for file in [File.thumbSm, .thumbLg] {
            let folder = editedFolder(of: file)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { continue }
            for name in names where !keep.contains(name) {
                Self.remove(folder.appending(path: name), savedBefore: cutoff)
            }
        }
    }

    /// `photoIds`에 없는 사진의 작은 썸네일을 지운다. 끝까지 받은 목록(휴지통 포함)으로만 부른다.
    /// 받다 만 목록으로 부르면 아직 받지 못한 사진의 썸네일까지 지워 서버가 꺼졌을 때 빈 칸이 된다.
    /// 이름의 앞(사진 id의 해시)만 본다. 해시를 넣기 전의 이름도 같은 규칙으로 남긴다.
    /// `savedBefore`는 목록을 받아 지우기 시작한 때다. 지우는 동안 새로 받은 파일은 그보다 늦게 쓰여 남는다.
    func removeAll(except photoIds: Set<Photo.ID>, savedBefore cutoff: Date = .distantFuture) {
        let keep = Set(photoIds.map(Self.idName))
        let folder = folder(of: .thumbSm)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)) else { return }
        for name in names where !keep.contains(String(name.prefix(Self.idNameLength))) {
            Self.remove(folder.appending(path: name), savedBefore: cutoff)
        }
    }

    private static func remove(_ url: URL, savedBefore cutoff: Date) {
        if cutoff != .distantFuture {
            guard let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  saved < cutoff else { return }
        }
        try? FileManager.default.removeItem(at: url)
    }

    /// 큰 썸네일(편집을 입힌 것 포함)이 `limit`를 넘으면 마지막으로 본 때가 오래된 것부터 지워 그 아래로 맞춘다.
    /// 본 때는 파일의 수정 시각이다. 받을 때 정해지고 다시 볼 때 `existing`이 새로 한다.
    func trimLarge(to limit: Int = Self.largeLimit) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = [folder(of: .thumbLg), editedFolder(of: .thumbLg)].flatMap { folder in
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        }
        let sized = files.compactMap { url -> (url: URL, size: Int, seen: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = sized.reduce(0) { $0 + $1.size }
        for file in sized.sorted(by: { $0.seen < $1.seen }) {
            guard total > limit else { return }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
        }
    }

    /// 확대한 원본이 `limit`나 `count`장을 넘으면 마지막으로 본 때가 오래된 것부터 지운다. `keeping`은 지금 보는 원본이라 남긴다.
    func trimOriginals(keeping current: URL? = nil, limit: Int = Self.originalLimit, count: Int = Self.originalCount) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder(of: .original), includingPropertiesForKeys: Array(keys))) ?? []
        let files = urls.compactMap { url -> (url: URL, size: Int, seen: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.size }
        var left = files.count
        for file in files.sorted(by: { $0.seen < $1.seen }) where file.url.lastPathComponent != current?.lastPathComponent {
            guard total > limit || left > count else { return }
            try? FileManager.default.removeItem(at: file.url)
            total -= file.size
            left -= 1
        }
    }

    private func folder(of file: File) -> URL {
        (file == .thumbSm ? kept : purgeable).appending(path: file.rawValue, directoryHint: .isDirectory)
    }

    /// `thumb_sm`과 나란히 둔다. `thumb_sm` 안에 두면 `removeAll(except:)`가 폴더째 지운다.
    private func editedFolder(of file: File) -> URL {
        (file == .thumbSm ? kept : purgeable).appending(path: "edited_\(file.rawValue)", directoryHint: .isDirectory)
    }

    private static let idNameLength = 64

    /// 해시를 넣기 전의 이름이자 새 이름의 앞부분.
    private static func idName(_ photoId: Photo.ID) -> String { sha256(photoId) }

    /// `{사진 id의 해시}-{원본의 sha256}`.
    static func fileName(of photoId: Photo.ID, sha256 contentHash: String) -> String {
        "\(idName(photoId))-\(safe(contentHash))"
    }

    /// `{사진 id의 해시}-{원본의 sha256}-{편집 글자의 해시}.jpg`. 편집 글자는 서버가 정규화한 그대로 해시한다(docs/PHOTO_EDIT.md 1-3).
    static func editedFileName(of photoId: Photo.ID, sha256 contentHash: String, editJson: String) -> String {
        "\(idName(photoId))-\(safe(contentHash))-\(sha256(editJson)).jpg"
    }

    /// 해시를 넣기 전의 편집 썸네일 이름. 위젯도 이 이름을 쓴다(`WidgetSupplier.thumbnailName`).
    static func editedFileName(of photoId: Photo.ID, editJson: String) -> String {
        "\(idName(photoId))-\(sha256(editJson)).jpg"
    }

    /// 서버의 sha256은 16진수 글자다. 아니면(테스트, 깨진 값) 한 번 더 해시해 파일 이름에 쓸 수 있는 글자로 만든다.
    static func safe(_ contentHash: String) -> String {
        let isHex = !contentHash.isEmpty && contentHash.count <= 128 && contentHash.allSatisfy { $0.isHexDigit && $0.isASCII }
        return isHex ? contentHash.lowercased() : sha256(contentHash)
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }

    private static func touch(_ url: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: url.path(percentEncoded: false))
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
