import CryptoKit
import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 파일 캐시 정책(docs/CACHING.md 7절). 가장 먼저 지킬 것은 둘이다.
/// 다른 사진의 그림이나 편집 전의 그림이 보이지 않는다. 캐시 정리는 이 캐시 밖의 파일(올리기를 기다리는 사본, "기기에 보관" 원본)을 지우지 않는다.
@Suite(.timeLimit(.minutes(1)))
struct FileCachePolicyTests {
    /// 한 색으로 칠한 가로 8, 세로 4 JPEG.
    private static func jpeg(_ color: UIColor) -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).jpegData(withCompressionQuality: 0.9) { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
    }

    /// 서버가 주는 그림의 색. 테스트가 바꾼다.
    private final class Paint: @unchecked Sendable {
        private let lock = NSLock()
        private var current = UIColor.red
        var color: UIColor {
            get { lock.withLock { current } }
            set { lock.withLock { current = newValue } }
        }
    }

    /// 사진의 원본 해시. 같은 id에 다른 사진이 오는 경우를 흉내 내려고 바꾼다.
    private final class Hashes: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Photo.ID: String] = [:]
        subscript(id: Photo.ID) -> String? {
            get { lock.withLock { values[id] } }
            set { lock.withLock { values[id] = newValue } }
        }
    }

    private static func server(_ paint: Paint) -> String {
        FakeServer.start { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .file(200, contentType: "image/jpeg", Self.jpeg(paint.color))
                : .redirect(to: URL(string: "http://r2.\(request.url!.host()!)/bucket\(request.url!.path())")!)
        }
    }

    private static func files() -> PhotoFileCache {
        let root = URL.temporaryDirectory.appending(path: "FileCachePolicy-\(UUID().uuidString)", directoryHint: .isDirectory)
        return PhotoFileCache(kept: root.appending(path: "kept"), purgeable: root.appending(path: "purgeable"))
    }

    private static func requests(_ host: String, _ suffix: String) -> Int {
        FakeServer.requests(host).filter { !$0.url!.host()!.hasPrefix("r2.") && $0.url!.path().hasSuffix(suffix) }.count
    }

    /// 왼쪽 위 픽셀이 빨간지.
    private static func isRed(_ image: UIImage) -> Bool {
        guard let cgImage = image.cgImage else { return false }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        context?.draw(cgImage, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0] > 200 && pixel[2] < 80
    }

    private static func idName(_ id: Photo.ID) -> String {
        SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 다른 사진의 그림이 보이지 않는다

    /// 로컬 서버를 다시 채우면 같은 id에 다른 사진이 온다. 해시가 바뀌면 옛 그림(파일과 메모리 모두)을 쓰지 않고 새로 받는다.
    @Test(arguments: [ThumbnailSize.small, .large])
    func sameIdWithNewContentIsFetchedAgain(_ size: ThumbnailSize) async throws {
        let paint = Paint()
        let host = Self.server(paint)
        let hashes = Hashes()
        hashes["photo-01"] = "aaaa"
        let repository = makeRepository(host: host, files: Self.files(), contentHash: { hashes[$0] })

        let first = try await repository.thumbnail(for: "photo-01", size: size)
        let again = try await repository.thumbnail(for: "photo-01", size: size)
        #expect(Self.isRed(first) && Self.isRed(again))
        #expect(Self.requests(host, "/\(size.file.rawValue)") == 1)

        paint.color = .blue
        hashes["photo-01"] = "bbbb"
        let changed = try await repository.thumbnail(for: "photo-01", size: size)
        #expect(!Self.isRed(changed))
        #expect(Self.requests(host, "/\(size.file.rawValue)") == 2)
    }

    /// 두 사진이 같은 칸 자리에서 번갈아 읽혀도 서로의 그림을 꺼내지 않는다. 메모리 캐시의 키가 사진마다 다르다.
    @Test func differentPhotosNeverShareAPicture() async throws {
        let paint = Paint()
        let host = Self.server(paint)
        let repository = makeRepository(host: host, files: Self.files())

        let red = try await repository.thumbnail(for: "photo-01", size: .small)
        paint.color = .blue
        let blue = try await repository.thumbnail(for: "photo-02", size: .small)

        let redAgain = try await repository.thumbnail(for: "photo-01", size: .small)
        let blueAgain = try await repository.thumbnail(for: "photo-02", size: .small)
        #expect(Self.isRed(red) && !Self.isRed(blue))
        #expect(Self.isRed(redAgain) && !Self.isRed(blueAgain))
    }

    /// 받아 둔 목록에서 해시를 찾는다. 파일 이름에 그 사진의 sha256이 들어간다. 목록에 없는 사진은 폰에 남기지 않는다.
    @Test func hashComesFromTheReceivedListAndUnknownPhotosAreNotSaved() async throws {
        let seed = try SeedServer()
        let host = FakeServer.start { request in
            if request.url!.host()!.hasPrefix("r2.") { return .file(200, contentType: "image/jpeg", Self.jpeg(.red)) }
            if request.url!.path().contains("/thumb_") {
                return .redirect(to: URL(string: "http://r2.\(request.url!.host()!)/bucket\(request.url!.path())")!)
            }
            return seed.reply(request, revision: "r1")
        }
        let files = Self.files()
        let repository = makeRepository(host: host, files: files, contentHash: nil)

        #expect(await repository.contentHash(of: "photo-01") == nil, "목록을 받기 전")
        _ = try await repository.thumbnail(for: "never-listed", size: .small)
        let folder = files.kept.appending(path: "thumb_sm")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []).isEmpty)

        let photo = try #require(try await repository.allPhotos().first)
        #expect(await repository.contentHash(of: photo.id) == photo.sha256)
        let trashed = try #require(seed.trashed.first?.photo)
        #expect(await repository.contentHash(of: trashed.id) == trashed.sha256, "휴지통의 사진도 찾는다")

        _ = try await repository.thumbnail(for: photo.id, size: .small)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names == [PhotoFileCache.fileName(of: photo.id, sha256: photo.sha256)])
    }

    // MARK: 편집 전의 그림이 남지 않는다

    /// 원본 그림을 메모리에 둔 뒤 편집하면 편집한 그림을 준다. 편집을 바꾸거나 원래대로 해도 앞의 그림을 꺼내지 않는다.
    @Test(arguments: [ThumbnailSize.small, .large])
    func editChangesAreNeverHiddenByTheCache(_ size: ThumbnailSize) async throws {
        let host = Self.server(Paint())
        let repository = makeRepository(host: host, files: Self.files())
        let turned = #"{"v":1,"turns":1}"#
        let cropped = #"{"v":1,"crop":{"x":0,"y":0,"w":0.5,"h":1}}"#

        var sizes: [CGSize] = []
        for edit in [nil, turned, cropped, turned, nil] {
            sizes.append(try await repository.editedThumbnail(for: "photo-01", editJson: edit, size: size).size)
        }
        // 분석이 읽는 원본 썸네일은 편집과 상관없이 원본이다.
        sizes.append(try await repository.thumbnail(for: "photo-01", size: size).size)
        // 서버가 주는 그림은 가로가 세로의 두 배다. 돌리면 세로가 길고, 왼쪽 반을 자르면 정사각형이다.
        let shapes = sizes.map { $0.width > $0.height ? "wide" : $0.width < $0.height ? "tall" : "square" }
        #expect(shapes == ["wide", "tall", "square", "tall", "wide", "wide"])
        #expect(Self.requests(host, "/\(size.file.rawValue)") == 1)
    }

    // MARK: 이미 받아 둔 파일은 다시 받지 않는다

    /// 해시를 넣기 전의 이름(`{사진 id의 해시}`)으로 받아 둔 썸네일은 새 이름으로 옮겨 쓴다. 서버에 묻지 않는다.
    @Test(arguments: [PhotoFileCache.File.thumbSm, .thumbLg])
    func filesSavedUnderTheOldNameAreMovedNotFetched(_ file: PhotoFileCache.File) async throws {
        let host = Self.server(Paint())
        let files = Self.files()
        try files.prepare(file)
        let folder = (file == .thumbSm ? files.kept : files.purgeable).appending(path: file.rawValue)
        let legacy = folder.appending(path: Self.idName("photo-01"))
        try Self.jpeg(.red).write(to: legacy)
        let repository = makeRepository(host: host, files: files)

        let image = try await repository.thumbnail(for: "photo-01", size: file == .thumbSm ? .small : .large)

        #expect(Self.isRed(image))
        #expect(FakeServer.requests(host).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
        let moved = files.url(of: "photo-01", sha256: testContentHash("photo-01"), file)
        #expect(FileManager.default.fileExists(atPath: moved.path(percentEncoded: false)))
    }

    /// 해시를 넣기 전에 그려 둔 편집 썸네일도 다시 그리지 않고 옮긴다. 목록으로 정리해도 지금 편집에 맞으면 남는다.
    @Test func editedFilesSavedUnderTheOldNameSurviveCleanupAndAreMoved() async throws {
        let files = Self.files()
        let turned = #"{"v":1,"turns":1}"#
        let photo = try #require(try MockLibrary.load().photos.first { $0.id == "photo-01" })
        let folder = files.kept.appending(path: "edited_thumb_sm")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = folder.appending(path: PhotoFileCache.editedFileName(of: photo.id, editJson: turned))
        try Self.jpeg(.red).write(to: legacy)
        var edited = photo
        edited.editJson = turned

        files.removeEdited(keeping: [edited])
        #expect(FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))

        let url = try #require(files.existingEdited(photo.id, sha256: photo.sha256, editJson: turned, .thumbSm))
        #expect(url == files.url(ofEdited: photo.id, sha256: photo.sha256, editJson: turned, .thumbSm))
        #expect(!FileManager.default.fileExists(atPath: legacy.path(percentEncoded: false)))
    }

    /// 목록에서 빠진 사진의 작은 썸네일만 지운다. 옛 이름과 새 이름 모두 사진 id로 가린다.
    @Test func cleanupByListKeepsListedPhotosUnderBothNames() throws {
        let files = Self.files()
        try files.prepare(.thumbSm)
        let folder = files.kept.appending(path: "thumb_sm")
        let legacyKept = folder.appending(path: Self.idName("photo-01"))
        let newKept = files.url(of: "photo-02", sha256: "cc", .thumbSm)
        let legacyGone = folder.appending(path: Self.idName("gone-1"))
        let newGone = files.url(of: "gone-2", sha256: "dd", .thumbSm)
        for url in [legacyKept, newKept, legacyGone, newGone] { try Data("x".utf8).write(to: url) }

        files.removeAll(except: ["photo-01", "photo-02"])

        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        #expect(exists(legacyKept) && exists(newKept))
        #expect(!exists(legacyGone) && !exists(newGone))
    }

    /// 지우기는 목록을 받은 뒤 actor 밖에서 돈다. 그사이 받은 파일은 목록에 없는 사진이어도 남긴다.
    @Test func cleanupKeepsFilesSavedAfterItStarted() throws {
        let files = Self.files()
        try files.prepare(.thumbSm)
        try files.saveEdited(Data("x".utf8), of: "gone", sha256: "dd", editJson: "{}", .thumbLg)
        try files.saveEdited(Data("x".utf8), of: "arrived", sha256: "ee", editJson: "{}", .thumbLg)
        let old = [files.url(of: "gone", sha256: "dd", .thumbSm), files.url(ofEdited: "gone", sha256: "dd", editJson: "{}", .thumbLg)]
        let fresh = [files.url(of: "arrived", sha256: "ee", .thumbSm), files.url(ofEdited: "arrived", sha256: "ee", editJson: "{}", .thumbLg)]
        let started = Date.now
        for url in old + fresh { try Data("x".utf8).write(to: url) }
        for (urls, date) in [(old, started.addingTimeInterval(-60)), (fresh, started.addingTimeInterval(1))] {
            for url in urls { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path(percentEncoded: false)) }
        }

        files.removeAll(except: [], savedBefore: started)
        files.removeEdited(keeping: [], savedBefore: started)

        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        #expect(!old.contains(where: exists))
        #expect(fresh.allSatisfy(exists))
    }

    /// 전체 받기는 정리를 기다리지 않고, 정리는 그 뒤에 목록에 없는 사진의 파일만 지운다.
    @Test func syncCleansUpAfterReturning() async throws {
        let server = try WriteServer()
        let host = FakeServer.start(server.handle)
        let files = Self.files()
        try files.prepare(.thumbSm)
        let listed = try #require(server.photos.first)
        let keep = files.url(of: listed.id, sha256: listed.sha256, .thumbSm)
        let stray = files.url(of: "gone", sha256: "dd", .thumbSm)
        for url in [keep, stray] {
            try Data("x".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-60)], ofItemAtPath: url.path(percentEncoded: false))
        }
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "FileCachePolicy-\(UUID().uuidString)", directoryHint: .isDirectory))
        let library = HTTPLibrarySync(client: makeClient(host: host), cache: cache, files: files, outsideWrites: { 0 })

        _ = try await library.refresh()

        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        for _ in 0..<200 where exists(stray) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!exists(stray) && exists(keep))
    }

    /// 빠르게 지나가 이미 취소된 미리 받기는 요청을 보내지 않는다.
    @Test func cancelledPrefetchSendsNoRequest() async throws {
        let host = Self.server(Paint())
        let repository = makeRepository(host: host, files: Self.files())
        let prefetch = Task {
            while !Task.isCancelled { await Task.yield() }
            await repository.prefetchThumbnail(for: "photo-01", size: .small)
        }
        prefetch.cancel()
        await prefetch.value
        try await Task.sleep(for: .milliseconds(100))
        #expect(Self.requests(host, "/thumb_sm") == 0)
    }

    // MARK: 확대한 원본

    /// 같은 사진을 다시 확대하면 원본을 다시 받지 않는다.
    @Test func zoomingTheSamePhotoAgainDoesNotFetchTheOriginal() async throws {
        let host = Self.server(Paint())
        let files = Self.files()
        let repository = makeRepository(host: host, files: files)
        let photo = try #require(try MockLibrary.load().photos.first { $0.id == "photo-01" })

        for _ in 0..<3 {
            let image = try await repository.viewOriginal(of: photo) { UIImage(contentsOfFile: $0.path(percentEncoded: false)) }
            #expect(image != nil)
        }

        #expect(Self.requests(host, "/original") == 1)
    }

    /// 원본은 최근 본 `count`장, `limit` 바이트까지 남긴다. 오래 안 본 것부터 지우고, 지금 보는 원본은 남긴다.
    @Test func originalsKeepTheMostRecentlySeen() throws {
        let files = Self.files()
        try files.prepare(.original)
        let urls = (0..<5).map { files.url(of: "photo-\($0)", sha256: "e\($0)", .original) }
        for (index, url) in urls.enumerated() {
            try Data(count: 100).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))], ofItemAtPath: url.path(percentEncoded: false)
            )
        }
        // 가장 먼저 본 원본을 다시 본다.
        #expect(files.existing("photo-0", sha256: "e0", .original) != nil)

        files.trimOriginals(keeping: urls[1], limit: 10_000, count: 3)

        let left = urls.map { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
        #expect(left == [true, true, false, false, true])
    }

    // MARK: 캐시 밖의 파일은 지우지 않는다

    /// 올리기를 기다리는 사본과 "기기에 보관" 원본은 같은 앱 폴더에 있어도 캐시 정리가 지우지 않는다.
    /// 한도를 0으로 둬서 정리가 지울 수 있는 것을 모두 지우게 한다.
    @Test func cleanupNeverTouchesUploadsOrPinnedOriginals() throws {
        let root = URL.temporaryDirectory.appending(path: "FileCacheApp-\(UUID().uuidString)", directoryHint: .isDirectory)
        let support = root.appending(path: "Application Support")
        let caches = root.appending(path: "Caches")
        let files = PhotoFileCache(
            kept: support.appending(path: "LibraryCache/PhotoFiles"), purgeable: caches.appending(path: "PhotoFiles")
        )
        let outside = [
            support.appending(path: "UploadQueues/server/item-1/original.heic"),
            support.appending(path: "UploadQueues/server/item-1/thumb_sm.jpg"),
            support.appending(path: "OfflineOriginals/\(Self.idName("photo-01"))"),
            support.appending(path: "LibraryCache/library.sqlite"),
            support.appending(path: "LibraryCache/PhotoFiles/\(Self.idName("photo-01"))"),
            caches.appending(path: "PhotoFiles/\(Self.idName("photo-01"))"),
            caches.appending(path: "Other/\(Self.idName("photo-01"))"),
        ]
        for url in outside {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 1_000).write(to: url)
        }
        for file in [PhotoFileCache.File.thumbSm, .thumbLg, .original] {
            try files.prepare(file)
            try Data(count: 1_000).write(to: files.url(of: "photo-01", sha256: "aa", file))
        }
        try files.saveEdited(Data(count: 1_000), of: "photo-01", sha256: "aa", editJson: "{}", .thumbLg)

        files.removeAll(except: [])
        files.removeEdited(keeping: [])
        files.trimLarge(to: 0)
        files.trimOriginals(limit: 0, count: 0)

        for url in outside {
            #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)), "\(url.path()) 지워짐")
        }
        for file in [PhotoFileCache.File.thumbSm, .thumbLg, .original] {
            #expect(!FileManager.default.fileExists(atPath: files.url(of: "photo-01", sha256: "aa", file).path(percentEncoded: false)))
        }
    }

    /// 앱의 실제 자리도 겹치지 않는다. 올리기 큐는 Application Support의 `UploadQueues`다(`UploadQueue.standardDirectory`).
    @Test func standardFoldersDoNotContainUploadQueues() {
        let uploads = URL.applicationSupportDirectory.appending(path: "UploadQueues").path()
        for folder in [PhotoFileCache.standard.kept, PhotoFileCache.standard.purgeable] {
            #expect(!uploads.hasPrefix(folder.path()) && !folder.path().hasPrefix(uploads))
        }
        #expect(PhotoFileCache.standard.purgeable.path().hasPrefix(URL.cachesDirectory.path()))
    }

    /// 지금 지우는 때(다른 서버의 캐시를 이어받을 때)와 똑같이 확대한 원본도 지운다. 원본은 `purgeable` 안에 있다.
    @Test func switchingServersClearsZoomedOriginalsToo() throws {
        let root = URL.temporaryDirectory.appending(path: "FileCacheClaim-\(UUID().uuidString)", directoryHint: .isDirectory)
        let files = PhotoFileCache(kept: root.appending(path: "kept"), purgeable: root.appending(path: "purgeable"))
        let library = root.appending(path: "library")
        LibraryCache.claim(library, for: URL(string: "http://one.test")!, clearing: [files.kept, files.purgeable])
        try files.prepare(.original)
        let original = files.url(of: "photo-01", sha256: "aa", .original)
        try Data("x".utf8).write(to: original)

        LibraryCache.claim(library, for: URL(string: "http://one.test")!, clearing: [files.kept, files.purgeable])
        #expect(FileManager.default.fileExists(atPath: original.path(percentEncoded: false)))
        LibraryCache.claim(library, for: URL(string: "http://two.test")!, clearing: [files.kept, files.purgeable])
        #expect(!FileManager.default.fileExists(atPath: original.path(percentEncoded: false)))
    }
}

