import CryptoKit
import Foundation

/// 서버에서 받은 사진 파일을 사진 id와 파일 종류로 폰에 둔다(api/README "앱이 지킬 것").
/// 서명된 주소는 요청마다 달라 URLCache로는 다시 찾을 수 없다. 한 번 받은 파일은 바뀌지 않아서 다시 확인하지 않는다.
struct PhotoFileCache: Sendable {
    /// 서버의 `GET /photos/:id/:file` 이름과 같다.
    enum File: String, Sendable {
        case thumbSm = "thumb_sm"
        case thumbLg = "thumb_lg"
    }

    let directory: URL

    /// 캐시 폴더는 폰이 공간이 모자라면 비울 수 있다. 썸네일은 서버에서 다시 받으면 된다.
    static let standard = PhotoFileCache(
        directory: URL.cachesDirectory.appending(path: "PhotoFiles", directoryHint: .isDirectory)
    )

    /// 사진 id는 서버가 정한 글자라 파일 이름에 그대로 쓰지 않는다. `/`나 `..`가 들어 있으면 다른 자리를 가리킨다.
    func url(of photoId: Photo.ID, _ file: File) -> URL {
        let name = SHA256.hash(data: Data(photoId.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: file.rawValue, directoryHint: .isDirectory).appending(path: name)
    }

    func prepare(_ file: File) throws {
        try FileManager.default.createDirectory(
            at: directory.appending(path: file.rawValue, directoryHint: .isDirectory), withIntermediateDirectories: true
        )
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
