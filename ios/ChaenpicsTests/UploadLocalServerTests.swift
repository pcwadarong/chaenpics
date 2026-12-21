import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

private struct AnyLogin: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer local", forHTTPHeaderField: "Authorization")
    }
}

private final class TaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, any Error>?
    func set(_ task: Task<Void, any Error>) { lock.withLock { self.task = task } }
    func cancel() { lock.withLock { task?.cancel() } }
}

/// 로컬 서버(`api/`의 `npm run dev`)에 실제로 올린다. 주소를 줄 때만 돈다.
/// `TEST_RUNNER_CHAENPICS_LOCAL_API=http://localhost:8787 xcodebuild ... test`
/// 사진은 매번 새로 그린 JPEG라 실제 사진이 아니고, 돌릴 때마다 새 사진이 받은 편지함에 쌓인다.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CHAENPICS_LOCAL_API"] != nil))
struct UploadLocalServerTests {
    private let directory = URL.temporaryDirectory.appending(path: "upload-local-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test("백그라운드 세션으로 목 사진을 올리다 끊고 다시 열면 남은 것까지 받은 편지함에 기록되고, R2의 원본이 사진 앱의 원본과 같아야 한다")
    func uploadsToLocalServer() async throws {
        let base = try #require(URL(string: ProcessInfo.processInfo.environment["CHAENPICS_LOCAL_API"] ?? ""))
        let client = APIClient(baseURL: base, login: AnyLogin())
        // 앱처럼 백그라운드 세션으로 보낸다. 끊은 뒤에도 PUT은 이어 가고, 다시 연 큐는 그 결과를 받거나 남은 것만 보낸다.
        let uploads = BackgroundUploads(identifier: "test-uploads-\(UUID().uuidString)", wifiOnly: { false })
        let server = HTTPUploadServer(client: client, uploads: uploads)
        let stills = (0..<3).map { _ in randomJPEG() }
        // 영상은 서버가 열어 보지 않는다. 키가 내용 해시라 돌릴 때마다 다르게 만든다.
        let motion = Data("motion-\(UUID())".utf8)
        let live = MockPhotoLibrary.Item(
            asset: LibraryAsset(id: "local-live-\(UUID())", kind: .live, takenAt: .now, width: 64, height: 48, duration: nil),
            files: [
                (LibraryResource(role: .original, fileName: "IMG_L.JPG", uti: "public.jpeg"), stills[2]),
                (LibraryResource(role: .pairedVideo, fileName: "IMG_L.MOV", uti: "com.apple.quicktime-movie"), motion),
            ]
        )
        let items = stills.prefix(2).enumerated().map { index, data in
            MockPhotoLibrary.Item(
                asset: LibraryAsset(
                    id: "local-\(index)-\(UUID())", kind: .photo, takenAt: .now, width: 64, height: 48, duration: nil,
                    location: Coordinate(lat: 37.5, lng: 127)
                ),
                files: [(LibraryResource(role: .original, fileName: "IMG_\(index).JPG", uti: "public.jpeg"), data)]
            )
        } + [live]
        let library = MockPhotoLibrary(items)

        // 첫 장을 기록하면 끊는다.
        let box = TaskBox()
        let first = UploadQueue(directory: directory, library: library, server: server) { items in
            if items.contains(where: { if case .recorded = $0.state { true } else { false } }) { box.cancel() }
        }
        try await first.open()
        try await first.add(items.map(\.asset))
        let running = Task { try await first.run(known: KnownOriginals()) }
        box.set(running)
        await #expect(throws: CancellationError.self) { try await running.value }
        let interrupted = await first.summary
        #expect(interrupted.recorded == 1)
        #expect(interrupted.pending == 2)

        let second = UploadQueue(directory: directory, library: library, server: server)
        try await second.open()
        try await second.run(known: KnownOriginals())

        let summary = await second.summary
        #expect(summary.recorded == 3)
        #expect(summary.failed == 0)
        #expect(await library.writes.count == 4, "끊기 전에 올린 사진은 다시 꺼내지 않는다. 라이브는 사진과 영상 두 파일")

        // 받은 편지함에서 보이고, R2에서 받은 원본이 사진 앱의 바이트와 같다.
        struct Inbox: Decodable { let id: String }
        struct Listed: Decodable { let id: String; let sha256: String; let sourceAssetId: String? }
        let inbox = try await client.send(.get, "/folders/inbox", as: Inbox.self).id
        let listed = try await client.fetchList("/folders/\(inbox)/photos", as: Listed.self).items
        for (item, data) in zip(items, stills) {
            let photo = try #require(listed.first { $0.sha256 == data.sha256 }, "받은 편지함에 없음: \(item.asset.id)")
            #expect(photo.sourceAssetId == item.asset.id)
            let downloaded = directory.appending(path: "download-\(photo.id)")
            try await client.download("/photos/\(photo.id)/original", to: downloaded)
            #expect(try FileDigest.sha256(of: downloaded) == data.sha256)
        }
        let states = await second.items.map(\.state)
        let liveState = states[2]
        guard case let .recorded(recorded) = liveState else { Issue.record("라이브 포토가 기록되지 않음"); return }
        #expect(recorded.leftOut.isEmpty)
        #expect(recorded.isFullyBackedUp)
        let video = directory.appending(path: "download-live-video")
        try await client.download("/photos/\(recorded.photoId)/live_video", to: video)
        #expect(try Data(contentsOf: video) == motion, "R2의 영상이 사진 앱의 영상과 같다")
        try? FileManager.default.removeItem(at: directory)
    }

    /// 매번 다른 색과 크기의 작은 JPEG.
    private func randomJPEG() -> Data {
        let width = Int.random(in: 40...90), height = Int.random(in: 30...70)
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        for _ in 0..<12 {
            context.setFillColor(red: .random(in: 0...1), green: .random(in: 0...1), blue: .random(in: 0...1), alpha: 1)
            context.fill(CGRect(x: .random(in: 0..<width), y: .random(in: 0..<height), width: 20, height: 20))
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        let exif: [CFString: Any] = [kCGImagePropertyExifOffsetTimeOriginal: "+09:00"]
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
