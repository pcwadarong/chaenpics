import Foundation
import Testing
@testable import Chaenpics

/// RAW와 JPEG를 함께 찍은 사진의 업로드. 사진 앱의 한 장이 서버의 두 장(같은 묶음 번호)이 된다.
/// 폰의 사진을 지워도 되는지가 이 기록에 달려 있어서, 두 장이 같은 번호로 기록됐을 때만 올림 확인이다.
@Suite(.timeLimit(.minutes(1)))
struct UploadBundleTests {
    private let directory = URL.temporaryDirectory.appending(path: "upload-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)
    private let jpeg = imageData(.jpeg, width: 240, height: 180, hasLocation: false)
    /// RAW는 풀지 않는다(썸네일은 JPEG의 것을 쓴다). 바이트만 있으면 된다.
    private let raw = Data((0..<4_000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) })

    private func asset(_ id: String) -> LibraryAsset {
        LibraryAsset(id: id, kind: .photo, takenAt: day, width: 6000, height: 4000, duration: nil, location: Coordinate(lat: 37.5, lng: 127))
    }

    private func pair(_ id: String = "pair", rawIsOriginal: Bool = false) -> MockPhotoLibrary.Item {
        let picture = LibraryResource(role: rawIsOriginal ? .alternate : .original, fileName: "DSC_\(id).JPG", uti: "public.jpeg")
        let rawFile = LibraryResource(role: rawIsOriginal ? .original : .alternate, fileName: "DSC_\(id).DNG", uti: "com.adobe.raw-image")
        return MockPhotoLibrary.Item(asset: asset(id), files: rawIsOriginal ? [(rawFile, raw), (picture, jpeg)] : [(picture, jpeg), (rawFile, raw)])
    }

    private func queue(_ library: MockPhotoLibrary, _ server: FakeUploadServer) async throws -> UploadQueue {
        let queue = UploadQueue(directory: directory, library: library, server: server)
        try await queue.open()
        return queue
    }

    private func state(_ queue: UploadQueue, _ id: String = "pair") async -> UploadItem.State? {
        await queue.items.first { $0.id == id }?.state
    }

    private func recorded(_ state: UploadItem.State?) -> RecordedUpload? {
        guard case let .recorded(recorded) = state else { return nil }
        return recorded
    }

    // MARK: 두 장으로 올리기