/// 같은 파일을 함께 받기와 미리 받기 취소.
@Suite(.timeLimit(.minutes(1)))
struct SharedDownloadTests {
    private final class Gate: @unchecked Sendable {
        let runs = HitCount()
        let finished = HitCount()
        let cancelled = HitCount()
    }

    private func work(_ gate: Gate, for duration: Duration) -> @Sendable () async throws -> Void {
        {
            gate.runs.add()
            do {
                try await Task.sleep(for: duration)
                gate.finished.add()
            } catch {
                gate.cancelled.add()
                throw error
            }
        }
    }

    @Test func concurrentReadersShareOneDownload() async throws {
        let downloads = SharedDownloads()
        let gate = Gate()
        let url = URL(filePath: "/tmp/shared-\(UUID().uuidString)")
        async let first: Void = downloads.run(url, work(gate, for: .milliseconds(100)))
        async let second: Void = downloads.run(url, work(gate, for: .milliseconds(100)))
        _ = try await (first, second)
        #expect(gate.runs.value == 1 && gate.finished.value == 1)
    }

    /// 미리 받기를 취소해도 같은 파일을 기다리는 칸이 있으면 받기는 이어진다. 모두 취소하면 받기도 멈춘다.
    @Test func cancellingOneReaderKeepsTheDownloadForTheOthers() async throws {
        let downloads = SharedDownloads()
        let gate = Gate()
        let url = URL(filePath: "/tmp/shared-\(UUID().uuidString)")
        let prefetch = Task { try await downloads.run(url, work(gate, for: .milliseconds(200))) }
        try await Task.sleep(for: .milliseconds(20))
        let cell = Task { try await downloads.run(url, work(gate, for: .milliseconds(200))) }
        try await Task.sleep(for: .milliseconds(20))
        prefetch.cancel()
        try await cell.value
        #expect(gate.runs.value == 1 && gate.finished.value == 1 && gate.cancelled.value == 0)

        let other = URL(filePath: "/tmp/shared-\(UUID().uuidString)")
        let alone = Task { try await downloads.run(other, work(gate, for: .seconds(5))) }
        try await Task.sleep(for: .milliseconds(20))
        alone.cancel()
        _ = await alone.result
        for _ in 0..<100 where gate.cancelled.value == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(gate.cancelled.value == 1)
        #expect(await downloads.count == 0)
    }

