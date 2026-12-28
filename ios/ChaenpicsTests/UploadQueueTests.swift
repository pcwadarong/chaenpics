import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 서버와 R2를 흉내 낸다. 받은 바이트를 그대로 두고, `POST /photos`는 실제 서버처럼 파일과 원본(라이브 포토는 영상도)의 md5를 확인한다.
actor FakeUploadServer: UploadServer {
    struct Stored: Sendable {
        let id: String
        let folderId: String
        let md5: String
        var deletedAt: Date?
        let body: NewPhoto
    }

    private(set) var photos: [String: Stored] = [:]
    /// R2. 키는 "original/{sha}", "thumb_sm/{sha}", "thumb_lg/{sha}", 라이브 포토의 영상은 "live_video/{영상 sha}".
    private(set) var objects: [String: Data] = [:]
    private(set) var uploadRequests: [String] = []
    private(set) var puts: [(key: String, headers: [String: String])] = []
    private(set) var records: [String] = []
    /// 다음 PUT 답을 정한다. 앞에서부터 하나씩 쓴다. nil이면 실제 R2처럼 답한다.
    private var putOverrides: [Int?] = []
    /// 키가 맞으면 PUT을 멈춰 세운다. `release()`까지 기다린다.
    private var holdKey: String?
    private var isHeld = false
    private var hold: CheckedContinuation<Void, Never>?
    private var holding: CheckedContinuation<Void, Never>?
    private var issued = 0
    /// 휴지통 비우기가 이 영상을 쓰는 사진을 지우는 중이다.
    private var purgingVideos: Set<String> = []
    /// 라이브를 끈 뒤 30일이 지나 영상을 지운 사진의 원본 sha. 영상과 함께 다시 기록하면 409 `live_video_erased`다.
    private var erasedVideos: Set<String> = []
    /// 다음 기록에서, 확인한 뒤 같은 영상의 비우기가 끝난 것처럼 영상을 지우고 409를 준다. 사진 줄은 남긴다.
    private var dropVideoOnNextRecord = false
    /// 다음 `POST /uploads`나 `POST /photos`를 이 횟수만큼 연결 끊김으로 실패시킨다.
    private var unreachableUploads = 0
    private var unreachableRecords = 0

    func storePhoto(sha256: String, deletedAt: Date? = nil, bundleId: String? = nil, editSaveId: String? = nil) {
        var body = placeholder(sha256)
        body.bundleId = bundleId
        body.editSaveId = editSaveId
        photos[sha256] = Stored(id: "existing-\(sha256.prefix(6))", folderId: "folder-trip", md5: "", deletedAt: deletedAt, body: body)
    }

    /// 서버처럼 같은 묶음 번호에 다른 출처의 사진이 있다고 거절한다(409 `bundle_mismatch`).
    func rejectBundles() { rejectsBundles = true }
    private var rejectsBundles = false

    func purgeVideo(_ sha256: String, _ isPurging: Bool) {
        if isPurging { purgingVideos.insert(sha256) } else { purgingVideos.remove(sha256) }
    }

    func dropVideoWhileRecording() { dropVideoOnNextRecord = true }

    func failUploadRequests(_ count: Int) { unreachableUploads = count }
    /// 다음 `POST /uploads`를 이 횟수만큼 401로 거절한다. 세션이 끝난 서버다.
    func endSession(_ count: Int) { signedOutUploads = count }
    private var signedOutUploads = 0
    func failRecords(_ count: Int) { unreachableRecords = count }
    /// `count`번 기록한 다음 기록 한 번을 연결 끊김으로 실패시킨다.
    func failRecordsAfter(_ count: Int) { recordsBeforeFailure = count }
    private var recordsBeforeFailure: Int?

    func storeObject(_ key: String, _ data: Data) { objects[key] = data }
    func overridePuts(_ statuses: [Int?]) { putOverrides = statuses }

    /// `key`로 가는 PUT이 오면 멈춰 세운다.
    func holdPut(_ key: String) { holdKey = key }

    /// 멈춰 세운 PUT이 올 때까지 기다린다.
    func waitUntilHeld() async {
        if isHeld { return }
        await withCheckedContinuation { holding = $0 }
    }

    func inboxFolderId() -> Folder.ID { "folder-inbox" }

    func requestUploads(sha256: String, fileName: String, liveVideoSha256: String?) throws -> UploadsAnswer {
        uploadRequests.append(sha256)
        if signedOutUploads > 0 {
            signedOutUploads -= 1
            throw APIError.server(status: 401, code: "unauthorized")
        }
        if unreachableUploads > 0 {
            unreachableUploads -= 1
            throw APIError.unreachable(.networkConnectionLost)
        }
        if let liveVideoSha256, purgingVideos.contains(liveVideoSha256) { throw APIError.server(status: 409, code: "live_video_purging") }
        func signed(_ part: String, _ hash: String = sha256) -> SignedPut? {
            guard objects["\(part)/\(hash)"] == nil else { return nil }
            issued += 1
            return SignedPut(
                method: "PUT", url: URL(string: "https://r2.test/\(part)/\(hash)?X-Amz-Signature=\(issued)")!,
                headers: ["if-none-match": "*", "x-amz-signature-round": "\(issued)"]
            )
        }
        let video = liveVideoSha256.flatMap { signed("live_video", $0) }
        if let existing = photos[sha256] {
            // 기록된 라이브 포토의 영상이 R2에 없으면 영상 주소만 준다.
            guard let video, existing.body.liveVideo?.sha256 == liveVideoSha256 else { return .exists }
            return .upload(original: nil, thumbSmall: nil, thumbLarge: nil, liveVideo: video)
        }
        return .upload(original: signed("original"), thumbSmall: signed("thumb_sm"), thumbLarge: signed("thumb_lg"), liveVideo: video)
    }

    func put(_ signed: SignedPut, file: URL) async throws -> Int {
        let key = String(signed.url.path().dropFirst())
        puts.append((key, signed.headers))
        if key == holdKey {
            holdKey = nil
            isHeld = true
            holding?.resume()
            holding = nil
            await withCheckedContinuation { hold = $0 }
            try Task.checkCancellation()
        }
        if !putOverrides.isEmpty, let status = putOverrides.removeFirst() { return status }
        if objects[key] != nil { return 412 }
        objects[key] = try Data(contentsOf: file)
        return 200
    }

    func release() {
        hold?.resume()
        hold = nil
    }

    /// 서버에 없는 폴더. 여기에 기록하면 서버처럼 404 `folder_not_found`다.
    private var missingFolders: Set<Folder.ID> = []

    func deleteFolder(_ id: Folder.ID) { missingFolders.insert(id) }

    func record(_ photo: NewPhoto, in folderId: Folder.ID) throws -> RecordedPhoto {
        records.append(photo.sha256)
        if missingFolders.contains(folderId) {
            // 서버의 본문 그대로 옮겨 앱이 받는 오류와 같게 한다(api/src/photo.ts `assertFoldersExist`).
            throw ServerError.decode(status: 404, data: Data(#"{"error":"folder_not_found","folder_ids":["\#(folderId)"]}"#.utf8))
        }
        if let remaining = recordsBeforeFailure {
            recordsBeforeFailure = remaining == 0 ? nil : remaining - 1
            if remaining == 0 { throw APIError.unreachable(.networkConnectionLost) }
        }
        if unreachableRecords > 0 {
            unreachableRecords -= 1
            throw APIError.unreachable(.networkConnectionLost)
        }
        guard (photo.kind == .live) == (photo.liveVideo != nil) else { throw APIError.server(status: 400, code: "invalid_body") }
        // 기록된 사진이면 서버처럼 그 사진에 남은 영상 키의 파일을 폰의 영상과 견준다.
        func checkVideo(key: String? = nil) throws {
            guard let video = photo.liveVideo else { return }
            guard let stored = objects["live_video/\(key ?? video.sha256)"] else { throw APIError.server(status: 409, code: "upload_incomplete") }
            guard stored.count == video.bytes, stored.md5 == video.md5 else { throw APIError.server(status: 409, code: "live_video_mismatch") }
        }
        if let existing = photos[photo.sha256] {
            // 실제 앱은 `photo_ids`가 함께 오는 이 답을 `ServerError`가 저장소 오류로 바꾼다.
            if photo.liveVideo != nil, erasedVideos.contains(photo.sha256) { throw PhotoRepositoryError.liveVideoErased([existing.id]) }
            if photo.liveVideo != nil, existing.body.liveVideo == nil {
                throw APIError.server(status: 409, code: "live_video_not_recorded")
            }
            try checkVideo(key: existing.body.liveVideo?.sha256)
            // 서버는 이미 기록된 사진의 묶음 번호를 바꾸지 않고 처음 번호를 준다(api/src/routes/photos.ts).
            return RecordedPhoto(
                id: existing.id, sha256: photo.sha256, deletedAt: existing.deletedAt, bundleId: existing.body.bundleId,
                editSaveId: existing.body.editSaveId
            )
        }
        if let bundleId = photo.bundleId, rejectsBundles
            || photos.values.contains(where: { $0.body.bundleId == bundleId && $0.body.sourceAssetId != photo.sourceAssetId }) {
            throw APIError.server(status: 409, code: "bundle_mismatch")
        }
        let missing = ["original", "thumb_sm", "thumb_lg"].filter { objects["\($0)/\(photo.sha256)"] == nil }
        guard missing.isEmpty else { throw APIError.server(status: 409, code: "upload_incomplete") }
        let original = objects["original/\(photo.sha256)"]!
        guard original.count == photo.bytes, original.md5 == photo.md5 else {
            throw APIError.server(status: 409, code: "original_mismatch")
        }
        try checkVideo()
        let id = "photo-\(photos.count + 1)"
        photos[photo.sha256] = Stored(id: id, folderId: folderId, md5: photo.md5, body: photo)
        if dropVideoOnNextRecord, let video = photo.liveVideo {
            dropVideoOnNextRecord = false
            objects["live_video/\(video.sha256)"] = nil
            throw APIError.server(status: 409, code: "upload_incomplete")
        }
        if losesRecordReply {
            losesRecordReply = false
            throw APIError.unreachable(.networkConnectionLost)
        }
        return RecordedPhoto(id: id, sha256: photo.sha256, deletedAt: nil, bundleId: photo.bundleId, editSaveId: photo.editSaveId)
    }

    /// 다음 새 기록은 서버에 들어가지만 답이 끊긴다(201을 잃음).
    func loseNextRecordReply() { losesRecordReply = true }
    private var losesRecordReply = false

    /// 사진마다 붙은 태그. 서버처럼 이미 붙은 태그는 건너뛴다.
    private(set) var tagsByPhoto: [String: Set<String>] = [:]
    private(set) var tagRequests: [(photoId: String, tagIds: [String], changeId: String)] = []
    /// 서버에 없는 태그. 섞이면 404 `tag_not_found`다.
    private var missingTagIds: Set<String> = []
    private var failingTagRequests = 0
    private var tagFailure: any Error = APIError.unreachable(.networkConnectionLost)

    func removeTags(_ ids: Set<String>) { missingTagIds.formUnion(ids) }
    /// 다음 `count`번의 태그 요청을 `error`로 실패시킨다. 서버에는 아무것도 붙지 않는다.
    func failTagRequests(_ count: Int, with error: any Error = APIError.unreachable(.networkConnectionLost)) {
        failingTagRequests = count
        tagFailure = error
    }

    func addTags(_ tagIds: [Chaenpics.Tag.ID], to photoId: Photo.ID, changeId: PhotoChange.ID) throws {
        tagRequests.append((photoId, tagIds, changeId))
        if failingTagRequests > 0 {
            failingTagRequests -= 1
            throw tagFailure
        }
        let missing = tagIds.filter(missingTagIds.contains)
        if !missing.isEmpty { throw PhotoRepositoryError.tagNotFound(missing) }
        tagsByPhoto[photoId, default: []].formUnion(tagIds)
    }

    /// 기록된 사진의 줄.
    func stored(sha256: String) -> Stored? { photos[sha256] }

    /// 서버에서 사진 하나를 휴지통에 넣는다.
    func trash(sha256: String) { photos[sha256]?.deletedAt = .now }

    /// 영상과 함께 기록된 라이브 포토가 있는 서버.
    func storeLivePhoto(sha256: String, video: Data) {
        let stored = NewPhoto.StoredFile(sha256: video.sha256, bytes: video.count, md5: video.md5)
        var body = placeholder(sha256)
        body.liveVideo = stored
        photos[sha256] = Stored(id: "live-\(sha256.prefix(6))", folderId: "folder-inbox", md5: "", body: body)
        objects["live_video/\(video.sha256)"] = video
    }

    /// 서버에서 사진을 완전히 지운 것처럼 줄과 영상을 뺀다.
    func forgetPhoto(sha256: String) {
        if let video = photos.removeValue(forKey: sha256)?.body.liveVideo { objects["live_video/\(video.sha256)"] = nil }
    }

    /// 영상 없이 기록된 사진이 있는 서버.
    /// 영상과 함께 기록된 라이브 포토의 라이브를 끄고, 30일이 지나 영상이 지워진 상태로 만든다.
    func eraseLiveVideo(ofRecorded sha256: String) { erasedVideos.insert(sha256) }

    func storeStillOnly(sha256: String) {
        photos[sha256] = Stored(id: "still-\(sha256.prefix(6))", folderId: "folder-inbox", md5: "", body: placeholder(sha256))
    }

    private func placeholder(_ sha256: String) -> NewPhoto {
        NewPhoto(
            sha256: sha256, md5: "", fileName: "x.jpg", mime: "image/jpeg", bytes: 1, width: 1, height: 1, durationMs: nil,
            kind: .photo, takenAtOriginal: .now, tzOffset: 0, lat: nil, lng: nil, sourceAssetId: "x"
        )
    }
}

extension Data {
    var md5: String { Insecure.MD5.hash(data: self).map { String(format: "%02x", $0) }.joined() }
}

/// 업로드 큐의 단계, 저장, 다시 시도를 본다. 사진은 코드로 그린 JPEG이고 실제 사진은 쓰지 않는다.
@Suite(.timeLimit(.minutes(1)))
struct UploadQueueTests {
    private let directory = URL.temporaryDirectory.appending(path: "upload-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func queue(_ library: MockPhotoLibrary, _ server: FakeUploadServer) async throws -> UploadQueue {
        let queue = UploadQueue(directory: directory, library: library, server: server)
        try await queue.open()
        return queue
    }

    /// 크기마다 바이트가 다른 JPEG.
    private func jpeg(_ seed: Int) -> Data { imageData(.jpeg, width: 200 + seed, height: 150, hasLocation: false) }

    private func photo(_ id: String, _ data: Data, kind: Photo.Kind = .photo) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: asset(id, kind),
            files: [(LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"), data)]
        )
    }

    private func asset(_ id: String, _ kind: Photo.Kind = .photo) -> LibraryAsset {
        LibraryAsset(id: id, kind: kind, takenAt: day, width: 4032, height: 3024, duration: nil, location: Coordinate(lat: 37.5, lng: 127))
    }

    private func stateById(_ queue: UploadQueue) async -> [String: UploadItem.State] {
        Dictionary(uniqueKeysWithValues: await queue.items.map { ($0.id, $0.state) })
    }

    private func recorded(_ state: UploadItem.State?) -> RecordedUpload? {
        guard case let .recorded(recorded) = state else { return nil }
        return recorded
    }

    private var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "files").path)) ?? []
    }

    // MARK: 끝까지 올리기

    @Test("사진마다 파일 셋을 올리고 받은 편지함에 기록하며, R2의 원본이 사진 앱의 바이트와 같아야 한다")
    func uploadsIntoInbox() async throws {
        let items = (1...3).map { photo("a\($0)", jpeg($0)) }
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))

        try await queue.run(known: KnownOriginals())

        for item in items {
            let data = item.files[0].data
            let stored = try #require(await server.photos[data.sha256])
            #expect(stored.folderId == "folder-inbox")
            #expect(stored.body.sourceAssetId == item.asset.id)
            #expect(await server.objects["original/\(data.sha256)"] == data)
            #expect(recorded(await stateById(queue)[item.asset.id])?.isFullyBackedUp == true)
        }
        #expect(await queue.summary.recorded == 3)
        #expect(leftovers.isEmpty, "올린 뒤 꺼낸 사본은 지운다")
    }

    @Test("1MB가 넘는 원본도 R2에 간 바이트의 SHA-256이 사진 앱 원본의 SHA-256, 기록한 sha256, 저장 키와 모두 같아야 한다")
    func uploadedOriginalHashMatchesLibrary() async throws {
        // `FileDigest`는 1MB씩 나눠 해시한다. 나눈 경계를 지나도록 JPEG 뒤에 바이트를 붙인다. 디코더는 끝 표시 뒤를 읽지 않는다.
        let padding = Data((0..<(FileDigest.chunkSize + 300_000)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        let data = jpeg(1) + padding
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        try await queue.run(known: KnownOriginals())

        // 앱의 해시 코드를 거치지 않고, 사진 앱이 준 바이트 전체를 한 번에 해시한다.
        let expected = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let recorded = try #require(recorded(await stateById(queue)["a1"]))
        #expect(recorded.sha256 == expected)
        let stored = try #require(await server.objects["original/\(expected)"], "원본이 내용 해시의 키로 올라가야 한다")
        #expect(SHA256.hash(data: stored).map { String(format: "%02x", $0) }.joined() == expected)
        #expect(stored.count == data.count)
        #expect(await server.photos[expected]?.body.bytes == data.count)
    }

    @Test("서버에 같은 해시가 있으면 파일은 올리지 않되 POST /photos까지 가야 올림 확인이고, 건너뛴 중복으로 세야 한다")
    func existsStillRecords() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        await server.storePhoto(sha256: data.sha256)
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        try await queue.run(known: KnownOriginals())

        #expect(await server.puts.isEmpty)
        #expect(await server.records == [data.sha256])
        #expect(recorded(await stateById(queue)["a1"])?.wasDuplicate == true)
        #expect(await queue.summary.duplicatesSkipped == 1)
    }

    @Test("서버 목록으로 건너뛴 사진은 올림 확인이 아니고, 해시만 같으면 꺼내지 않은 라이브 영상을 남겨야 한다")
    func knownOriginalsAreSkippedNotRecorded() async throws {
        let still = jpeg(1)
        let live = MockPhotoLibrary.Item(asset: asset("live", .live), files: [
            (LibraryResource(role: .original, fileName: "IMG_1.HEIC", uti: "public.jpeg"), still),
            (LibraryResource(role: .pairedVideo, fileName: "IMG_1.MOV", uti: "com.apple.quicktime-movie"), Data([1, 2, 3])),
        ])
        let library = MockPhotoLibrary([live, photo("seen", jpeg(2))]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([live.asset, asset("seen")])

        try await queue.run(known: KnownOriginals(assetIds: ["seen"], hashes: [still.sha256]))

        let states = await stateById(queue)
        #expect(states["live"] == .skipped(.duplicate(sha256: still.sha256, unreadCompanions: [.pairedVideo])))
        #expect(states["seen"] == .skipped(.alreadyImported))
        #expect(await server.uploadRequests.isEmpty)
        let summary = await queue.summary
        #expect(summary.recorded == 0)
        #expect(summary.duplicatesSkipped == 2)
    }

    private func livePhoto(_ id: String, still: Data, motion: Data) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(asset: asset(id, .live), files: [
            (LibraryResource(role: .pairedVideo, fileName: "IMG_\(id).MOV", uti: "com.apple.quicktime-movie"), motion),
            (LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"), still),
        ])
    }

    @Test("라이브 포토는 짧은 영상까지 네 파일을 올리고 영상의 크기와 md5를 함께 기록해야 다 보관된 것이다")
    func livePhotoUploadsVideoToo() async throws {
        let still = jpeg(1), motion = Data("motion-1".utf8)
        let live = livePhoto("live", still: still, motion: motion)
        let library = MockPhotoLibrary([live]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([live.asset])

        try await queue.run(known: KnownOriginals())

        let result = try #require(recorded(await stateById(queue)["live"]))
        #expect(result.leftOut.isEmpty)
        #expect(result.isFullyBackedUp)
        #expect(await server.objects["live_video/\(motion.sha256)"] == motion)
        #expect(await server.puts.map(\.key).last == "original/\(still.sha256)", "원본은 마지막에 올린다")
        let body = try #require(await server.photos[still.sha256]?.body)
        #expect(body.kind == .live)
        #expect(body.liveVideo == NewPhoto.StoredFile(sha256: motion.sha256, bytes: motion.count, md5: motion.md5))
        #expect(body.durationMs == nil)
    }

    @Test("기록하는 중에 영상이 지워져 409 upload_incomplete면 영상 주소를 다시 받아 영상만 올리고 다시 기록해야 한다")
    func missingVideoIsUploadedAgain() async throws {
        let still = jpeg(1), motion = Data("motion-1".utf8)
        let live = livePhoto("live", still: still, motion: motion)
        let library = MockPhotoLibrary([live]), server = FakeUploadServer()
        await server.dropVideoWhileRecording()
        let queue = try await queue(library, server)
        try await queue.add([live.asset])

        try await queue.run(known: KnownOriginals())

        #expect(recorded(await stateById(queue)["live"])?.isFullyBackedUp == true)
        #expect(await server.records == [still.sha256, still.sha256])
        #expect(await server.puts.map(\.key).filter { $0.hasPrefix("live_video/") } == ["live_video/\(motion.sha256)", "live_video/\(motion.sha256)"])
        #expect(await server.objects["live_video/\(motion.sha256)"] == motion)
    }

    @Test("같은 영상을 비우는 중이면 나중에 다시 할 실패로, 영상 없이 기록된 사진이면 이유를 남기고 건너뛰어야 한다")
    func liveVideoConflicts() async throws {
        let purging = livePhoto("purging", still: jpeg(1), motion: Data("motion-1".utf8))
        let stillOnly = livePhoto("still-only", still: jpeg(2), motion: Data("motion-2".utf8))
        let library = MockPhotoLibrary([purging, stillOnly]), server = FakeUploadServer()
        await server.purgeVideo(Data("motion-1".utf8).sha256, true)
        await server.storeStillOnly(sha256: jpeg(2).sha256)
        let queue = try await queue(library, server)
        try await queue.add([purging.asset, stillOnly.asset])

        try await queue.run(known: KnownOriginals())

        var states = await stateById(queue)
        guard case .failed(.purging, prepared: .some) = states["purging"] else {
            Issue.record("나중에 다시 할 실패로 남지 않음: \(String(describing: states["purging"]))")
            return
        }
        #expect(states["still-only"] == .notUploadable(.recordedWithoutLiveVideo))

        await server.purgeVideo(Data("motion-1".utf8).sha256, false)
        #expect(try await queue.retryFailed() == 1)
        try await queue.run(known: KnownOriginals())
        states = await stateById(queue)
        #expect(recorded(states["purging"])?.isFullyBackedUp == true)
        #expect(leftovers.isEmpty)
    }

    @Test("라이브를 끈 뒤 영상이 지워진 사진을 다시 올리면, 실패로 다시 시도하지 않고 기록되지 않은 채 이유를 남겨야 한다")
    func erasedLiveVideoStops() async throws {
        let still = jpeg(1), motion = Data("motion-1".utf8)
        let live = livePhoto("live", still: still, motion: motion)
        // 같은 파일을 사진 앱에 한 번 더 가진 경우. 서버에는 같은 사진으로 간다.
        let again = livePhoto("again", still: still, motion: motion)
        let library = MockPhotoLibrary([live, again]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([live.asset])
        try await queue.run(known: KnownOriginals())
        #expect(recorded(await stateById(queue)["live"])?.isFullyBackedUp == true)

        await server.eraseLiveVideo(ofRecorded: still.sha256)
        try await queue.add([again.asset])
        try await queue.run(known: KnownOriginals())

        let item = try #require(await queue.items.first { $0.id == "again" })
        #expect(item.state == .notUploadable(.liveVideoErased))
        #expect(!item.canRetryStopped)
        #expect(try await queue.retryFailed() == 0)
        #expect(try await queue.retryStopped("again") == false)
        #expect(leftovers.isEmpty)
    }

    @Test("사진 앱이 라이브라고 해도 영상 파일이 없으면 영상 없는 사진으로 기록해야 한다")
    func liveWithoutVideoFileIsPhoto() async throws {
        let still = jpeg(1)
        let item = MockPhotoLibrary.Item(asset: asset("live", .live), files: [
            (LibraryResource(role: .original, fileName: "IMG_1.JPG", uti: "public.jpeg"), still),
        ])
        let library = MockPhotoLibrary([item]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([item.asset])

        try await queue.run(known: KnownOriginals())

        let result = try #require(recorded(await stateById(queue)["live"]))
        #expect(result.leftOut.isEmpty)
        let body = try #require(await server.photos[still.sha256]?.body)
        #expect(body.kind == .photo, "서버는 영상 없는 live를 받지 않고, 폰에도 잃을 영상이 없다")
        #expect(body.liveVideo == nil)
        #expect(await server.puts.allSatisfy { !$0.key.hasPrefix("live_video/") })
    }

    @Test("같은 사진이 다른 영상으로 기록돼 있어 다시 꺼내도 계속 다르면, 몇 번 뒤에는 이유를 남기고 그만둬야 한다")
    func repeatedMismatchStops() async throws {
        let still = jpeg(1)
        let live = livePhoto("live", still: still, motion: Data("motion-phone".utf8))
        let library = MockPhotoLibrary([live]), server = FakeUploadServer()
        await server.storeLivePhoto(sha256: still.sha256, video: Data("motion-other".utf8))
        let queue = try await queue(library, server)
        try await queue.add([live.asset])

        for round in 1..<UploadQueue.maxMismatches {
            try await queue.run(known: KnownOriginals())
            guard case .failed(.fileChanged, prepared: .some) = await stateById(queue)["live"] else {
                Issue.record("\(round)번째에 다시 꺼낼 실패로 남지 않음")
                return
            }
            #expect(try await queue.retryFailed() == 1)
        }
        try await queue.run(known: KnownOriginals())

        #expect(await stateById(queue)["live"] == .notUploadable(.keepsMismatching))
        #expect(try await queue.retryFailed() == 0)
        #expect(await library.writes.filter { $0.role == .original }.count == UploadQueue.maxMismatches)
        #expect(leftovers.isEmpty)
    }

    @Test("휴지통에 있는 사진으로 기록되면 다 보관된 것으로 보지 않아야 한다")
    func trashedPhotoIsNotBackedUp() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        await server.storePhoto(sha256: data.sha256, deletedAt: day)
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        try await queue.run(known: KnownOriginals())

        let result = try #require(recorded(await stateById(queue)["a1"]))
        #expect(result.inTrash)
        #expect(!result.isFullyBackedUp)
    }

    // MARK: PUT의 답

    @Test("412는 같은 파일이 이미 있는 것이라 성공으로 봐야 한다")
    func preconditionFailedIsSuccess() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])
        // 주소를 받은 뒤 같은 파일이 먼저 올라간 것처럼, 작은 썸네일을 올리기 직전에 R2에 넣는다.
        await server.holdPut("thumb_sm/\(data.sha256)")
        let running = Task { try await queue.run(known: KnownOriginals()) }
        await server.waitUntilHeld()
        await server.storeObject("thumb_sm/\(data.sha256)", Data([0]))
        await server.release()
        try await running.value

        #expect(recorded(await stateById(queue)["a1"]) != nil)
    }

    @Test("서명된 주소가 만료돼 403이면 주소를 다시 받아 남은 파일만 올리고, 받은 헤더를 그대로 넘겨야 한다")
    func expiredLinkIsRenewed() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])
        await server.overridePuts([nil, 403])

        try await queue.run(known: KnownOriginals())

        #expect(recorded(await stateById(queue)["a1"]) != nil)
        #expect(await server.uploadRequests.count == 2)
        let puts = await server.puts
        #expect(puts.map(\.key) == ["thumb_sm", "thumb_lg", "thumb_lg", "original"].map { "\($0)/\(data.sha256)" })
        // 두 번째 답의 주소에 붙은 헤더다.
        #expect(puts[2].headers == ["if-none-match": "*", "x-amz-signature-round": "5"])
    }

    // MARK: 실패와 다시 시도

    @Test("한 장이 실패해도 다음 장을 올리고, 다시 시도하면 실패한 것만 꺼낸 파일부터 이어서 올려야 한다")
    func retriesOnlyFailed() async throws {
        let items = (1...3).map { photo("a\($0)", jpeg($0)) }
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))
        // 두 번째 사진의 첫 PUT이 R2 오류다.
        await server.overridePuts([nil, nil, nil, 500])

        try await queue.run(known: KnownOriginals())

        var states = await stateById(queue)
        guard case .failed(.rejected(status: 500, code: "r2"), prepared: .some) = states["a2"] else {
            Issue.record("실패로 남지 않음: \(String(describing: states["a2"]))")
            return
        }
        #expect(recorded(states["a3"]) != nil)
        #expect(await queue.summary.failed == 1)

        // 다시 시도하기 전에는 실패한 것도 건드리지 않는다.
        try await queue.run(known: KnownOriginals())
        #expect(await server.uploadRequests.count == 3)

        #expect(try await queue.retryFailed() == 1)
        try await queue.run(known: KnownOriginals())

        states = await stateById(queue)
        #expect(recorded(states["a2"]) != nil)
        let sha = items[1].files[0].data.sha256
        #expect(await server.uploadRequests == items.map { $0.files[0].data.sha256 } + [sha])
        #expect(await library.writes.map(\.id) == ["a1", "a2", "a3"], "꺼낸 파일이 있으니 사진 앱에서 다시 꺼내지 않는다")
    }

    @Test("R2의 원본이 폰과 다르다고 하면, 다시 시도할 때 사진 앱에서 다시 꺼내야 한다")
    func mismatchRereadsFromLibrary() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])
        // R2에 같은 키로 다른 바이트가 있다.
        await server.storeObject("original/\(data.sha256)", Data([9]))

        try await queue.run(known: KnownOriginals())
        guard case .failed(.fileChanged, prepared: .some) = await stateById(queue)["a1"] else {
            Issue.record("파일이 바뀐 실패로 남지 않음")
            return
        }

        try await queue.retryFailed()
        #expect(await stateById(queue)["a1"] == .waiting)
        #expect(leftovers.isEmpty)
    }

    @Test("원본이 둘이거나 같은 이름의 파일이 둘인 사진은 이유를 남기고 건너뛰고, 다음 사진은 올려야 한다")
    func permanentErrorsSkipOnlyThatPhoto() async throws {
        let twoOriginals = MockPhotoLibrary.Item(asset: asset("two"), files: [
            (LibraryResource(role: .original, fileName: "A.JPG", uti: "public.jpeg"), jpeg(1)),
            (LibraryResource(role: .original, fileName: "B.JPG", uti: "public.jpeg"), jpeg(2)),
        ])
        let twins = MockPhotoLibrary.Item(asset: asset("twins", .live), files: [
            (LibraryResource(role: .original, fileName: "A.JPG", uti: "public.jpeg"), jpeg(3)),
            (LibraryResource(role: .pairedVideo, fileName: "A.MOV", uti: "com.apple.quicktime-movie"), Data([1])),
            (LibraryResource(role: .pairedVideo, fileName: "A.MOV", uti: "com.apple.quicktime-movie"), Data([2])),
        ])
        let broken = MockPhotoLibrary.Item(asset: asset("broken"), files: [
            (LibraryResource(role: .original, fileName: "C.JPG", uti: "public.jpeg"), Data(repeating: 7, count: 100)),
        ])
        let library = MockPhotoLibrary([twoOriginals, twins, broken, photo("ok", jpeg(4))]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([twoOriginals.asset, twins.asset, broken.asset, asset("ok"), asset("gone")])

        try await queue.run(known: KnownOriginals())

        let states = await stateById(queue)
        #expect(states["two"] == .notUploadable(.multipleOriginals))
        #expect(states["twins"] == .notUploadable(.sameNamedResources))
        #expect(states["broken"] == .notUploadable(.undecodable))
        #expect(states["gone"] == .notUploadable(.assetGone))
        #expect(recorded(states["ok"]) != nil)
        #expect(try await queue.retryFailed() == 0, "다시 시도해도 같으니 다시 시도하지 않는다")
        #expect(leftovers.isEmpty)
    }

    @Test("사진 앱에서 꺼내지 못하면 다시 시도할 수 있는 실패로 남아야 한다")
    func unreadableIsRetryable() async throws {
        let library = MockPhotoLibrary([photo("a1", jpeg(1))]), server = FakeUploadServer()
        await library.makeUnreadable(.original, of: "a1")
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        try await queue.run(known: KnownOriginals())

        #expect(await stateById(queue)["a1"] == .failed(.libraryUnreadable, prepared: nil))
    }

    @Test("백그라운드에서 사진 앱에서 꺼내지 못한 사진은 실패로 남기지 않고 미루고, 뒤 사진은 계속 올려야 한다")
    func unreadableInBackgroundWaitsForForeground() async throws {
        let items = [photo("a1", jpeg(1)), photo("a2", jpeg(2))]
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        await library.makeUnreadable(.original, of: "a1")
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))

        await #expect(throws: UploadQueue.QueueError.deferredToForeground) {
            try await queue.run(known: KnownOriginals(), isInBackground: { true })
        }
        var states = await stateById(queue)
        #expect(states["a1"] == .waiting, "실패한 것만 다시 올리는 목록에 들어가지 않는다")
        #expect(recorded(states["a2"]) != nil, "맨 앞 사진을 미뤄도 뒤 사진은 멈추지 않는다")

        try await queue.run(known: KnownOriginals())
        states = await stateById(queue)
        #expect(states["a1"] == .failed(.libraryUnreadable, prepared: nil))
        #expect(recorded(states["a2"]) != nil)
    }

    @Test("로그아웃돼 401을 받으면 실패로 남기지 않고 멈췄다가, 다시 로그인한 뒤 이어 올린다")
    func signedOutStopsWithoutFailing() async throws {
        let items = [photo("a1", jpeg(1)), photo("a2", jpeg(2))]
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        await server.endSession(1)
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))

        // 앞에 있어도 미룬다. 실패로 남기면 유일한 사본이 서버가 거절한 것처럼 보인다.
        await #expect(throws: UploadQueue.QueueError.signedOut) {
            try await queue.run(known: KnownOriginals(), isInBackground: { false })
        }
        let states = await stateById(queue)
        guard case .prepared = states["a1"] else {
            Issue.record("a1은 꺼낸 단계로 남아야 한다: \(String(describing: states["a1"]))")
            return
        }
        #expect(states["a2"] == .waiting)
        #expect(await queue.summary.failed == 0)
        #expect(await server.photos.isEmpty)

        try await queue.run(known: KnownOriginals(), isInBackground: { false })
        let after = await stateById(queue)
        #expect(recorded(after["a1"]) != nil)
        #expect(recorded(after["a2"]) != nil)
    }

    @Test("백그라운드에서 서버에 닿지 못하면 꺼낸 단계로 미루고 뒤 사진은 계속 올리며, 다음 run이 저절로 이어야 한다",
          arguments: ["uploads", "photos"])
    func unreachableInBackgroundWaitsForNextRun(failing: String) async throws {
        let items = [photo("a1", jpeg(1)), photo("a2", jpeg(2))]
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        if failing == "uploads" { await server.failUploadRequests(1) } else { await server.failRecords(1) }
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))

        await #expect(throws: UploadQueue.QueueError.deferredToForeground) {
            try await queue.run(known: KnownOriginals(), isInBackground: { true })
        }
        var states = await stateById(queue)
        guard case .prepared = states["a1"] else {
            Issue.record("a1은 꺼낸 단계로 남아야 한다: \(String(describing: states["a1"]))")
            return
        }
        #expect(recorded(states["a2"]) != nil)
        #expect(await queue.summary.failed == 0)

        // 다시 시도를 누르지 않아도 다음 run이 이어 올린다.
        try await queue.run(known: KnownOriginals(), isInBackground: { true })
        states = await stateById(queue)
        #expect(recorded(states["a1"]) != nil)
        #expect(await server.photos.count == 2)
    }

    @Test("앱이 앞에 있을 때 서버에 닿지 못하면 지금처럼 다시 시도할 수 있는 실패로 남아야 한다")
    func unreachableInForegroundFails() async throws {
        let library = MockPhotoLibrary([photo("a1", jpeg(1))]), server = FakeUploadServer()
        await server.failUploadRequests(1)
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        try await queue.run(known: KnownOriginals())

        guard case .failed(.unreachable, .some) = await stateById(queue)["a1"] else {
            Issue.record("\(String(describing: await stateById(queue)["a1"]))")
            return
        }
    }

    @Test("사진 앱에 접근할 수 없으면 큐를 멈추고, 사진은 그대로 남겨야 한다")
    func noAccessStopsQueue() async throws {
        let library = MockPhotoLibrary([photo("a1", jpeg(1))], access: .denied), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1")])

        await #expect(throws: LibraryReadError.noAccess) { try await queue.run(known: KnownOriginals()) }
        #expect(await stateById(queue)["a1"] == .waiting)
    }

    @Test("도는 중에 다시 시도로 돌린 사진은 이미 가져온 것으로 건너뛰지 않고 서버에 기록해야 한다")
    func retryDuringRunIsRecorded() async throws {
        let items = (1...2).map { photo("a\($0)", jpeg($0)) }
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add(items.map(\.asset))
        // a1의 첫 PUT이 400(받은 바이트가 키와 다름)이라 다시 꺼낼 실패가 된다.
        await server.overridePuts([400])
        await server.holdPut("original/\(items[1].files[0].data.sha256)")

        let running = Task { try await queue.run(known: KnownOriginals()) }
        await server.waitUntilHeld()
        #expect(try await queue.retryFailed() == 1)
        await server.release()
        try await running.value

        let states = await stateById(queue)
        #expect(recorded(states["a1"]) != nil, "\(String(describing: states["a1"]))")
        #expect(await server.photos[items[0].files[0].data.sha256] != nil)
    }

    @Test("바이트가 같은 앞 사진이 실패하면 뒤 사진은 서버에 없는 중복으로 건너뛰지 않고 스스로 올라가야 한다")
    func sameBytesAfterFailureIsUploaded() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data), photo("a2", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1"), asset("a2")])
        await server.overridePuts([500])

        try await queue.run(known: KnownOriginals())

        let states = await stateById(queue)
        guard case .failed = states["a1"] else { Issue.record("a1이 실패로 남지 않음"); return }
        #expect(recorded(states["a2"]) != nil, "\(String(describing: states["a2"]))")
        #expect(await server.photos[data.sha256] != nil)
        #expect(await queue.summary.duplicatesSkipped == 0)
    }

    @Test("바이트가 같은 앞 사진이 기록된 뒤에는 뒤 사진을 중복으로 건너뛴다")
    func sameBytesAfterRecordIsSkipped() async throws {
        let data = jpeg(1)
        let library = MockPhotoLibrary([photo("a1", data), photo("a2", data)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("a1"), asset("a2")])

        try await queue.run(known: KnownOriginals())

        let states = await stateById(queue)
        #expect(recorded(states["a1"]) != nil)
        #expect(states["a2"] == .skipped(.duplicate(sha256: data.sha256, unreadCompanions: [])))
        #expect(await server.uploadRequests == [data.sha256])
    }

    // MARK: 끊고 다시 열기

    @Test("올리는 중에 끊은 큐를 다시 열면 남은 것만 올려야 한다")
    func resumesAfterInterruption() async throws {
        let items = (1...3).map { photo("a\($0)", jpeg($0)) }
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        let first = try await queue(library, server)
        try await first.add(items.map(\.asset))
        let secondSha = items[1].files[0].data.sha256

        await server.holdPut("original/\(secondSha)")
        let running = Task { try await first.run(known: KnownOriginals()) }
        await server.waitUntilHeld()
        running.cancel()
        await server.release()
        await #expect(throws: CancellationError.self) { try await running.value }

        // 앱을 다시 켠 것처럼 같은 폴더로 새 큐를 연다.
        let second = try await queue(library, server)
        var states = await stateById(second)
        #expect(recorded(states["a1"]) != nil)
        guard case .prepared = states["a2"] else { Issue.record("꺼낸 단계가 남지 않음: \(String(describing: states["a2"]))"); return }
        #expect(states["a3"] == .waiting)

        try await second.run(known: KnownOriginals())

        states = await stateById(second)
        #expect(items.allSatisfy { recorded(states[$0.asset.id]) != nil })
        let shas = items.map { $0.files[0].data.sha256 }
        #expect(await server.uploadRequests == [shas[0], shas[1], shas[1], shas[2]])
        // 두 번째 주소에서는 이미 올라간 썸네일을 빼고 원본만 받았다.
        #expect(await server.puts.filter { $0.key.hasSuffix(secondSha) }.map(\.key) == [
            "thumb_sm/\(secondSha)", "thumb_lg/\(secondSha)", "original/\(secondSha)", "original/\(secondSha)",
        ])
        #expect(await server.records == shas)
        #expect(await library.writes.map(\.id) == ["a1", "a2", "a3"])
    }

    @Test("올리는 중에 다시 run을 불러도 같은 사진을 두 번 올리지 않고, 그사이 넣은 사진까지 올려야 한다")
    func runIsNotReentered() async throws {
        let items = (1...2).map { photo("a\($0)", jpeg($0)) }
        let library = MockPhotoLibrary(items), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([items[0].asset])
        let firstSha = items[0].files[0].data.sha256

        await server.holdPut("original/\(firstSha)")
        let running = Task { try await queue.run(known: KnownOriginals()) }
        await server.waitUntilHeld()
        try await queue.add([items[1].asset])
        try await queue.run(known: KnownOriginals())
        await server.release()
        try await running.value

        #expect(await server.uploadRequests == items.map { $0.files[0].data.sha256 })
        #expect(await queue.summary.recorded == 2)
    }

    @Test("이미 큐에 있는 사진은 다시 넣지 않아야 한다")
    func addSkipsQueued() async throws {
        let queue = try await queue(MockPhotoLibrary([]), FakeUploadServer())
        #expect(try await queue.add([asset("a1"), asset("a2"), asset("a1")]) == 2)
        #expect(try await queue.add([asset("a2"), asset("a3")]) == 1)
        #expect(await queue.items.map(\.id) == ["a1", "a2", "a3"])
    }

    @Test("1판 저장 파일은 받아들이되, 영상 없이 꺼내 둔 사진은 버리고 다시 꺼내며 끝난 사진은 그대로 둬야 한다")
    func migratesVersion1() async throws {
        let folder = directory.appending(path: "files/old", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data([1]).write(to: folder.appending(path: "0.jpg"))
        let photo = NewPhoto(
            sha256: "s", md5: "m", fileName: "IMG_1.JPG", mime: "image/jpeg", bytes: 1, width: 1, height: 1, durationMs: nil,
            kind: .live, takenAtOriginal: day, tzOffset: 540, lat: nil, lng: nil, sourceAssetId: "a1"
        )
        let prepared = PreparedUpload(folder: "old", original: "0.jpg", thumbSmall: "s.jpg", thumbLarge: "l.jpg", photo: photo, leftOut: [.pairedVideo])
        let recordedLive = RecordedUpload(photoId: "p", sha256: "r", wasDuplicate: false, inTrash: false, leftOut: [])
        let items = [
            UploadItem(asset: asset("a1"), state: .prepared(prepared)),
            UploadItem(asset: asset("a2"), state: .failed(.unreachable, prepared: prepared)),
            UploadItem(asset: asset("a3"), state: .recorded(recordedLive)),
            UploadItem(asset: asset("a4"), state: .waiting),
        ]
        // 1판의 모양: 판 번호 1, 사진마다 `mismatches`가 없다.
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(items)) as? [[String: Any]])
        for index in json.indices { json[index]["mismatches"] = nil }
        let store = directory.appending(path: "queue.json")
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": json]).write(to: store)

        let queue = try await queue(MockPhotoLibrary([]), FakeUploadServer())

        let states = await stateById(queue)
        #expect(states["a1"] == .waiting)
        #expect(states["a2"] == .failed(.unreachable, prepared: nil))
        #expect(states["a3"] == .recorded(recordedLive))
        #expect(states["a4"] == .waiting)
        #expect(leftovers.isEmpty, "버린 사본 폴더는 지운다")
        let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: store)) as? [String: Any])
        #expect(saved["version"] as? Int == UploadQueue.storeVersion)
    }

    @Test("저장 파일이 깨졌으면 아무것도 보내지 않고 파일도 덮어쓰지 않아야 한다", arguments: [
        Data("{ not json".utf8), Data(#"{"version": 99, "items": []}"#.utf8),
    ])
    func damagedStoreStops(_ contents: Data) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = directory.appending(path: "queue.json")
        try contents.write(to: store)
        let server = FakeUploadServer()
        let queue = UploadQueue(directory: directory, library: MockPhotoLibrary([photo("a1", jpeg(1))]), server: server)

        await #expect(throws: UploadQueue.QueueError.storeDamaged) { try await queue.open() }
        await #expect(throws: UploadQueue.QueueError.notOpened) { try await queue.add([asset("a1")]) }
        await #expect(throws: UploadQueue.QueueError.notOpened) { try await queue.run(known: KnownOriginals()) }
        #expect(try Data(contentsOf: store) == contents)
        #expect(await server.uploadRequests.isEmpty)
    }

    @Test("꺼내다 앱이 꺼져 어느 사진도 가리키지 않는 사본은 열 때 지워야 한다")
    func openRemovesOrphanCopies() async throws {
        let orphan = directory.appending(path: "files/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data([1]).write(to: orphan.appending(path: "0.jpg"))

        _ = try await queue(MockPhotoLibrary([]), FakeUploadServer())

        #expect(leftovers.isEmpty)
    }

    // MARK: 사진 정보

    @Test("POST /photos의 값은 사진 앱의 정보와 꺼낸 원본에서 오고, 시차는 EXIF가 먼저여야 한다")
    func newPhotoFields() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let withOffset = directory.appending(path: "0.jpg")
        try jpeg(offset: "-05:00").write(to: withOffset)
        let plain = directory.appending(path: "1.jpg")
        try jpeg(1).write(to: plain)
        func read(_ url: URL, _ asset: LibraryAsset, name: String = "IMG_1.JPG", uti: String = "public.jpeg") -> ReadAsset {
            ReadAsset(asset: asset, folder: directory, files: [
                ReadFile(role: .original, url: url, sha256: "s", md5: "m", bytes: 10, fileName: name, uti: uti),
            ])
        }
        let seoul = try #require(TimeZone(identifier: "Asia/Seoul"))

        let photo = UploadQueue.newPhoto(read(withOffset, asset("a1")), timeZone: seoul)
        #expect(photo.tzOffset == -300)
        #expect(photo.mime == "image/jpeg")
        #expect(photo.takenAtOriginal == day)
        #expect(photo.lat == 37.5 && photo.lng == 127)
        #expect(photo.sourceAssetId == "a1")
        #expect(UploadQueue.newPhoto(read(plain, asset("a1")), timeZone: seoul).tzOffset == 540)

        let video = LibraryAsset(id: "v", kind: .video, takenAt: nil, width: 1920, height: 1080, duration: .milliseconds(1_500))
        let now = Date(timeIntervalSince1970: 1_797_563_400.75)
        let movie = UploadQueue.newPhoto(read(plain, video, name: "IMG_2", uti: "com.apple.quicktime-movie"), timeZone: seoul, now: now)
        #expect(movie.durationMs == 1_500)
        #expect(movie.fileName == "IMG_2.mov", "서버는 확장자로 저장 키를 정한다")
        #expect(movie.mime == "video/quicktime")
        #expect(movie.takenAtOriginal == day, "찍은 시각이 없으면 가져온 시각을 초까지만")
        #expect(movie.lat == nil)
    }

    @Test("EXIF의 시차 문구를 분으로 옮기고, 서버가 받지 않는 값은 버려야 한다")
    func offsetText() {
        #expect(UploadQueue.offsetMinutes("+09:00") == 540)
        #expect(UploadQueue.offsetMinutes("+05:45") == 345)
        #expect(UploadQueue.offsetMinutes("-03:30") == -210)
        for bad in ["", "09:00", "+9", "+15:00", "-13:00", "+09:60", "Z", "+-5:00", "-+5:00",
                    "+9223372036854775807:00", "-9223372036854775807:00"] {
            #expect(UploadQueue.offsetMinutes(bad) == nil, "\(bad)")
        }
    }

    private func jpeg(offset: String) throws -> Data {
        let source = try #require(CGImageSourceCreateWithData(jpeg(9) as CFData, nil))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifOffsetTimeOriginal: offset, kCGImagePropertyExifDateTimeOriginal: "2026:12:17 22:10:00"]
        CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