    @Test("RAW와 JPEG를 각각 사진 한 장으로 올리고, 같은 묶음 번호와 같은 사진 앱 id로 기록해야 한다")
    func uploadsTwoPhotosInOneBundle() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])

        try await queue.run(known: KnownOriginals())

        let picture = try #require(await server.photos[jpeg.sha256])
        let rawPhoto = try #require(await server.photos[raw.sha256])
        let bundleId = try #require(picture.body.bundleId)
        #expect(rawPhoto.body.bundleId == bundleId)
        #expect(picture.body.sourceAssetId == "pair" && rawPhoto.body.sourceAssetId == "pair", "서버는 묶음이면 사진 앱 id를 꼭 받는다")
        #expect(rawPhoto.body.fileName == "DSC_pair.DNG")
        #expect(rawPhoto.body.mime == "image/x-adobe-dng")
        #expect(rawPhoto.body.takenAtOriginal == picture.body.takenAtOriginal)
        #expect(await server.objects["original/\(raw.sha256)"] == raw)
        #expect(await server.objects["thumb_sm/\(raw.sha256)"] == (await server.objects["thumb_sm/\(jpeg.sha256)"]), "RAW 쪽 썸네일은 JPEG의 것")
        #expect(await server.records == [jpeg.sha256, raw.sha256], "JPEG를 먼저 기록한다")

        let result = try #require(recorded(await state(queue)))
        #expect(result.sha256 == jpeg.sha256)
        #expect(result.raw?.sha256 == raw.sha256)
        #expect(result.isFullyBackedUp)
        #expect(await queue.items.first?.bundleId == bundleId)
    }

    @Test("사진 앱이 RAW를 원본으로 두어도 JPEG가 묶음의 첫 장이어야 한다")
    func rawAsLibraryOriginal() async throws {
        let library = MockPhotoLibrary([pair(rawIsOriginal: true)]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])

        try await queue.run(known: KnownOriginals())

        let result = try #require(recorded(await state(queue)))
        #expect(result.sha256 == jpeg.sha256)
        #expect(result.raw?.sha256 == raw.sha256)
        #expect(result.leftOut.isEmpty)
    }

    // MARK: 성공으로 치지 않는 것

    @Test("JPEG가 묶음 없이 이미 있으면 POST /uploads가 exists, POST /photos가 200이어도 올림 확인이 아니어야 한다")
    func existingOutsideBundleIsNotSuccess() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        await server.storePhoto(sha256: jpeg.sha256)
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])

        try await queue.run(known: KnownOriginals())

        #expect(await state(queue) == .notUploadable(.recordedOutsideBundle))
        #expect(await server.photos[raw.sha256] == nil, "JPEG가 묶이지 않으면 RAW를 혼자 기록하지 않는다")
        #expect(await queue.summary.recorded == 0)
    }

    @Test("RAW가 다른 묶음 번호로 이미 있으면 JPEG가 기록돼도 올림 확인이 아니어야 한다")
    func rawInAnotherBundleIsNotSuccess() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        await server.storePhoto(sha256: raw.sha256, bundleId: "someone-else")
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])

        try await queue.run(known: KnownOriginals())

        #expect(await state(queue) == .notUploadable(.recordedOutsideBundle))
        #expect(await queue.items.first?.canRetryStopped == true)
    }

    @Test("서버가 409 bundle_mismatch로 거절하면 올림 확인이 아니고 같은 번호로 다시 보내지 않아야 한다")
    func bundleMismatch() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        await server.rejectBundles()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])

        try await queue.run(known: KnownOriginals())

        #expect(await state(queue) == .notUploadable(.bundleMismatch))
        #expect(await queue.items.first?.canRetryStopped == false)
    }

    // MARK: 중간에 멈춘 뒤

    @Test("JPEG만 기록되고 RAW에서 멈추면 실패로 남고, 다시 시도하면 같은 번호로 RAW가 붙고 건너뛴 중복으로 세지 않아야 한다")
    func resumesRawWithSameBundle() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])
        // 두 번째 기록(RAW)이 끊긴다.
        await server.failRecordsAfter(1)

        try await queue.run(known: KnownOriginals())
        guard case .failed(.unreachable, _?) = await state(queue) else { Issue.record("실패로 남지 않음: \(String(describing: await state(queue)))"); return }
        let bundleId = try #require(await server.photos[jpeg.sha256]?.body.bundleId)

        try await queue.retryFailed()
        try await queue.run(known: KnownOriginals())

        #expect(recorded(await state(queue))?.raw?.sha256 == raw.sha256)
        #expect(await server.photos[raw.sha256]?.body.bundleId == bundleId)
        // 다시 시도할 때 JPEG는 서버에 있어 exists지만, 이 사진이 올린 반쪽이라 중복이 아니다.
        #expect(recorded(await state(queue))?.wasDuplicate == false)
    }

    @Test("JPEG만 기록된 뒤 사진 앱에서 다시 꺼내도 이미 가져온 사진으로 건너뛰지 않고 같은 번호로 RAW를 올려야 한다")
    func rereadDoesNotSkipHalfRecordedPair() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])
        // RAW 원본의 PUT이 400(바뀐 파일)이라 사진 앱에서 다시 꺼낸다. JPEG는 PUT 셋(썸네일 둘, 원본) 뒤에 기록된다.
        await server.overridePuts([nil, nil, nil, nil, nil, 400])

        try await queue.run(known: KnownOriginals())
        let bundleId = try #require(await server.photos[jpeg.sha256]?.body.bundleId)
        try await queue.retryFailed()
        // 다음 run에는 서버 목록에 JPEG가 있어 사진 앱 id와 JPEG 해시를 안다.
        try await queue.run(known: KnownOriginals(assetIds: ["pair"], hashes: [jpeg.sha256]))

        let result = try #require(recorded(await state(queue)))
        #expect(result.raw?.sha256 == raw.sha256)
        #expect(await server.photos[raw.sha256]?.body.bundleId == bundleId)
    }

    @Test("2판 큐에서 짝 파일을 빼 두고 꺼낸 사진은 다시 꺼내야 한다. 짝 없는 사진과 끝난 사진은 그대로다")
    func migratesVersion2Pairs() {
        let photo = NewPhoto(
            sha256: "aa", md5: "", fileName: "x.jpg", mime: "image/jpeg", bytes: 1, width: 1, height: 1, durationMs: nil,
            kind: .photo, takenAtOriginal: day, tzOffset: 0, lat: nil, lng: nil, sourceAssetId: "x"
        )
        let prepared = { (leftOut: [LibraryResource.Role]) in
            PreparedUpload(folder: "f", original: "0.jpg", thumbSmall: "s.jpg", thumbLarge: "l.jpg", photo: photo, leftOut: leftOut)
        }
        let done = UploadItem.State.recorded(RecordedUpload(photoId: "p", sha256: "aa", wasDuplicate: false, inTrash: false, leftOut: [.alternate]))
        let items = [
            UploadItem(asset: asset("pair"), state: .prepared(prepared([.alternate]))),
            UploadItem(asset: asset("failedPair"), state: .failed(.unreachable, prepared: prepared([.alternate]))),
            UploadItem(asset: asset("single"), state: .prepared(prepared([]))),
            UploadItem(asset: asset("done"), state: done),
        ]
        let migrated = UploadQueue.migrated(fromVersion2: items).map(\.state)
        #expect(migrated == [.waiting, .failed(.unreachable, prepared: nil), .prepared(prepared([])), done])
    }

    @Test("올릴 수 없는 사진에 묶음이 있으면, 치운 뒤 남은 한 장을 올리지 않는다고 알려야 한다")
    func stoppedBundleExplanation() {
        let single = UploadItem(asset: asset("single"), state: .notUploadable(.keepsMismatching))
        let bundled = UploadItem(asset: asset("pair"), state: .notUploadable(.recordedOutsideBundle), bundleId: "b")

        #expect([single].stoppedExplanation == "사진 앱의 사진은 그대로예요. 치우면 새 사진으로 다시 세요")
        #expect([single, bundled].stoppedExplanation.hasSuffix("치우면 남은 한 장은 올리지 않아요"))
    }

    // MARK: 사진 앱에서 지우기

    @Test("묶음은 JPEG와 RAW가 모두 서버의 휴지통 밖에 있어야 지울 수 있다. 하나만 보면 RAW가 없는데 폰의 사진을 지운다")
    func deletionNeedsBothPhotos() async throws {
        let library = MockPhotoLibrary([pair()]), server = FakeUploadServer()
        let queue = try await queue(library, server)
        try await queue.add([asset("pair")])
        try await queue.run(known: KnownOriginals())
        let items = await queue.items

        func target() async -> LibraryDeletionTarget {
            let stored = await server.photos.values
            let photos = stored.filter { $0.deletedAt == nil }.map { stored in
                Photo(
                    id: stored.id, folderId: stored.folderId, sha256: stored.body.sha256, r2Key: "", thumbSmKey: "", thumbLgKey: "",
                    mime: stored.body.mime, bytes: stored.body.bytes, width: 1, height: 1, durationMs: nil, kind: stored.body.kind,
                    liveVideoKey: nil, bundleId: stored.body.bundleId, favorite: false, filmStock: nil, rollNo: nil,
                    takenAtOriginal: day, takenAtOverride: nil, tzOffset: 540, lat: nil, lng: nil, locationOverride: nil,
                    placeName: nil, source: .photoLibrary, sourceAssetId: stored.body.sourceAssetId, fileName: stored.body.fileName,
                    importedAt: day, exifJson: nil, deletedAt: nil
                )
            }
            return LibraryDeletionTarget(
                ids: ["pair"], items: items, library: [asset("pair")],
                server: .init(photos: photos, trashedAssetIds: Set(stored.filter { $0.deletedAt != nil }.compactMap(\.body.sourceAssetId)))
            )
        }

        #expect(await target().ids == ["pair"])

        await server.trash(sha256: raw.sha256)
        #expect(await target().kept == ["pair": .inAppTrash], "RAW만 휴지통에 있어도 지우지 않는다")

        await server.forgetPhoto(sha256: raw.sha256)
        #expect(await target().kept == ["pair": .rawMissing], "RAW를 완전히 지웠으면 JPEG가 있어도 지우지 않는다")
    }
}