    /// 이미 취소된 쪽은 새 받기를 열지 않는다. 열면 떠나기 전에 요청이 나간다.
    @Test func cancelledReaderDoesNotStartADownload() async throws {
        let downloads = SharedDownloads()
        let gate = Gate()
        let reader = Task {
            while !Task.isCancelled { await Task.yield() }
            try await downloads.run(URL(filePath: "/tmp/shared-\(UUID().uuidString)"), work(gate, for: .milliseconds(100)))
        }
        reader.cancel()
        _ = await reader.result
        try await Task.sleep(for: .milliseconds(50))
        #expect(gate.runs.value == 0)
        #expect(await downloads.count == 0)
    }
}

/// 사진 화면은 앞뒤 두 장을 미리 받고, 넘겨서 벗어난 사진의 미리 받기는 취소한다.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct LargeThumbnailPrefetchTests {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var started: [Photo.ID] = []
        private var cancelled: [Photo.ID] = []
        func start(_ id: Photo.ID) { lock.withLock { started.append(id) } }
        func cancel(_ id: Photo.ID) { lock.withLock { cancelled.append(id) } }
        var starts: [Photo.ID] { lock.withLock { started } }
        var cancels: [Photo.ID] { lock.withLock { cancelled } }
    }

    /// 한 장 넘기면 두 장 앞이던 사진(p5)은 바로 옆이 되어 그대로 받고, 뒤로 멀어진 사진(p1)만 취소한다.
    @Test func prefetchesTwoAheadAndCancelsWhatFallsBehind() async throws {
        let calls = Calls()
        let ids = (0..<8).map { "p\($0)" }
        let thumbnails = LargeThumbnails { _, _ in UIImage() } prefetch: { id in
            calls.start(id)
            do { try await Task.sleep(for: .seconds(5)) } catch { calls.cancel(id) }
        }

        thumbnails.show("p3", in: ids)
        #expect(thumbnails.prefetching == ["p1", "p5"])
        thumbnails.show("p4", in: ids)
        #expect(thumbnails.prefetching == ["p2", "p5", "p6"])
        for _ in 0..<100 where calls.cancels.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(calls.cancels == ["p1"])
        thumbnails.releaseAll()
        #expect(thumbnails.prefetching.isEmpty)
    }
}

