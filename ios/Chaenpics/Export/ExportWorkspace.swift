import Foundation

/// 내보낼 파일을 만드는 임시 폴더.
enum ExportWorkspace {
    static let url = URL.temporaryDirectory.appending(path: "export", directoryHint: .isDirectory)

    /// 만들거나 공유하다가 앱이 꺼지면 지울 사람이 없어, 앱을 켤 때 비운다.
    static func removeLeftovers(in url: URL = url) { try? FileManager.default.removeItem(at: url) }
}
