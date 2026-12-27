import AVFoundation
import Foundation
import Testing
@testable import Chaenpics

/// 사진 화면의 동영상 재생에서 원본을 조각으로 받는다. 서명된 주소는 몇 분 쓰고, 만료되면 다시 받아 같은 자리부터 잇는다.
struct RemoteOriginalStreamTests {
    /// 0부터 늘어나는 바이트. 어느 자리를 받았는지 값으로 안다.
    private static let file = Data((0..<10_000).map { UInt8($0 % 251) })

    /// 서버는 서명된 주소로 넘기고, R2는 Range만큼 준다. `expired`에 든 번째 R2 요청은 만료(403 XML)로 답한다.
    private static func server(expired: Set<Int> = [], missing: Bool = false, ignoresRange: Bool = false) -> (host: String, r2Calls: Counter) {
        let r2Calls = Counter()
        let host = FakeServer.start { request in
            let url = request.url!
            if url.host()!.hasPrefix("r2.") {
                return .later {
                    let call = await r2Calls.next()
                    if missing { return .bytes(404, headers: ["Content-Type": "application/xml"], Data("<Error><Code>NoSuchKey</Code></Error>".utf8)) }
                    if expired.contains(call) {
                        return .bytes(403, headers: ["Content-Type": "application/xml"], Data("<Error><Code>ExpiredRequest</Code></Error>".utf8))
                    }
                    if ignoresRange {
                        // Range를 무시하고 처음부터 다 주는 저장소. 본문은 빈 조각을 섞어 1,000바이트씩 온다.
                        let chunks = stride(from: 0, to: file.count, by: 1_000).flatMap { [Data(), file.subdata(in: $0..<min($0 + 1_000, file.count))] }
                        return .chunks(200, headers: ["Content-Type": "application/octet-stream", "Content-Length": "\(file.count)"], chunks)
                    }
                    return ranged(request)
                }
            }
            let signed = URL(string: "http://r2.\(url.host()!)/bucket/originals/abc.mov?X-Amz-Signature=secret\(UUID().uuidString)")!
            // `.redirect`는 URLProtocol이 넘기는 길이라 앱이 넘기지 않기로 하면 답이 끝나지 않는다. 진짜 HTTP처럼 302를 그대로 준다.
            return .bytes(302, headers: ["Location": signed.absoluteString], Data())
        }
        return (host, r2Calls)
    }

    private static func ranged(_ request: URLRequest) -> FakeServer.Reply {
        let header = request.value(forHTTPHeaderField: "Range") ?? ""
        let parts = header.replacing("bytes=", with: "").split(separator: "-").compactMap { Int($0) }
        let start = parts.first ?? 0
        let end = min(parts.count > 1 ? parts[1] : file.count - 1, file.count - 1)
        return .bytes(206, headers: [
            "Content-Type": "application/octet-stream", "Content-Range": "bytes \(start)-\(end)/\(file.count)",
        ], file.subdata(in: start..<(end + 1)))
    }

    private static func read(_ stream: any OriginalStream, _ range: Range<Int64>) async throws -> Data {
        var data = Data()
        for try await chunk in stream.read(range) { data.append(chunk) }
        return data
    }

    @Test("서명된 주소에서 고른 범위만 받고, 로그인 헤더는 R2에 보내지 않아야 한다")
    func readsOnlyTheRange() async throws {
        let (host, _) = Self.server()
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        #expect(try await stream.length() == 10_000)
        #expect(try await Self.read(stream, 1_000..<1_500) == Self.file.subdata(in: 1_000..<1_500))
        let requests = FakeServer.requests(host)
        let toR2 = requests.filter { $0.url!.host()!.hasPrefix("r2.") }
        #expect(toR2.map { $0.value(forHTTPHeaderField: "Range") } == ["bytes=0-0", "bytes=1000-1499"])
        #expect(toR2.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        // 주소를 다시 쓰니 서버에는 한 번만 묻는다.
        #expect(requests.filter { $0.url!.path() == "/photos/p1/original" }.count == 1)
    }