/// 그리드의 미리 받기는 범위를 벗어난 칸을 취소한다.
@MainActor @Suite(.timeLimit(.minutes(1)))
struct ThumbnailPrefetchTests {
    private actor Recorder {
        var started: [Photo.ID] = []
        var cancelled: [Photo.ID] = []
        func prefetch(_ id: Photo.ID) async {
            started.append(id)
            do { try await Task.sleep(for: .seconds(5)) } catch { cancelled.append(id) }
        }
    }

    /// 한꺼번에 네 장까지만 받고, 하나가 끝나면 다음 가까운 사진을 받는다. 보이는 칸의 받기가 뒤로 밀리지 않게 한다.
    private actor Order {
        var ids: [Photo.ID] = []
        func add(_ id: Photo.ID) { ids.append(id) }
    }

    @Test func prefetchesNearestFirstAFewAtATime() async throws {
        let recorder = Recorder()
        let prefetch = ThumbnailPrefetch()
        let ids = (0..<10).map { "n\($0)" }

        prefetch.update(ids) { await recorder.prefetch($0) }
        #expect(prefetch.prefetching == Set(ids.prefix(ThumbnailPrefetch.concurrency)))

        prefetch.update(Array(ids.dropFirst(2))) { _ in }
        #expect(prefetch.prefetching == ["n2", "n3", "n4", "n5"])
        prefetch.cancelAll()

        // 끝나는 대로 다음 것을 받아 범위를 다 받는다.
        let order = Order()
        let quick = ThumbnailPrefetch()
        quick.update(ids) { await order.add($0) }
        for _ in 0..<200 where await order.ids.count < ids.count || !quick.prefetching.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(Set(await order.ids) == Set(ids))
        #expect(quick.prefetching.isEmpty)
    }

