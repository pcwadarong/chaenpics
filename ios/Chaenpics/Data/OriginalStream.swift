import Foundation

/// 원본 파일을 다 받지 않고 필요한 부분만 읽는 통로. 사진 화면의 동영상 재생이 쓴다(docs/PLAN.md "사진 화면의 동영상 재생").
/// 원본은 읽기만 한다.
protocol OriginalStream: Sendable {
    /// 파일 전체의 바이트 수.
    func length() async throws -> Int64
    /// `range`를 앞에서부터 도착하는 대로 조각으로 준다. 받는 쪽이 그만 읽으면 받기도 멈춘다.
    func read(_ range: Range<Int64>) -> AsyncThrowingStream<Data, any Error>
}

/// 원본을 먼저 폰에 다 받아 두고 거기서 읽는다. 조각으로 받을 수 없는 저장소(목데이터, 테스트)가 쓴다.
/// 받은 사본은 이 값이 사라질 때 지운다.
final class CopiedOriginalStream: OriginalStream, @unchecked Sendable {
    private let copy: @Sendable (URL) async throws -> Void
    private let url: URL
    private let lock = NSLock()
    private var copying: Task<Void, any Error>?

    init(fileExtension: String, copy: @escaping @Sendable (URL) async throws -> Void) {
        url = Self.directory.appending(path: "\(UUID().uuidString).\(fileExtension.isEmpty ? "mov" : fileExtension)")
        self.copy = copy
    }

    deinit {
        copying?.cancel()
        try? FileManager.default.removeItem(at: url)
    }

    static let directory = URL.temporaryDirectory.appending(path: "VideoStreams", directoryHint: .isDirectory)

    /// 받는 조각의 크기. 재생기가 바로바로 쓰게 작게 나눈다.
    static let chunkSize = 256 * 1024

    func length() async throws -> Int64 {
        try await prepared()
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        return Int64(size)
    }

    func read(_ range: Range<Int64>) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task { [url] in
                do {
                    try await self.prepared()
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    try handle.seek(toOffset: UInt64(range.lowerBound))
                    var offset = range.lowerBound
                    while offset < range.upperBound {
                        try Task.checkCancellation()
                        let count = Int(min(Int64(Self.chunkSize), range.upperBound - offset))
                        guard let data = try handle.read(upToCount: count), !data.isEmpty else { break }
                        continuation.yield(data)
                        offset += Int64(data.count)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// 처음 부를 때 한 번 받는다. 받지 못했으면 다음에 다시 받는다.
    private func prepared() async throws {
        let task = lock.withLock {
            if let copying { return copying }
            let task = Task { [url, copy] in
                try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
                try await copy(url)
            }
            copying = task
            return task
        }
        do {
            try await task.value
        } catch {
            lock.withLock { if copying == task { copying = nil } }
            throw error
        }
    }
}