    @Test("R2가 만료로 거절하면 서버에서 주소를 다시 받아 같은 자리부터 이어야 한다")
    func refreshesExpiredLink() async throws {
        let (host, _) = Self.server(expired: [1])
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        #expect(try await Self.read(stream, 2_000..<2_100) == Self.file.subdata(in: 2_000..<2_100))
        #expect(FakeServer.requests(host).filter { $0.url!.path() == "/photos/p1/original" }.count == 2)
    }

    @Test("받은 주소는 4분이 지나면 쓰지 않고 새로 받아야 한다")
    func refreshesOldLink() async throws {
        let (host, _) = Self.server()
        let clock = Clock()
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original", now: { clock.now })

        _ = try await Self.read(stream, 0..<10)
        clock.advance(by: 3 * 60)
        _ = try await Self.read(stream, 10..<20)
        #expect(FakeServer.requests(host).filter { $0.url!.path() == "/photos/p1/original" }.count == 1)
        clock.advance(by: 61)
        _ = try await Self.read(stream, 20..<30)
        #expect(FakeServer.requests(host).filter { $0.url!.path() == "/photos/p1/original" }.count == 2)
    }

    @Test("계속 만료로 거절되면 멈추고, 오류에 서명된 주소가 들어가지 않아야 한다")
    func givesUpAndHidesLink() async throws {
        let (host, _) = Self.server(expired: [1, 2, 3, 4])
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        await #expect(throws: APIError.fileLinkRefused) { try await Self.read(stream, 0..<10) }
        do {
            _ = try await Self.read(stream, 0..<10)
        } catch {
            #expect(!String(describing: error).contains("Signature"))
            #expect(!String(describing: error).contains("r2."))
        }
    }

    @Test("Range를 무시하고 처음부터 여러 조각으로 주면, 처음부터 읽을 때는 고른 만큼만 받아야 한다")
    func wholeFileFromStart() async throws {
        let (host, _) = Self.server(ignoresRange: true)
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        #expect(try await Self.read(stream, 0..<2_500) == Self.file.subdata(in: 0..<2_500))
        #expect(try await stream.length() == 10_000)
    }

    @Test("Range를 무시하고 처음부터 주면, 뒤쪽을 읽을 때는 앞부분을 버리며 받지 않고 바로 실패해야 한다")
    func wholeFileForLaterRange() async throws {
        let (host, r2Calls) = Self.server(ignoresRange: true)
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        await #expect(throws: APIError.invalidResponse(status: 200)) { try await Self.read(stream, 5_000..<5_100) }
        // 같은 답을 되풀이해 받지 않는다.
        #expect(await r2Calls.count == 1)
    }

    @Test("R2에 파일이 없으면 다시 받지 않고 없다고 알려야 한다")
    func missingFile() async throws {
        let (host, r2Calls) = Self.server(missing: true)
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        await #expect(throws: APIError.fileMissing) { try await Self.read(stream, 0..<10) }
        #expect(await r2Calls.count == 1)
    }