    @Test func cancelsPrefetchesThatLeaveTheWindow() async throws {
        let recorder = Recorder()
        let prefetch = ThumbnailPrefetch()

        prefetch.update(["a", "b", "c"]) { await recorder.prefetch($0) }
        #expect(prefetch.prefetching == ["a", "b", "c"])
        prefetch.update(["c", "d"]) { await recorder.prefetch($0) }
        #expect(prefetch.prefetching == ["c", "d"])
        for _ in 0..<100 {
            if await recorder.cancelled.count >= 2 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Set(await recorder.cancelled) == ["a", "b"])
        prefetch.cancelAll()
        #expect(prefetch.prefetching.isEmpty)
    }

    /// 보이는 영역 위아래 한 화면에 걸치는 칸만 고른다.
    @Test func windowIsOneScreenAboveAndBelow() throws {
        let photo = try #require(try MockLibrary.load().photos.first { $0.bundleId == nil })
        let photos = try (0..<300).map { try photo.changing(id: "w\($0)", [:]) }
        let sections = [PhotoGridSection(id: "all", cells: PhotoGridCell.cells(photos))]
        let tops = SectionTops(sections: sections, gridWidth: 300, columns: 3, headerHeights: HeaderHeights())
        let row = tops.cellSize.height + Theme.Spacing.photoGrid
        // 열 줄이 보이고, 스무 줄 아래까지 내렸다.
        let viewport = VisibleSections.Viewport(gridTop: -20 * row, height: 10 * row)

        let ids = ThumbnailPrefetch.photoIds(around: viewport, in: sections, tops: tops)

        let rows = ids.compactMap { Int($0.dropFirst()) }.map { $0 / 3 }
        let first = try #require(rows.min()), last = try #require(rows.max())
        #expect((9...10).contains(first) && (39...40).contains(last))
        // 보이는 줄(20~29)은 칸이 직접 받으므로 빼고, 보이는 영역에 붙은 줄부터 둔다.
        #expect(!rows.contains { (21...28).contains($0) })
        #expect(rows.prefix(12).allSatisfy { (17...32).contains($0) })
        #expect(rows.suffix(3).allSatisfy { (last - 3...last).contains($0) })
    }
}
