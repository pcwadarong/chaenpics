import CryptoKit
import Foundation

enum FileDigest {
    /// 1MB씩 읽어 계산한다. 몇 GB짜리 동영상도 메모리에 한 번에 올리지 않는다.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: chunkSize) }), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static let chunkSize = 1 << 20
}
