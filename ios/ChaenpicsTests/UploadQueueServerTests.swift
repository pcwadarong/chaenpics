import Foundation
import Testing
@testable import Chaenpics

/// 업로드 큐를 서버마다 가르는 것. staging 앱을 prod 앱으로 덮어도 staging에 올리던 사진이 prod로 가지 않고,
/// 올리지 못한 사본도 지워지지 않아야 한다. 사진은 코드로 그린 JPEG이고 서버는 가짜다.
@Suite(.timeLimit(.minutes(1)))
struct UploadQueueServerTests {
    private let root = URL.temporaryDirectory.appending(path: "queue-server-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let staging = URL(string: "https://chaenpics-api-staging.example.workers.dev")!
    private let prod = URL(string: "https://chaenpics-api-prod.example.workers.dev")!
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func photo(_ id: String, _ seed: Int) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: LibraryAsset(id: id, kind: .photo, takenAt: day, width: 64, height: 48, duration: nil),
            files: [(LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"),
                     imageData(.jpeg, width: 100 + seed, height: 80, hasLocation: false))]
        )
    }

    private var legacy: URL { root.appending(path: "UploadQueue", directoryHint: .isDirectory) }
    private var parent: URL { root.appending(path: "UploadQueues", directoryHint: .isDirectory) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
    private func children(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path(percentEncoded: false))) ?? []).sorted()
    }

    /// `directory`의 큐에 사진을 넣고 꺼내기까지만 한다(PUT 전, `prepared`). 꺼낸 사본이 `files/`에 남는다.
    /// `run`이 첫 PUT에서 401을 받아 멈추게 해, 사본이 남은 채로 둔다.
    private func preparedQueue(at directory: URL, _ ids: [String]) async throws -> (MockPhotoLibrary, [String]) {
        let library = MockPhotoLibrary(ids.enumerated().map { photo($1, $0) })
        let server = FakeUploadServer()
        await server.endSession(ids.count)
        let queue = UploadQueue(directory: directory, library: library, server: server)
        try await queue.open()
        try await queue.add(try await library.assets(ids: ids))
        await #expect(throws: UploadQueue.QueueError.signedOut) { try await queue.run(known: KnownOriginals()) }
        let copies = children(directory.appending(path: "files"))
        #expect(!copies.isEmpty, "꺼낸 사본이 있어야 시험이 된다")
        return (library, copies)
    }

    @Test("서버마다 큐 폴더가 다르고, 같은 서버는 앱을 다시 켜도 같은 폴더여야 한다")
    func folderPerServer() throws {
        let first = try UploadQueue.directory(for: staging, in: root, lastServer: nil)
        let again = try UploadQueue.directory(for: staging, in: root, lastServer: staging.absoluteString)
        let other = try UploadQueue.directory(for: prod, in: root, lastServer: staging.absoluteString)
        #expect(first == again)
        #expect(first != other)
        #expect(first.deletingLastPathComponent() == other.deletingLastPathComponent())
        #expect(try String(contentsOf: first.appending(path: UploadQueue.serverFileName), encoding: .utf8) == staging.absoluteString)
        #expect(try String(contentsOf: other.appending(path: UploadQueue.serverFileName), encoding: .utf8) == prod.absoluteString)
        #expect(try parent.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true, "사진 사본이라 iCloud 백업에서 뺀다")
    }

    @Test("다른 서버의 큐는 이어 올리지 않고, 그 큐의 꺼낸 사본은 지우지 않아야 하며, 그 서버로 돌아가면 이어 올려야 한다")
    func otherServerQueueIsLeftAlone() async throws {
        let stagingDirectory = try UploadQueue.directory(for: staging, in: root, lastServer: nil)
        let (library, copies) = try await preparedQueue(at: stagingDirectory, ["a1", "a2"])

        // prod 빌드가 켜진다. 백그라운드 세션이 앱을 다시 띄운 때도 같은 길(`UploadCenter.start`)이다.
        let prodDirectory = try UploadQueue.directory(for: prod, in: root, lastServer: staging.absoluteString)
        let prodServer = FakeUploadServer()
        let prodQueue = UploadQueue(directory: prodDirectory, library: library, server: prodServer)
        try await prodQueue.open()
        try await prodQueue.run(known: KnownOriginals())
        #expect(await prodQueue.items.isEmpty)
        #expect(await prodServer.uploadRequests.isEmpty, "staging의 사진을 prod로 보내지 않는다")
        #expect(await prodServer.records.isEmpty)
        #expect(children(stagingDirectory.appending(path: "files")) == copies, "prod 큐를 열어도 staging의 사본은 남는다")

        // staging 빌드로 돌아가면 남은 사진을 이어 올린다.
        let back = try UploadQueue.directory(for: staging, in: root, lastServer: prod.absoluteString)
        #expect(back == stagingDirectory)
        let stagingServer = FakeUploadServer()
        let stagingQueue = UploadQueue(directory: back, library: library, server: stagingServer)
        try await stagingQueue.open()
        try await stagingQueue.run(known: KnownOriginals())
        #expect(await stagingQueue.summary.recorded == 2)
        #expect(await stagingServer.records.count == 2)
    }

    @Test("가르기 전의 큐는 마지막으로 쓴 서버가 이 서버면 그대로 이어 올려야 한다")
    func legacyQueueOfThisServerContinues() async throws {
        let (library, copies) = try await preparedQueue(at: legacy, ["a1"])

        let directory = try UploadQueue.directory(for: staging, in: root, lastServer: staging.absoluteString)
        #expect(!exists(legacy))
        #expect(children(directory.appending(path: "files")) == copies, "옮겨도 꺼낸 사본은 그대로다")
        let server = FakeUploadServer()
        let queue = UploadQueue(directory: directory, library: library, server: server)
        try await queue.open()
        try await queue.run(known: KnownOriginals())
        #expect(await queue.summary.recorded == 1)
        #expect(await server.records.count == 1)
    }

    @Test("가르기 전의 큐가 다른 서버의 것이면 그 서버의 큐로 옮기고, 이 서버에서는 올리지 않아야 한다")
    func legacyQueueOfOtherServerMovesThere() async throws {
        let (library, copies) = try await preparedQueue(at: legacy, ["a1", "a2"])

        // staging 앱을 지우지 않고 prod 앱으로 덮었다.
        let prodDirectory = try UploadQueue.directory(for: prod, in: root, lastServer: staging.absoluteString)
        #expect(!exists(legacy))
        let prodServer = FakeUploadServer()
        let prodQueue = UploadQueue(directory: prodDirectory, library: library, server: prodServer)
        try await prodQueue.open()
        try await prodQueue.run(known: KnownOriginals())
        #expect(await prodQueue.items.isEmpty)
        #expect(await prodServer.uploadRequests.isEmpty)

        let stagingDirectory = try UploadQueue.directory(for: staging, in: root, lastServer: prod.absoluteString)
        #expect(children(stagingDirectory.appending(path: "files")) == copies)
        let stagingQueue = UploadQueue(directory: stagingDirectory, library: library, server: FakeUploadServer())
        try await stagingQueue.open()
        #expect(await stagingQueue.items.map(\.id) == ["a1", "a2"])
    }

    @Test("가르기 전의 큐가 어느 서버의 것인지 모르거나 옮길 자리에 큐가 있으면 옆에 두고 어디로도 올리지 않아야 한다")
    func unknownLegacyQueueIsSetAside() async throws {
        let (library, copies) = try await preparedQueue(at: legacy, ["a1"])
        let directory = try UploadQueue.directory(for: prod, in: root, lastServer: nil)
        let aside = children(parent).filter { $0.hasPrefix("legacy-") }
        #expect(aside.count == 1)
        #expect(children(parent.appending(path: aside[0]).appending(path: "files")) == copies, "지우지 않는다")
        #expect(!exists(parent.appending(path: aside[0]).appending(path: UploadQueue.serverFileName)), "어느 서버의 것인지 지어 적지 않는다")
        let queue = UploadQueue(directory: directory, library: library, server: FakeUploadServer())
        try await queue.open()
        #expect(await queue.items.isEmpty)

        // staging 폴더가 이미 있는데 가르기 전의 큐가 또 생겼다(옛 빌드를 다시 깔았다). 합치지 않고 옆에 둔다.
        let stagingDirectory = try UploadQueue.directory(for: staging, in: root, lastServer: nil)
        _ = try await preparedQueue(at: legacy, ["b1"])
        #expect(try UploadQueue.directory(for: staging, in: root, lastServer: staging.absoluteString) == stagingDirectory)
        #expect(children(parent).filter { $0.hasPrefix("legacy-") }.count == 2)
        let staged = UploadQueue(directory: stagingDirectory, library: library, server: FakeUploadServer())
        try await staged.open()
        #expect(await staged.items.isEmpty)
    }

    @Test("큐 폴더에 적힌 서버가 다르면 열지 않아야 한다")
    func markerOfOtherServerIsRefused() throws {
        let directory = try UploadQueue.directory(for: prod, in: root, lastServer: nil)
        try Data(staging.absoluteString.utf8).write(to: directory.appending(path: UploadQueue.serverFileName))
        #expect(throws: UploadQueue.QueueError.otherServer) {
            try UploadQueue.directory(for: prod, in: root, lastServer: nil)
        }
    }

    @Test("캐시가 고쳐 쓰기 전에 읽은 지난 서버가 나와야 한다")
    func lastServerIsReadBeforeClaim() {
        let cache = root.appending(path: "LibraryCache", directoryHint: .isDirectory)
        #expect(LibraryCache.lastServer(cache) == nil)
        LibraryCache.claim(cache, for: staging)
        #expect(LibraryCache.lastServer(cache) == staging.absoluteString)
        LibraryCache.claim(cache, for: prod)
        #expect(LibraryCache.lastServer(cache) == prod.absoluteString)
    }
}
