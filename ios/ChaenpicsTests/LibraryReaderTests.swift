import CryptoKit
import Foundation
import Photos
import Testing
@testable import Chaenpics

/// 가짜 사진 앱으로 원본 꺼내기, 해시, 중복 건너뛰기를 본다. 바이트는 여기서 만들고 실제 사진은 쓰지 않는다.
@Suite(.timeLimit(.minutes(1)))
struct LibraryReaderTests {
    private let directory = URL.temporaryDirectory.appending(path: "import-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 00:00:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_552_000)

    private var leftovers: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? [] }

    private func reader(_ library: MockPhotoLibrary) -> LibraryReader {
        LibraryReader(source: library, directory: directory)
    }

    private func bytes(_ seed: UInt8, count: Int = 64) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ Int(seed)) })
    }

    private func photo(_ id: String, _ data: Data, at takenAt: Date? = nil, name: String = "IMG_0001.HEIC") -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: asset(id, .photo, at: takenAt),
            files: [(LibraryResource(role: .original, fileName: name, uti: "public.heic"), data)]
        )
    }

    private func asset(_ id: String, _ kind: Photo.Kind, at takenAt: Date? = nil) -> LibraryAsset {
        LibraryAsset(id: id, kind: kind, takenAt: takenAt ?? day, width: 4032, height: 3024, duration: nil)
    }

    private func readAll(_ ids: [String], from library: MockPhotoLibrary, known: KnownOriginals = KnownOriginals()) async throws -> [LibraryRead] {
        var known = known
        var results: [LibraryRead] = []
        for asset in try await library.assets(ids: ids) {
            results.append(try await reader(library).read(asset, known: &known))
        }
        return results
    }

    private func read(_ result: LibraryRead) throws -> ReadAsset {
        guard case let .read(read) = result else { throw ReadResultError(result: "\(result)") }
        return read
    }

    private struct ReadResultError: Error { let result: String }

    // MARK: 해시

    @Test("1MB씩 나눠 읽은 해시는 한 번에 계산한 해시와 같아야 한다", arguments: [0, 1, FileDigest.chunkSize, FileDigest.chunkSize * 3 + 5])
    func streamingHash(count: Int) throws {
        let data = bytes(7, count: count)
        let url = URL.temporaryDirectory.appending(path: "digest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        #expect(try FileDigest.sha256(of: url) == data.sha256)
    }

    @Test("꺼낸 원본은 사진 앱의 바이트와 같고, 해시와 크기와 원래 이름이 남아야 한다")
    func readsOriginal() async throws {
        let data = bytes(1, count: 2_000)
        let library = MockPhotoLibrary([photo("asset-1", data, name: "IMG_4021.HEIC")])
        let result = try read(try #require(try await readAll(["asset-1"], from: library).first))

        #expect(result.asset.id == "asset-1")
        #expect(result.original.sha256 == data.sha256)
        #expect(result.original.md5 == Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined())
        #expect(result.original.bytes == 2_000)
        #expect(result.original.fileName == "IMG_4021.HEIC")
        #expect(try Data(contentsOf: result.original.url) == data)
    }

    // MARK: 라이브 포토, RAW, 동영상

    @Test("라이브 포토는 사진과 짧은 영상을 모두 꺼내고, 사진이 원본이어야 한다")
    func livePhoto() async throws {
        let still = bytes(2), motion = bytes(3, count: 300)
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("live", .live), files: [
            (LibraryResource(role: .pairedVideo, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie"), motion),
            (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic"), still),
        ])])
        let result = try read(try #require(try await readAll(["live"], from: library).first))

        #expect(result.files.map(\.role) == [.original, .pairedVideo])
        #expect(result.files.map(\.sha256) == [still.sha256, motion.sha256])
        #expect(try Data(contentsOf: result.files[1].url) == motion)
        #expect(Set(result.files.map(\.url)).count == 2)
    }

    @Test("RAW와 JPEG를 같이 찍은 사진은 두 파일을 모두 꺼내고, 같은 이름이어도 서로 덮어쓰지 않아야 한다")
    func rawPair() async throws {
        let jpeg = bytes(4), raw = bytes(5, count: 500)
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("raw", .photo), files: [
            (LibraryResource(role: .original, fileName: "IMG_2.JPG", uti: "public.jpeg"), jpeg),
            (LibraryResource(role: .alternate, fileName: "IMG_2.JPG", uti: "com.adobe.raw-image"), raw),
        ])])
        let result = try read(try #require(try await readAll(["raw"], from: library).first))

        #expect(result.files.map(\.role) == [.original])
        #expect(try Data(contentsOf: result.files[0].url) == jpeg)
        let rawFile = try #require(result.raw)
        #expect(try Data(contentsOf: rawFile.url) == raw)
        #expect(rawFile.url != result.files[0].url)
    }

    @Test("사진 앱이 RAW를 원본으로 두어도 JPEG를 먼저 읽고, 중복도 JPEG 해시로 가려야 한다")
    func rawAsOriginalReadsJPEGFirst() async throws {
        let jpeg = bytes(4), raw = bytes(5, count: 500)
        let item = MockPhotoLibrary.Item(asset: asset("raw", .photo), files: [
            (LibraryResource(role: .original, fileName: "IMG_2.DNG", uti: "com.adobe.raw-image"), raw),
            (LibraryResource(role: .alternate, fileName: "IMG_2.JPG", uti: "public.jpeg"), jpeg),
        ])
        let result = try read(try #require(try await readAll(["raw"], from: MockPhotoLibrary([item])).first))
        #expect(result.original.sha256 == jpeg.sha256)
        #expect(result.raw?.sha256 == raw.sha256)

        let duplicates = try await readAll(["raw"], from: MockPhotoLibrary([item]), known: KnownOriginals(hashes: [jpeg.sha256]))
        guard case let .duplicate(duplicate) = duplicates[0] else { Issue.record("건너뛰지 않음"); return }
        #expect(duplicate.unreadCompanions.map(\.fileName) == ["IMG_2.DNG"], "꺼내지 않은 RAW는 서버에 있는지 모른다")
    }

    // MARK: 중복 건너뛰기

    @Test("이미 가져온 사진 앱 id는 파일을 꺼내지 않고 건너뛰어야 한다")
    func skipsKnownAsset() async throws {
        let library = MockPhotoLibrary([photo("asset-1", bytes(1)), photo("asset-2", bytes(2))])
        let results = try await readAll(["asset-1", "asset-2"], from: library, known: KnownOriginals(assetIds: ["asset-1"]))

        guard case .alreadyImported = results[0] else { Issue.record("건너뛰지 않음: \(results[0])"); return }
        _ = try read(results[1])
        #expect(await library.writes.map(\.id) == ["asset-2"])
    }

    @Test("사진 앱 id가 처음이어도 원본 바이트가 이미 있으면 건너뛰고, 꺼낸 파일과 라이브 영상은 남기지 않아야 한다")
    func skipsKnownHash() async throws {
        let data = bytes(1)
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("copy", .live), files: [
            (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic"), data),
            (LibraryResource(role: .pairedVideo, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie"), bytes(9)),
        ])])
        // 서버에 대문자로 적혀 있어도 같은 해시다.
        let results = try await readAll(["copy"], from: library, known: KnownOriginals(hashes: [data.sha256.uppercased()]))

        guard case let .duplicate(duplicate) = results[0] else { Issue.record("건너뛰지 않음: \(results[0])"); return }
        #expect(duplicate.sha256 == data.sha256)
        #expect(await library.writes.map(\.role) == [.original])
        #expect(leftovers.isEmpty)
    }

    @Test("원본 해시만 같아 짝 파일을 버렸으면, 버린 파일을 알려서 다 보관된 사진으로 보지 않게 해야 한다")
    func duplicateReportsUnreadCompanions() async throws {
        let still = bytes(1), raw = bytes(2)
        let motion = LibraryResource(role: .pairedVideo, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie")
        let alternate = LibraryResource(role: .alternate, fileName: "IMG_2.DNG", uti: "com.adobe.raw-image")
        let library = MockPhotoLibrary([
            MockPhotoLibrary.Item(asset: asset("live", .live), files: [
                (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic"), still), (motion, bytes(9)),
            ]),
            MockPhotoLibrary.Item(asset: asset("raw", .photo), files: [
                (LibraryResource(role: .original, fileName: "IMG_2.JPG", uti: "public.jpeg"), raw), (alternate, bytes(8)),
            ]),
            photo("plain", bytes(3)),
        ])
        let known = KnownOriginals(hashes: [still.sha256, raw.sha256, bytes(3).sha256])
        let duplicates = try await readAll(["live", "raw", "plain"], from: library, known: known).map { result in
            guard case let .duplicate(duplicate) = result else { Issue.record("건너뛰지 않음: \(result)"); return nil as DuplicateOriginal? }
            return duplicate
        }

        #expect(duplicates.map { $0?.unreadCompanions } == [[motion], [alternate], []])
    }

    @Test("한 번에 고른 사진 중 바이트가 같은 것은 처음 것만 읽어야 한다")
    func skipsDuplicateInSameBatch() async throws {
        let data = bytes(1)
        let library = MockPhotoLibrary([photo("first", data), photo("second", data), photo("other", bytes(2))])
        let results = try await readAll(["first", "second", "other"], from: library)

        _ = try read(results[0])
        guard case .duplicate = results[1] else { Issue.record("건너뛰지 않음: \(results[1])"); return }
        _ = try read(results[2])
    }

    @Test("서버의 사진 목록에서 사진 앱 id와 해시를 모두 기억해야 한다")
    func knownFromPhotos() {
        let film = Photo.exported("film", data: bytes(1))
        let known = KnownOriginals(photos: [film])
        #expect(known.contains(hash: bytes(1).sha256))
        #expect(!known.contains(assetId: "film"))
    }

    // MARK: 실패와 취소

    @Test("라이브 영상을 꺼내다 실패하면 먼저 꺼낸 사진 파일도 지우고, 다시 읽을 수 있게 기억하지 않아야 한다")
    func failureCleansUp() async throws {
        let still = bytes(2)
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("live", .live), files: [
            (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic"), still),
            (LibraryResource(role: .pairedVideo, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie"), bytes(3)),
        ])])
        await library.makeUnreadable(.pairedVideo, of: "live")
        var known = KnownOriginals()
        let asset = try #require(try await library.assets(ids: ["live"]).first)

        await #expect(throws: URLError.self) { try await reader(library).read(asset, known: &known) }
        #expect(leftovers.isEmpty)
        #expect(!known.contains(assetId: "live"))
        #expect(!known.contains(hash: still.sha256))
    }

    @Test("원본 파일 없이 고친 버전만 있으면 꺼내지 않고 알려야 한다")
    func missingOriginal() async throws {
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("edited", .photo), files: [
            (LibraryResource(role: .alternate, fileName: "IMG_1.DNG", uti: "com.adobe.raw-image"), bytes(1)),
        ])])
        var known = KnownOriginals()
        let asset = try #require(try await library.assets(ids: ["edited"]).first)

        await #expect(throws: LibraryReadError.missingOriginal("edited")) { try await reader(library).read(asset, known: &known) }
        #expect(await library.writes.isEmpty)
    }

    @Test("원본이 둘이면 하나를 버리지 않고, 꺼내지도 기억하지도 않고 알려야 한다")
    func multipleOriginals() async throws {
        let still = bytes(1)
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("both", .photo), files: [
            (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic"), still),
            (LibraryResource(role: .original, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie"), bytes(2)),
        ])])
        var known = KnownOriginals()
        let asset = try #require(try await library.assets(ids: ["both"]).first)

        await #expect(throws: LibraryReadError.multipleOriginals("both")) { try await reader(library).read(asset, known: &known) }
        #expect(await library.writes.isEmpty)
        #expect(leftovers.isEmpty)
        #expect(!known.contains(assetId: "both"))
        #expect(!known.contains(hash: still.sha256))
    }

    @Test("역할과 원래 이름이 같은 파일이 둘이면 한쪽을 두 번 꺼내지 않고 알려야 한다", arguments: [
        LibraryResource.Role.original, .alternate, .pairedVideo,
    ])
    func sameNamedResources(role: LibraryResource.Role) async throws {
        let original = LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic")
        let twin = LibraryResource(role: role, fileName: "IMG_2.MOV", uti: "com.apple.quicktime-movie")
        var files: [(resource: LibraryResource, data: Data)] = [(twin, bytes(2)), (twin, bytes(3))]
        if role != .original { files.insert((original, bytes(1)), at: 0) }
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: asset("twins", .live), files: files)])
        var known = KnownOriginals()
        let asset = try #require(try await library.assets(ids: ["twins"]).first)

        await #expect(throws: LibraryReadError.sameNamedResources("twins")) { try await reader(library).read(asset, known: &known) }
        #expect(await library.writes.isEmpty)
        #expect(leftovers.isEmpty)
        #expect(!known.contains(assetId: "twins"))
    }

    @Test("목록을 받은 뒤 사진 앱에서 같은 이름의 파일이 생기면, 꺼낼 때 다시 막고 꺼낸 파일을 남기지 않아야 한다")
    func sameNameAppearsAfterListing() async throws {
        let library = MockPhotoLibrary([photo("asset-1", bytes(1), name: "IMG_1.HEIC")])
        let copy = LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic")
        await library.add((copy, bytes(2)), afterListing: "asset-1")

        await #expect(throws: LibraryReadError.sameNamedResources("asset-1")) {
            try await readAll(["asset-1"], from: library)
        }
        #expect(leftovers.isEmpty)
    }

    @Test("취소하면 파일을 꺼내지 않아야 한다")
    func cancelled() async throws {
        let library = MockPhotoLibrary([photo("asset-1", bytes(1))])
        let asset = try #require(try await library.assets(ids: ["asset-1"]).first)
        let task = Task {
            var known = KnownOriginals()
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reader(library).read(asset, known: &known)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await library.writes.isEmpty)
    }

    // MARK: 목록과 권한

    @Test("기간으로 고르면 시작은 넣고 끝은 빼며, 찍은 시각이 없는 사진은 빠지고, 오래된 것부터 와야 한다")
    func period() async throws {
        let next = day.addingTimeInterval(86_400)
        let library = MockPhotoLibrary([
            photo("late", bytes(1), at: next.addingTimeInterval(-1)),
            photo("start", bytes(2), at: day),
            photo("end", bytes(3), at: next),
            photo("before", bytes(4), at: day.addingTimeInterval(-1)),
            MockPhotoLibrary.Item(
                asset: LibraryAsset(id: "undated", kind: .photo, takenAt: nil, width: 1, height: 1, duration: nil), files: []
            ),
        ])
        let assets = try await library.assets(takenIn: DateInterval(start: day, end: next))
        #expect(assets.map(\.id) == ["start", "late"])
    }

    @Test("직접 고른 사진은 고른 순서대로 오고, 그사이 지워진 것은 빠져야 한다")
    func picked() async throws {
        let library = MockPhotoLibrary([photo("a", bytes(1)), photo("b", bytes(2))])
        #expect(try await library.assets(ids: ["b", "gone", "a"]).map(\.id) == ["b", "a"])
    }

    @Test("권한을 받기 전이나 거절했으면 빈 목록이 아니라 접근할 수 없다고 알려야 한다", arguments: [LibraryAccess.notDetermined, .denied])
    func noAccess(state: LibraryAccess) async throws {
        let library = MockPhotoLibrary([photo("a", bytes(1))], access: state)
        await #expect(throws: LibraryReadError.noAccess) { try await library.assets(takenIn: DateInterval(start: day, duration: 86_400)) }
        await #expect(throws: LibraryReadError.noAccess) { try await library.assets(ids: ["a"]) }
    }

    @Test("확인창은 처음에만 답을 바꾸고, 일부만 허용해도 읽을 수 있어야 한다")
    func requestAccess() async {
        let library = MockPhotoLibrary([], access: .notDetermined, answer: .limited)
        #expect(await library.requestAccess() == .limited)
        #expect(await library.access().canRead)
        #expect(!LibraryAccess.denied.canRead)
    }

    // MARK: PhotoKit 규칙

    @Test("사진 앱의 종류를 서버의 kind로 옮기고, 오디오는 가져오지 않아야 한다")
    func photoKitKind() {
        #expect(PhotoKitLibrary.kind(mediaType: .image, subtypes: []) == .photo)
        #expect(PhotoKitLibrary.kind(mediaType: .image, subtypes: [.photoLive, .photoHDR]) == .live)
        #expect(PhotoKitLibrary.kind(mediaType: .image, subtypes: .photoScreenshot) == .screenshot)
        #expect(PhotoKitLibrary.kind(mediaType: .video, subtypes: .videoHighFrameRate) == .video)
        #expect(PhotoKitLibrary.kind(mediaType: .video, subtypes: .videoScreenRecording) == .screenRecording)
        #expect(PhotoKitLibrary.kind(mediaType: .audio, subtypes: []) == nil)
    }

    @Test("찍은 그대로의 파일만 꺼내고, 사진 앱에서 고친 버전과 미리보기는 빼야 한다")
    func photoKitRole() {
        #expect(PhotoKitLibrary.role(of: .photo) == .original)
        #expect(PhotoKitLibrary.role(of: .video) == .original)
        #expect(PhotoKitLibrary.role(of: .alternatePhoto) == .alternate)
        #expect(PhotoKitLibrary.role(of: .pairedVideo) == .pairedVideo)
        for edited in [PHAssetResourceType.fullSizePhoto, .fullSizeVideo, .fullSizePairedVideo, .adjustmentData, .photoProxy, .audio] {
            #expect(PhotoKitLibrary.role(of: edited) == nil)
        }
    }

    @Test("꺼낼 파일은 역할과 원래 이름으로 찾고, 같은 것이 둘이면 어느 쪽도 꺼내지 않아야 한다")
    func photoKitMatch() throws {
        let original = LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.heic")
        func match(_ candidates: [(PHAssetResourceType, String)]) throws -> Int {
            let numbered = Array(candidates.enumerated())
            return try PhotoKitLibrary.match(
                original, in: numbered, of: "a", role: { PhotoKitLibrary.role(of: $0.element.0) }, fileName: { $0.element.1 }
            ).offset
        }

        // 이름이 같아도 역할이 다르거나(라이브 영상), 고친 버전이면 다른 파일이다.
        #expect(try match([(.pairedVideo, "IMG_1.HEIC"), (.fullSizePhoto, "IMG_1.HEIC"), (.photo, "IMG_1.HEIC")]) == 2)
        #expect(throws: LibraryReadError.sameNamedResources("a")) { try match([(.photo, "IMG_1.HEIC"), (.photo, "IMG_1.HEIC")]) }
        #expect(throws: LibraryReadError.missingOriginal("a")) { try match([(.photo, "IMG_2.HEIC")]) }
    }

    @Test("권한 상태를 옮길 때 제한된 접근은 읽을 수 있고, 막힌 기기는 거절과 같아야 한다")
    func photoKitAccess() {
        #expect(PhotoKitLibrary.access(.limited) == .limited)
        #expect(PhotoKitLibrary.access(.restricted) == .denied)
        #expect(PhotoKitLibrary.access(.notDetermined) == .notDetermined)
    }
}
