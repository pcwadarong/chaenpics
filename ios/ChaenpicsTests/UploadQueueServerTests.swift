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

    @Test("옛 큐를 옮기다 실패하면 다음 실행은 캐시 표시가 이 서버로 바뀌었어도 적어 둔 주인에게 옮겨야 한다")
    func failedMoveKeepsOwner() async throws {
        let (library, copies) = try await preparedQueue(at: legacy, ["a1"])
        // 큐 폴더들을 둘 자리에 파일이 있어 폴더를 만들지 못한다. 주인을 적은 뒤에 실패한다.
        try Data().write(to: parent)
        #expect(throws: (any Error).self) { try UploadQueue.directory(for: prod, in: root, lastServer: staging.absoluteString) }
        #expect(exists(legacy))
        #expect(try String(contentsOf: legacy.appending(path: UploadQueue.serverFileName), encoding: .utf8) == staging.absoluteString)

        // 그 사이 캐시 표시가 prod로 바뀌었다. 다음 실행이 prod를 지난 서버로 넘겨도 적어 둔 staging이 이긴다.
        try FileManager.default.removeItem(at: parent)
        let prodDirectory = try UploadQueue.directory(for: prod, in: root, lastServer: prod.absoluteString)
        let prodQueue = UploadQueue(directory: prodDirectory, library: library, server: FakeUploadServer())
        try await prodQueue.open()
        #expect(await prodQueue.items.isEmpty)
        let stagingDirectory = try UploadQueue.directory(for: staging, in: root, lastServer: nil)
        #expect(children(stagingDirectory.appending(path: "files")) == copies)
    }

    @Test("옛 큐에 주인을 적지 못하면 옮기지 않고, 다음 실행은 바뀐 캐시 표시로 이 서버를 주인으로 정하지 않아야 한다")
    func unwritableOwnerIsNotGuessed() async throws {
        let (library, copies) = try await preparedQueue(at: legacy, ["a1"])
        let cache = root.appending(path: "LibraryCache", directoryHint: .isDirectory)
        // 옛 빌드가 적은 캐시 표시.
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(staging.absoluteString.utf8).write(to: cache.appending(path: "server"))
        #expect(LibraryCache.legacyQueueServer(cache) == staging.absoluteString)

        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: legacy.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path(percentEncoded: false)) }
        #expect(throws: (any Error).self) {
            try UploadQueue.directory(for: prod, in: root, lastServer: LibraryCache.legacyQueueServer(cache))
        }
        #expect(exists(legacy), "적지 못하면 옮기지 않는다")
        #expect(!exists(parent))

        // 앱은 이어서 저장소를 만들고, 캐시 표시가 prod로 바뀐다.
        LibraryCache.claim(cache, for: prod)
        #expect(LibraryCache.legacyQueueServer(cache) == nil, "바뀐 표시는 옛 큐의 주인이 아니다")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path(percentEncoded: false))

        let prodDirectory = try UploadQueue.directory(for: prod, in: root, lastServer: LibraryCache.legacyQueueServer(cache))
        let prodQueue = UploadQueue(directory: prodDirectory, library: library, server: FakeUploadServer())
        try await prodQueue.open()
        #expect(await prodQueue.items.isEmpty, "staging 큐가 prod 큐로 들어가지 않는다")
        let aside = children(parent).filter { $0.hasPrefix("legacy-") }
        #expect(aside.count == 1)
        #expect(children(parent.appending(path: aside[0]).appending(path: "files")) == copies)
    }

    @Test("저장소가 큐보다 먼저 만들어져 캐시 표시가 먼저 바뀌어도 옛 큐를 이 서버로 가져오지 않아야 한다")
    func claimBeforeQueueDoesNotAdopt() async throws {
        let (library, _) = try await preparedQueue(at: legacy, ["a1"])
        let cache = root.appending(path: "LibraryCache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(staging.absoluteString.utf8).write(to: cache.appending(path: "server"))

        LibraryCache.claim(cache, for: prod)
        let prodDirectory = try UploadQueue.directory(for: prod, in: root, lastServer: LibraryCache.legacyQueueServer(cache))
        let prodQueue = UploadQueue(directory: prodDirectory, library: library, server: FakeUploadServer())
        try await prodQueue.open()
        #expect(await prodQueue.items.isEmpty)
        #expect(!exists(legacy))
        #expect(children(parent).filter { $0.hasPrefix("legacy-") }.count == 1)

        // 같은 서버의 빌드면 표시가 그대로라 순서가 바뀌어도 이어 올린다.
        let sameRoot = root.appending(path: "same", directoryHint: .isDirectory)
        let sameLegacy = sameRoot.appending(path: "UploadQueue", directoryHint: .isDirectory)
        _ = try await preparedQueue(at: sameLegacy, ["b1"])
        let sameCache = sameRoot.appending(path: "LibraryCache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sameCache, withIntermediateDirectories: true)
        try Data(staging.absoluteString.utf8).write(to: sameCache.appending(path: "server"))
        LibraryCache.claim(sameCache, for: staging)
        let same = try UploadQueue.directory(for: staging, in: sameRoot, lastServer: LibraryCache.legacyQueueServer(sameCache))
        let sameQueue = UploadQueue(directory: same, library: MockPhotoLibrary([]), server: FakeUploadServer())
        try await sameQueue.open()
        #expect(await sameQueue.items.map(\.id) == ["b1"])
    }

    @Test("주소의 스킴과 호스트 대소문자, 끝의 /만 다르면 같은 큐이고, 포트나 경로가 다르면 다른 큐여야 한다")
    func serverNameIsNormalized() throws {
        let base = try UploadQueue.directory(for: prod, in: root, lastServer: nil)
        for same in ["HTTPS://Chaenpics-API-Prod.example.workers.dev/", "https://chaenpics-api-prod.example.workers.dev//"] {
            #expect(try UploadQueue.directory(for: URL(string: same)!, in: root, lastServer: nil) == base, "\(same)")
        }
        for other in [
            "http://chaenpics-api-prod.example.workers.dev", "https://chaenpics-api-prod.example.workers.dev:8443",
            "https://chaenpics-api-prod.example.workers.dev/v2", "https://chaenpics-api-staging.example.workers.dev",
        ] {
            #expect(try UploadQueue.directory(for: URL(string: other)!, in: root, lastServer: nil) != base, "\(other)")
        }
        #expect(UploadQueue.serverName("https://Example.workers.dev/Path/") == "https://example.workers.dev/Path", "경로의 대소문자는 그대로")
    }

    @Test("옛 빌드가 적은 캐시 표시만 옛 큐의 주인으로 읽고, 큐를 가른 빌드가 고쳐 쓴 표시는 읽지 않아야 한다")
    func legacyQueueServerIsOldMarkerOnly() throws {
        let cache = root.appending(path: "LibraryCache", directoryHint: .isDirectory)
        #expect(LibraryCache.legacyQueueServer(cache) == nil)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data(staging.absoluteString.utf8).write(to: cache.appending(path: "server"))
        #expect(LibraryCache.legacyQueueServer(cache) == staging.absoluteString)
        LibraryCache.claim(cache, for: staging)
        #expect(LibraryCache.legacyQueueServer(cache) == staging.absoluteString, "같은 서버면 표시를 고쳐 쓰지 않는다")
        LibraryCache.claim(cache, for: prod)
        #expect(LibraryCache.legacyQueueServer(cache) == nil)
    }
}
