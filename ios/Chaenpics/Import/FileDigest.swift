import CryptoKit
import Foundation

enum FileDigest {
    /// 서버의 키가 되는 SHA-256과, `POST /photos`가 R2의 원본과 견주는 md5(api/README "업로드").
    struct Digests: Hashable, Sendable {
        let sha256: String
        let md5: String
    }

    static func sha256(of url: URL) throws -> String { try digests(of: url).sha256 }

    /// 1MB씩 읽어 두 해시를 한 번에 계산한다. 몇 GB짜리 동영상도 메모리에 한 번에 올리지 않는다.
    static func digests(of url: URL) throws -> Digests {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var sha256 = SHA256()
        var md5 = Insecure.MD5()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: chunkSize) }), !chunk.isEmpty {
            try Task.checkCancellation()
            sha256.update(data: chunk)
            md5.update(data: chunk)
        }
        return Digests(sha256: hex(sha256.finalize()), md5: hex(md5.finalize()))
    }

    private static func hex(_ digest: some Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    static let chunkSize = 1 << 20
}
