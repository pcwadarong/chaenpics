import Foundation

/// 서버가 넘겨 주는 서명된 R2 주소에서 원본의 필요한 부분만 받는다(HTTP Range). 동영상을 다 받기 전에 틀 수 있다.
///
/// - 주소는 서버(`GET /photos/:id/original`)가 5분짜리로 준다. R2는 요청을 시작할 때만 만료를 보니, 받는 중에는 끊기지 않는다.
///   그래서 4분까지는 받은 주소를 다시 쓰고, 그 뒤나 R2가 403(만료)을 주면 서버에서 새로 받아 같은 자리부터 잇는다.
/// - 로그인 헤더는 서버에만 붙이고 R2에는 붙이지 않는다. 서명된 주소는 로그와 오류에 담지 않는다.
actor RemoteOriginalStream: OriginalStream {
    private let client: APIClient
    private let path: String
    private let now: @Sendable () -> Date
    private var link: (url: URL, at: Date)?
    private var total: Int64?

    /// 받은 주소를 다시 쓰는 시간. 서버가 정한 5분보다 짧게 둬서, 요청을 보내는 사이에 만료되지 않는다.
    static let linkLifetime: TimeInterval = 4 * 60
    /// 만료(403)가 이어지면 이만큼만 새 주소를 받아 본다. `APIClient.download`와 같다.
    static let refusalsBeforeGivingUp = 2

    init(client: APIClient, path: String, now: @escaping @Sendable () -> Date = { .now }) {
        self.client = client
        self.path = path
        self.now = now
    }

    func length() async throws -> Int64 {
        if let total { return total }
        // 첫 바이트 하나만 받아 답의 Content-Range에서 전체 크기를 읽는다.
        for try await _ in read(0..<1) {}
        guard let total else { throw APIError.invalidResponse(status: 206) }
        return total
    }

    nonisolated func read(_ range: Range<Int64>) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await self.pump(range, into: continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func pump(_ range: Range<Int64>, into continuation: AsyncThrowingStream<Data, any Error>.Continuation) async throws {
        var offset = range.lowerBound
        var refusals = 0
        while offset < range.upperBound {
            let url = try await signedURL(fresh: refusals > 0)
            let response = try await client.ranged(url, offset..<range.upperBound)
            switch response.status {
            case 206, 200:
                if let total = response.total { self.total = total }
                // 서버가 Range를 무시하고 처음부터 주면(200) 앞부분을 버린다.
                var skip = response.status == 200 ? offset : 0
                for try await var data in response.body {
                    if skip > 0 {
                        let dropped = min(Int64(data.count), skip)
                        data = data.dropFirst(Int(dropped))
                        skip -= dropped
                    }
                    let wanted = Int(min(Int64(data.count), range.upperBound - offset))
                    guard wanted > 0 else { break }
                    continuation.yield(wanted == data.count ? data : data.prefix(wanted))
                    offset += Int64(wanted)
                    if offset >= range.upperBound { break }
                }
                // 끊기지 않고 끝났는데 덜 왔으면, 파일이 이보다 짧다.
                if offset < range.upperBound, let total = self.total, offset >= total { return }
                if offset < range.upperBound { throw APIError.unreachable(.networkConnectionLost) }
            case 403 where response.isXML:
                refusals += 1
                guard refusals <= Self.refusalsBeforeGivingUp else { throw APIError.fileLinkRefused }
            case 404 where response.isXML:
                throw APIError.fileMissing
            case 416:
                // 파일 끝을 넘겨 읽었다. 읽을 것이 없다.
                return
            case let status:
                throw APIError.invalidResponse(status: status)
            }
        }
    }

    private func signedURL(fresh: Bool) async throws -> URL {
        if !fresh, let link, now().timeIntervalSince(link.at) < Self.linkLifetime { return link.url }
        let url = try await client.signedLink(path)
        link = (url, now())
        return url
    }
}