    @Test("사진이 없으면 서버의 오류를 그대로 알려야 한다")
    func photoNotFound() async throws {
        let host = FakeServer.start { _ in .json(404, #"{"error":"photo_not_found","photo_ids":["p1"]}"#) }
        let stream = RemoteOriginalStream(client: makeClient(host: host), path: "/photos/p1/original")

        await #expect(throws: PhotoRepositoryError.photoNotFound("p1")) { try await stream.length() }
    }

    @Test("Content-Range의 전체 크기를 읽어야 한다")
    func contentRange() {
        #expect(RangedResponse.total(fromContentRange: "bytes 0-99/1645") == 1645)
        #expect(RangedResponse.total(fromContentRange: "bytes 0-99/*") == nil)
        #expect(RangedResponse.total(fromContentRange: nil) == nil)
    }
}

/// 테스트가 정하는 시계.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Date(timeIntervalSince1970: 1_800_000_000)

    var now: Date { lock.withLock { current } }
    func advance(by seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// 동영상 파일을 조각으로 읽어 AVFoundation에 넘기고, 사진 화면이 보이는 장 하나의 것만 튼다.
@MainActor
struct PhotoVideosTests {
    private static func fixture(_ name: String) throws -> URL {
        let parts = name.split(separator: ".")
        return try #require(Bundle(for: BundleToken.self).url(forResource: String(parts[0]), withExtension: String(parts[1])))
    }

    private static func video(_ id: String, name: String = "rotated.mov", editJson: String? = nil, durationMs: Int = 2_000) -> Photo {
        let ext = String(name.split(separator: ".").last ?? "mov")
        var photo = Photo.exported(
            id, data: Data(id.utf8), fileExtension: ext, mime: ext == "mp4" ? "video/mp4" : "video/quicktime", kind: .video,
            fileName: name, width: 640, height: 480, durationMs: durationMs
        )
        photo.editJson = editJson
        return photo
    }

    /// 파일을 그대로 읽는 통로. 몇 바이트를 넘겼는지 센다. `gate`가 있으면 처음 읽을 때 기다린다.
    private final class FileStream: OriginalStream, @unchecked Sendable {
        let url: URL
        let gate: Gate?
        let fails: Bool
        private let lock = NSLock()
        private var served: Int64 = 0

        init(_ url: URL, gate: Gate? = nil, fails: Bool = false) {
            self.url = url
            self.gate = gate
            self.fails = fails
        }

        var servedBytes: Int64 { lock.withLock { served } }

        func length() async throws -> Int64 {
            if let gate { _ = await gate.enter() }
            if fails { throw APIError.unreachable(.notConnectedToInternet) }
            return Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }

        /// 이 범위의 바이트는 `held`가 열릴 때까지 내주지 않는다. 느린 망에서 파일 가운데를 아직 받지 못한 때를 흉내 낸다.
        var heldRange: Range<Int64>?
        let held = Gate()

        func read(_ range: Range<Int64>) -> AsyncThrowingStream<Data, any Error> {
            let data = (try? Data(contentsOf: url)) ?? Data()
            let end = min(range.upperBound, Int64(data.count))
            let chunk: Int64 = 64 * 1024
            return AsyncThrowingStream { continuation in
                let task = Task {
                    var offset = range.lowerBound
                    while offset < end {
                        if let heldRange = self.heldRange, heldRange.contains(offset) { _ = await self.held.enter() }
                        if Task.isCancelled { break }
                        let next = min(offset + chunk, end)
                        self.lock.withLock { self.served += next - offset }
                        continuation.yield(data.subdata(in: Int(offset)..<Int(next)))
                        offset = next
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }

    private func videos(_ streams: [Photo.ID: FileStream], opened: IdLogBox = IdLogBox()) -> PhotoVideos {
        PhotoVideos { photo in
            opened.ids.append(photo.id)
            return StreamedVideo(photo: photo, stream: streams[photo.id]!)
        }
    }

    final class IdLogBox { var ids: [Photo.ID] = [] }

    @Test("재생을 누르기 전에는 받지 않고, 누르면 받은 만큼으로 바로 틀어야 한다")
    func startsOnPress() async throws {
        let big = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        try await videoData(.mov, hasLocation: false, big: BigVideo(width: 1280, height: 720, frames: 60)).write(to: big)
        defer { try? FileManager.default.removeItem(at: big) }
        let photo = Self.video("v1", name: "big.mov")
        let total = Int64(try big.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        let stream = FileStream(big)
        // 파일 뒤쪽 절반(끝의 목차 자리는 빼고)을 아직 받지 못한 채로 둔다.
        stream.heldRange = (total / 2)..<(total - 512 * 1024)
        let opened = IdLogBox()
        let videos = videos([photo.id: stream], opened: opened)
        #expect(!videos.isActive(photo))
        #expect(opened.ids.isEmpty)

        videos.toggle(photo)
        #expect(videos.phase == .preparing)
        try await waitUntil { videos.phase == .ready && videos.player?.isReady == true }
        #expect(videos.isPlaying(photo))
        // 파일 뒤쪽 절반을 받기 전에 틀기 시작했다.
        #expect(stream.servedBytes < total)

        videos.toggle(photo)
        #expect(!videos.isPlaying(photo))
        videos.release()
        #expect(!videos.isActive(photo))
        #expect(videos.player == nil)
    }

    @Test("받는 중에 다른 장으로 넘기면, 다 받은 뒤에 앞 장의 영상을 틀지 않아야 한다")
    func ignoresLatePreparation() async throws {
        let gate = Gate()
        let first = Self.video("v1")
        let second = Self.video("v2", name: "h264-640x480.mp4")
        let videos = videos([
            first.id: FileStream(try Self.fixture("rotated.mov"), gate: gate),
            second.id: FileStream(try Self.fixture("h264-640x480.mp4")),
        ])
        videos.toggle(first)
        await gate.waitForCalls(1)
        videos.release()
        videos.toggle(second)
        await gate.open(1)
        try await waitUntil { videos.phase == .ready }
        #expect(videos.isActive(second))
        #expect(!videos.isActive(first))
        #expect(videos.photoId == second.id)
    }

    @Test("편집한 동영상은 줄인 범위만 틀고, 모르는 편집은 원본 그대로 처음부터 끝까지 틀어야 한다")
    func playsTrimmedRange() async throws {
        let trimmed = Self.video("v1", editJson: #"{"trim":{"end_ms":1500,"start_ms":500},"v":1}"#)
        let unknown = Self.video("v2", editJson: #"{"v":99}"#)
        let streams = [
            trimmed.id: FileStream(try Self.fixture("rotated.mov")), unknown.id: FileStream(try Self.fixture("rotated.mov")),
        ]
        let videos = videos(streams)

        videos.toggle(trimmed)
        try await waitUntil { videos.phase == .ready }
        #expect(videos.startMs == 500)
        #expect(videos.endMs == 1_500)
        #expect(videos.lengthMs == 1_000)
        #expect(try #require(videos.player).currentMs >= 500)

        videos.release()
        videos.toggle(unknown)
        try await waitUntil { videos.phase == .ready }
        #expect(videos.startMs == 0)
        #expect(videos.endMs == videos.player?.fileMs)
    }

    @Test("돌리거나 자른 동영상은 그 모습의 크기로 그려야 한다")
    func appliesGeometry() async throws {
        // 세로로 돌린 640x480 영상(보이는 크기 480x640)을 한 번 더 돌리면 640x480이다.
        let turned = Self.video("v1", editJson: #"{"turns":1,"v":1}"#)
        let videos = videos([turned.id: FileStream(try Self.fixture("rotated.mov"))])
        videos.toggle(turned)
        try await waitUntil { videos.phase == .ready }
        let player = try #require(videos.player)
        #expect(player.orientedSize == CGSize(width: 480, height: 640))
        let composition = try #require(player.player.currentItem?.videoComposition)
        #expect(composition.renderSize == CGSize(width: 640, height: 480))
    }

    @Test("받지 못하면 틀지 못했다고 알리고, 다시 누르면 새로 받아야 한다")
    func failsAndRetries() async throws {
        let photo = Self.video("v1")
        let opened = IdLogBox()
        let videos = videos([photo.id: FileStream(try Self.fixture("rotated.mov"), fails: true)], opened: opened)
        videos.toggle(photo)
        try await waitUntil { videos.phase == .failed }
        #expect(videos.isActive(photo))

        videos.toggle(photo)
        #expect(videos.phase == .preparing)
        #expect(opened.ids == [photo.id, photo.id])
    }

    @Test("진행 막대를 끄는 동안 멈췄다가, 놓으면 이어 틀어야 한다")
    func scrubsAndResumes() async throws {
        let photo = Self.video("v1")
        let videos = videos([photo.id: FileStream(try Self.fixture("rotated.mov"))])
        videos.toggle(photo)
        try await waitUntil { videos.phase == .ready }
        #expect(videos.isPlaying(photo))

        videos.beginScrub()
        #expect(videos.isScrubbing)
        videos.scrub(to: 1_000)
        #expect(!videos.isPlaying(photo))
        #expect(videos.elapsedMs == 1_000)
        videos.endScrub()
        #expect(!videos.isScrubbing)
        #expect(videos.isPlaying(photo))

        // 넘겨서 놓으면 막대를 잡은 채라도 풀린다.
        videos.beginScrub()
        videos.release()
        #expect(!videos.isScrubbing)
    }

    @Test("막대를 끄는 중에 틀지 못하게 되면 장 잠금을 풀고, 놓아도 다시 틀지 않아야 한다")
    func scrubFailureUnlocks() async throws {
        let photo = Self.video("v1")
        let videos = videos([photo.id: FileStream(try Self.fixture("rotated.mov"))])
        videos.toggle(photo)
        try await waitUntil { videos.phase == .ready }
        videos.beginScrub()
        #expect(videos.isScrubbing)

        // 받다가 끊긴 것처럼 재생기에 실패를 알린다. 막대가 화면에서 빠져 손을 뗐다는 알림은 오지 않는다.
        let item = try #require(videos.player?.player.currentItem)
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        try await waitUntil { videos.phase == .failed }
        #expect(!videos.isScrubbing)

        // 늦게 손을 뗀 알림이 와도 틀지 않는다.
        videos.endScrub()
        #expect(!videos.isPlaying(photo))
        #expect(videos.phase == .failed)
    }

    @Test("편집이 바뀌면 옛 편집의 재생기를 쓰지 않아야 한다")
    func editChangeDropsPlayer() async throws {
        var photo = Self.video("v1")
        let videos = videos([photo.id: FileStream(try Self.fixture("rotated.mov"))])
        videos.toggle(photo)
        try await waitUntil { videos.phase == .ready }
        photo.editJson = #"{"turns":1,"v":1}"#
        #expect(!videos.isActive(photo))
    }

    @Test("시험 파일들을 AVFoundation이 열거나, 열지 못하면 틀지 못했다고 알려야 한다", arguments: ["pcm-audio.mp4", "h264-640x480.mp4", "rotated.mov"])
    func fixtures(name: String) async throws {
        let photo = Self.video("v1", name: name)
        let videos = videos([photo.id: FileStream(try Self.fixture(name))])
        videos.toggle(photo)
        try await waitUntil { videos.phase == .failed || (videos.phase == .ready && videos.player?.isReady == true) }
        // 셋 다 iOS가 트는 형식이다. 실패하면 화면은 "동영상을 틀지 못했어요"를 보인다.
        #expect(videos.phase == .ready)
        let player = try #require(videos.player)
        let expected = name == "rotated.mov" ? CGSize(width: 480, height: 640) : CGSize(width: 640, height: 480)
        #expect(player.orientedSize == expected)
        #expect(player.fileMs >= 1_900)
    }

    @Test("형식 이름은 mime을 먼저 보고, 모르면 확장자로 정해야 한다")
    func contentType() {
        #expect(StreamedVideo.contentType(mime: "video/mp4", fileExtension: "MOV") == "public.mpeg-4")
        #expect(StreamedVideo.contentType(mime: "video/quicktime", fileExtension: "") == "com.apple.quicktime-movie")
        #expect(StreamedVideo.contentType(mime: "application/octet-stream", fileExtension: "m4v") == "com.apple.m4v-video")
        #expect(StreamedVideo.contentType(mime: "application/octet-stream", fileExtension: "") == "com.apple.quicktime-movie")
    }
}

private final class BundleToken {}
