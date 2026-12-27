import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// "새 사진으로 저장"이 큐에서 올라가는 길(docs/PHOTO_EDIT.md 5절, 7절 조각 6).
/// 사진을 잃거나 다른 사진에 붙는 문제라 끊김, 답 잃음, 다른 `edit_save_id`를 하나씩 본다. 그림은 코드로 그린 JPEG다.
@Suite(.timeLimit(.minutes(1)))
struct EditCopyQueueTests {
    private let directory = URL.temporaryDirectory.appending(path: "edit-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let work = URL.temporaryDirectory.appending(path: "edit-copy-work-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func queue(_ server: FakeUploadServer) async throws -> UploadQueue {
        let queue = UploadQueue(directory: directory, library: MockPhotoLibrary([]), server: server)
        try await queue.open()
        return queue
    }

    /// 그린 파일 셋이 든 폴더와 그 사본. 바탕 사진은 "base-1"이다.
    private func copy(_ seed: Int = 0, tags: [String] = ["tag-a", "tag-b"]) throws -> (folder: URL, copy: EditCopy) {
        let id = UUID().uuidString.lowercased()
        let folder = work.appending(path: id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = imageData(.jpeg, width: 300 + seed, height: 200, hasLocation: false)
        try data.write(to: folder.appending(path: "original.jpg"))
        try imageData(.jpeg, width: 30, height: 20, hasLocation: false).write(to: folder.appending(path: "thumb_sm.jpg"))
        try imageData(.jpeg, width: 60, height: 40, hasLocation: false).write(to: folder.appending(path: "thumb_lg.jpg"))
        var photo = NewPhoto(
            sha256: data.sha256, md5: data.md5, fileName: "IMG_0001.JPG", mime: "image/jpeg", bytes: data.count,
            width: 300 + seed, height: 200, durationMs: nil, kind: .photo, takenAtOriginal: day, tzOffset: 540,
            lat: 37.5, lng: 127, sourceAssetId: nil
        )
        photo.folderId = "folder-trip"
        photo.editedFromId = "base-1"
        photo.editSaveId = id
        let copy = EditCopy(
            id: id, basePhotoId: "base-1", folder: id, original: "original.jpg", thumbSmall: "thumb_sm.jpg",
            thumbLarge: "thumb_lg.jpg", photo: photo, tagBatches: EditCopy.batches(of: tags), state: .prepared
        )
        return (folder, copy)
    }

    private func state(_ queue: UploadQueue, _ id: EditCopy.ID) async -> EditCopy.State? {
        await queue.copies.first { $0.id == id }?.state
    }

    private var leftovers: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "files").path)) ?? []
    }

    @Test func recordsTheCopyAndMovesTagsWithoutTouchingLibraryItems() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        #expect(leftovers == [copy.folder], "큐에 넣으면 파일이 큐 폴더로 옮겨진다")

        try await queue.run(known: KnownOriginals())

        let stored = try #require(await server.stored(sha256: copy.photo.sha256))
        #expect(await state(queue, copy.id) == .saved(photoId: stored.id))
        #expect(stored.body.editSaveId == copy.id)
        #expect(stored.body.editedFromId == "base-1")
        #expect(stored.body.sourceAssetId == nil, "사진 앱의 id가 없어 사진 앱에서 지우기 대상이 되지 않는다")
        #expect(stored.folderId == "folder-trip")
        #expect(await server.tagsByPhoto[stored.id] == ["tag-a", "tag-b"])
        #expect(await server.tagRequests.map(\.changeId) == copy.tagBatches.map(\.changeId))
        #expect(await queue.items.isEmpty, "사진 앱의 사진 목록(지우기의 근거)에 들어가지 않는다")
        #expect(leftovers.isEmpty, "올린 뒤에는 그린 파일을 지운다")
    }

    /// 끝난 기준: 큐에 넣은 뒤 앱이 꺼지거나 끊겨도 이어 올린다. 올라가기 전에는 파일을 지우지 않는다.
    @Test func resumesAfterTheAppQuitsAndKeepsFilesUntilRecorded() async throws {
        let server = FakeUploadServer()
        let (folder, copy) = try copy()
        do {
            let first = try await queue(server)
            try await first.addCopy(copy, from: folder)
            await server.failUploadRequests(1)
            // 뒤에서 깨어난 짧은 시간에 끊겼다. 실패로 남기지 않고 다음으로 미룬다.
            await #expect(throws: UploadQueue.QueueError.deferredToForeground) {
                try await first.run(known: KnownOriginals(), isInBackground: { true })
            }
            #expect(await state(first, copy.id) == .prepared)
        }
        #expect(leftovers == [copy.folder], "올라가기 전에는 파일이 남는다")

        // 앱을 다시 켠 것처럼 같은 폴더로 새 큐를 연다.
        let reopened = try await queue(server)
        #expect(await reopened.copies.map(\.id) == [copy.id])
        #expect(leftovers == [copy.folder], "다시 열 때 사본이 가리키는 폴더는 치우지 않는다")
        try await reopened.run(known: KnownOriginals())
        #expect(await server.stored(sha256: copy.photo.sha256) != nil)
        if case .saved = await state(reopened, copy.id) {} else { Issue.record("이어 올려 끝까지 저장한다") }
    }

    @Test func failureInForegroundKeepsFilesAndRetries() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        await server.failUploadRequests(1)
        try await queue.run(known: KnownOriginals())
        #expect(await state(queue, copy.id) == .failed(.unreachable))
        #expect(leftovers == [copy.folder])
        #expect(try await queue.removeCopy(copy.id) == false, "끝나지 않은 사본은 치우지 않는다")

        #expect(try await queue.retryCopy(copy.id))
        try await queue.run(known: KnownOriginals())
        if case .saved = await state(queue, copy.id) {} else { Issue.record("다시 시도하면 올라간다") }
    }

    /// 끝난 기준: 201의 답을 잃고 다시 보내 200을 받아도 `edit_save_id`가 같으면 태그를 옮긴다.
    @Test func lostReplyStillMovesTagsWhenTheSaveIdMatches() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        await server.loseNextRecordReply()
        try await queue.run(known: KnownOriginals())
        #expect(await state(queue, copy.id) == .failed(.unreachable))
        let made = try #require(await server.stored(sha256: copy.photo.sha256), "서버에는 이미 기록됐다")
        #expect(await server.tagRequests.isEmpty)

        try await queue.retryCopy(copy.id)
        try await queue.run(known: KnownOriginals())
        #expect(await state(queue, copy.id) == .saved(photoId: made.id))
        #expect(await server.tagsByPhoto[made.id] == ["tag-a", "tag-b"], "200이어도 이 저장으로 만든 사진이라 태그를 옮긴다")
        #expect(await server.records.count == 2)
    }

    /// 끝난 기준: 받은 사진의 `edit_save_id`가 다르면 아무것도 쓰지 않고, 휴지통에 있는지 알린다.
    @Test(arguments: [false, true]) @MainActor
    func differentSaveIdWritesNothing(inTrash: Bool) async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        await server.storePhoto(sha256: copy.photo.sha256, deletedAt: inTrash ? day : nil, editSaveId: UUID().uuidString.lowercased())
        await server.storeObject("original/\(copy.photo.sha256)", try Data(contentsOf: folder.appending(path: "original.jpg")))
        try await queue.addCopy(copy, from: folder)
        try await queue.run(known: KnownOriginals())

        let existing = try #require(await server.stored(sha256: copy.photo.sha256))
        #expect(await state(queue, copy.id) == .existing(photoId: existing.id, inTrash: inTrash))
        #expect(await server.tagRequests.isEmpty, "전부터 있던 사진에는 태그를 붙이지 않는다")
        let notice = EditCopies.notice(for: try #require(await queue.copies.first))
        #expect(notice.message == (inTrash ? "휴지통에 같은 사진이 있어요" : "이미 같은 사진이 있어요"))
        #expect(!notice.expires, "아무것도 저장하지 않은 결과는 닫을 때까지 남는다")
        #expect(leftovers.isEmpty)
        #expect(try await queue.removeCopy(copy.id))
        #expect(await queue.copies.isEmpty)
    }

    @Test func emptySaveIdOnTheServerIsAnotherPhoto() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        await server.storePhoto(sha256: copy.photo.sha256)
        await server.storeObject("original/\(copy.photo.sha256)", try Data(contentsOf: folder.appending(path: "original.jpg")))
        try await queue.addCopy(copy, from: folder)
        try await queue.run(known: KnownOriginals())
        if case .existing = await state(queue, copy.id) {} else { Issue.record("사진 앱에서 올린 같은 사진은 다른 사진이다") }
        #expect(await server.tagRequests.isEmpty)
    }

    @Test @MainActor func tagsResumeWithTheSameChangeIdAndSkipDeletedTags() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let tags = (0..<25).map { "tag-\($0)" }
        let (folder, copy) = try copy(tags: tags)
        #expect(copy.tagBatches.map(\.tagIds.count) == [20, 5], "서버는 한 요청에 20개까지 받는다")
        try await queue.addCopy(copy, from: folder)
        await server.failTagRequests(1)
        await server.removeTags(["tag-21"])

        await #expect(throws: UploadQueue.QueueError.deferredToForeground) { try await queue.run(known: KnownOriginals()) }
        let photoId = try #require(await server.stored(sha256: copy.photo.sha256)?.id)
        #expect(await state(queue, copy.id) == .recorded(photoId: photoId), "답을 못 받은 태그는 남겨 두고 다음에 한다")

        try await queue.run(known: KnownOriginals())
        let requests = await server.tagRequests
        #expect(requests[0].changeId == requests[1].changeId, "다시 보낼 때 같은 변경 id다")
        #expect(requests[2].changeId == copy.tagBatches[1].changeId)
        #expect(requests[3].changeId != copy.tagBatches[1].changeId, "없어진 태그를 빼 본문이 바뀌면 새 변경 id다")
        #expect(requests[3].tagIds == ["tag-20", "tag-22", "tag-23", "tag-24"])
        #expect(await server.tagsByPhoto[photoId] == Set(tags).subtracting(["tag-21"]))
        let finished = try #require(await queue.copies.first)
        #expect(finished.state == .saved(photoId: photoId))
        #expect(finished.tagsDropped)
        #expect(EditCopies.notice(for: finished).message == "새 사진으로 저장했어요. 없어진 태그는 빼고 옮겼어요")
    }

    /// 서버가 잠깐 아픈 것(5xx, 429)은 태그가 없어진 것이 아니다. 빼지 않고 다음 run에 같은 변경 id로 붙인다.
    @Test(arguments: [
        APIError.server(status: 500, code: "internal"), APIError.invalidResponse(status: 503), APIError.server(status: 429, code: "rate_limited"),
    ])
    @MainActor
    func serverHiccupKeepsTagsForTheNextRun(error: APIError) async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        await server.failTagRequests(1, with: error)

        await #expect(throws: UploadQueue.QueueError.deferredToForeground) { try await queue.run(known: KnownOriginals()) }
        let photoId = try #require(await server.stored(sha256: copy.photo.sha256)?.id)
        #expect(await state(queue, copy.id) == .recorded(photoId: photoId))
        #expect(await server.tagRequests.count == 1, "미룬 사본은 같은 run에서 다시 보내지 않는다")

        try await queue.run(known: KnownOriginals())
        let requests = await server.tagRequests
        #expect(requests.map(\.changeId) == [copy.tagBatches[0].changeId, copy.tagBatches[0].changeId])
        #expect(await server.tagsByPhoto[photoId] == ["tag-a", "tag-b"])
        let finished = try #require(await queue.copies.first)
        #expect(finished.state == .saved(photoId: photoId) && !finished.tagsDropped)
        #expect(EditCopies.notice(for: finished).message == "새 사진으로 저장했어요")
    }

    /// 4xx 거절은 다시 보내도 같아서 태그만 빼고 저장을 끝낸다.
    @Test func rejectionDropsTheTagsAndFinishes() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        await server.failTagRequests(1, with: APIError.server(status: 409, code: "photo_purging"))
        try await queue.run(known: KnownOriginals())
        let finished = try #require(await queue.copies.first)
        if case .saved = finished.state {} else { Issue.record("사진은 기록됐으니 저장을 끝낸다") }
        #expect(finished.tagsDropped && finished.tagBatches.isEmpty)
        #expect(await server.tagRequests.count == 1)
    }

    @Test func lostFilesAskToEditAgain() async throws {
        let server = FakeUploadServer()
        let queue = try await queue(server)
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        try FileManager.default.removeItem(at: directory.appending(path: "files/\(copy.folder)/original.jpg"))
        try await queue.run(known: KnownOriginals())
        #expect(await state(queue, copy.id) == .filesLost)
        #expect(await server.records.isEmpty)
    }

    @Test func version3StoreOpensWithoutCopies() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(#"{"version":3,"items":[]}"#.utf8).write(to: directory.appending(path: "queue.json"))
        let queue = try await queue(FakeUploadServer())
        #expect(await queue.copies.isEmpty)
        let saved = try String(contentsOf: directory.appending(path: "queue.json"), encoding: .utf8)
        #expect(saved.contains(#""version":4"#), "판을 올려 옛 빌드가 사본을 모른 채 덮어쓰지 않게 한다")
    }

    @Test func addingTheSameSaveTwiceIsRefused() async throws {
        let queue = try await queue(FakeUploadServer())
        let (folder, copy) = try copy()
        try await queue.addCopy(copy, from: folder)
        let again = work.appending(path: "again", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: again, withIntermediateDirectories: true)
        await #expect(throws: UploadQueue.CopyError.duplicate) { try await queue.addCopy(copy, from: again) }
    }
}

/// 새 원본을 그리는 일. 그림은 `PhotoEdit.applied(to:pixels:)` 하나로 그리고, 원본 해상도 그대로다.
@Suite(.timeLimit(.minutes(1)))
struct EditCopyMakerTests {
    private let work = URL.temporaryDirectory.appending(path: "edit-copy-maker-\(UUID().uuidString)", directoryHint: .isDirectory)

    /// 세로로 찍어 EXIF 방향이 6(시계 방향 90도)인 400×300 JPEG. 방향을 적용하면 300×400이다.
    private func turnedJPEG() throws -> Data {
        let data = NSMutableData()
        let context = CGContext(
            data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:10:02 14:37:20"],
        ] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func base(_ data: Data, mime: String = "image/jpeg", fileName: String = "IMG_4021.JPG") -> Photo {
        var photo = Photo.exported("base-1", data: data, mime: mime, folderId: "folder-trip", fileName: fileName, width: 300, height: 400)
        photo.takenAtOverride = Date(timeIntervalSince1970: 1_790_000_000)
        photo.locationOverride = Coordinate(lat: 33.4, lng: 126.5)
        photo.placeName = "애월"
        photo.placeDetail = "애월읍 · 제주"
        photo.favorite = true
        photo.editJson = #"{"v":1,"turns":2}"#
        return photo
    }

    @Test func drawsAtFullSizeWithTheEditAndCopiesTheBaseValues() async throws {
        let data = try turnedJPEG()
        let base = base(data)
        var edit = PhotoEdit()
        edit.turns = 1
        edit.crop = PhotoEdit.Crop(x: 0, y: 0, w: 0.5, h: 1)
        let (folder, copy) = try await EditCopyMaker.make(
            base: base, edit: edit, tagIds: ["tag-a"], saveId: "11111111-2222-4333-8444-555555555555",
            originals: TestOriginals(data: [base.id: data]), in: work
        )

        let original = folder.appending(path: copy.original)
        let source = try #require(CGImageSourceCreateWithURL(original as CFURL, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        // 방향 적용 300×400 → 90도 돌려 400×300 → 왼쪽 절반 200×300. 줄이지 않는다.
        #expect(properties[kCGImagePropertyPixelWidth] as? Int == 200)
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 300)
        #expect(properties[kCGImagePropertyOrientation] as? Int ?? 1 == 1, "이미 돌려 그렸으니 방향은 그대로다")
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2026:10:02 14:37:20", "원본의 EXIF를 옮긴다")
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: copy.thumbSmall).path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "base").path), "받은 원본은 그린 뒤 지운다")

        let photo = copy.photo
        #expect(photo.sha256 == (try Data(contentsOf: original)).sha256)
        #expect((photo.width, photo.height) == (200, 300))
        #expect(photo.fileName == "IMG_4021.JPG" && photo.mime == "image/jpeg")
        #expect(photo.kind == .photo && photo.sourceAssetId == nil && photo.source == .photoLibrary)
        #expect(photo.folderId == "folder-trip")
        #expect(photo.takenAtOriginal == base.takenAtOriginal && photo.takenAtOverride == base.takenAtOverride)
        #expect(photo.tzOffset == base.tzOffset && photo.locationOverride == base.locationOverride)
        #expect(photo.placeName == "애월" && photo.placeDetail == "애월읍 · 제주")
        #expect(photo.editedFromId == "base-1" && photo.editSaveId == copy.id && copy.basePhotoId == "base-1")
        #expect(copy.tagBatches.map(\.tagIds) == [["tag-a"]])
    }

    @Test func heicStaysHeic() async throws {
        let data = imageData(.heic, width: 120, height: 80, hasLocation: false)
        let base = base(data, mime: "image/heic", fileName: "IMG_4022.HEIC")
        let (_, copy) = try await EditCopyMaker.make(
            base: base, edit: PhotoEdit(), tagIds: [], saveId: UUID().uuidString.lowercased(),
            originals: TestOriginals(data: [base.id: data]), in: work
        )
        #expect(copy.photo.mime == "image/heic" && copy.photo.fileName == "IMG_4022.HEIC")
        #expect(copy.tagBatches.isEmpty)
    }

    @Test func otherFormatsBecomeJPEGWithTheirOwnExtension() async throws {
        let data = imageData(.png, width: 120, height: 80, hasLocation: false)
        let base = base(data, mime: "image/png", fileName: "Screenshot.PNG")
        let (_, copy) = try await EditCopyMaker.make(
            base: base, edit: PhotoEdit(), tagIds: [], saveId: UUID().uuidString.lowercased(),
            originals: TestOriginals(data: [base.id: data]), in: work
        )
        #expect(copy.photo.mime == "image/jpeg" && copy.photo.fileName == "Screenshot.JPEG")
    }

    /// 그리다 앱이 꺼져 남은 폴더는 켤 때 지우고, 이번에 켠 뒤 그리는 폴더는 남긴다.
    @Test func leftoversFromEarlierLaunchesAreRemoved() throws {
        let root = work.appending(path: "edit-copies", directoryHint: .isDirectory)
        let current = root.appending(path: "this-launch", directoryHint: .isDirectory)
        for folder in [current.appending(path: "drawing"), root.appending(path: "last-launch/half-drawn"), root.appending(path: "older-build-save")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([1]).write(to: folder.appending(path: "base"))
        }

        EditCopies.removeLeftovers(in: root, keeping: current)
        EditCopies.removeLeftovers(in: root, keeping: current)

        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["this-launch"])
        #expect(FileManager.default.fileExists(atPath: current.appending(path: "drawing/base").path), "그리는 중인 파일은 그대로다")
        #expect(EditCopies.workDirectory.deletingLastPathComponent().standardizedFileURL == EditCopies.workRoot.standardizedFileURL)
    }

    /// 색 보정은 표의 색 공간(sRGB)으로 그린다. 원본의 Display P3로 적으면 색이 틀어진다(PHOTO_EDIT.md 4-4).
    @Test(arguments: [false, true])
    func colorEditIsWrittenInSRGB(changesColor: Bool) async throws {
        let data = imageData(.jpeg, width: 120, height: 80, hasLocation: false)
        let base = base(data)
        var edit = PhotoEdit()
        if changesColor { edit.color[PhotoColor.Item.saturation.rawValue] = 50 } else { edit.turns = 1 }
        let (folder, copy) = try await EditCopyMaker.make(
            base: base, edit: edit, tagIds: [], saveId: UUID().uuidString.lowercased(),
            originals: TestOriginals(data: [base.id: data]), in: work
        )
        let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: copy.original) as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let expected = changesColor ? CGColorSpace.sRGB : CGColorSpace.displayP3
        #expect(image.colorSpace?.name == expected)
    }

    @Test func damagedOriginalMakesNothing() async throws {
        let data = try turnedJPEG()
        let base = base(data)
        await #expect(throws: EditCopyError.originalDamaged) {
            try await EditCopyMaker.make(
                base: base, edit: PhotoEdit(), tagIds: [], saveId: "damaged",
                originals: TestOriginals(data: [base.id: data + Data([0])]), in: work
            )
        }
        #expect(!FileManager.default.fileExists(atPath: work.appending(path: "damaged").path), "실패하면 만든 폴더를 지운다")
    }
}

/// 사본을 받아 두기만 하는 큐.
private actor RecordingCopies: EditCopies.Backend {
    private(set) var added: [EditCopy] = []

    func add(_ copy: EditCopy, from folder: URL) throws {
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: copy.original).path))
        try? FileManager.default.removeItem(at: folder)
        added.append(copy)
    }

    func copies() -> [EditCopy] { added }
    func retry(_ id: EditCopy.ID) {}
    func remove(_ id: EditCopy.ID) {}
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct EditCopySaveTests {
    let base: MockPhotoRepository

    init() throws { base = MockPhotoRepository(library: try .load()) }

    /// 끝난 기준: 바탕 사진은 바뀌지 않는다. 편집 화면이 들어올 때의 사진 id로만 만든다.
    @Test func savingAsNewLeavesTheBasePhotoAlone() async throws {
        let backend = RecordingCopies()
        let copies = EditCopies(repository: base, backend: backend)
        let editor = PhotoEditor(repository: base)
        let opened = try await base.photo(id: "photo-02")
        let session = try #require(PhotoEditSession(photo: opened, editor: editor))
        let tagsBefore = try await base.photoTags().filter { $0.photoId == "photo-02" }.map(\.tagId).sorted()

        session.turn()
        #expect(await session.saveAsNew(with: copies))

        let after = try await base.photo(id: "photo-02")
        #expect(after.editJson == opened.editJson, "바탕 사진의 편집은 그대로다")
        #expect(after.takenAt == opened.takenAt && after.folderId == opened.folderId)
        #expect(editor.batchChanges.isEmpty, "바탕 사진에 쓴 변경이 없다")
        let copy = try #require(await backend.added.first)
        #expect(copy.basePhotoId == "photo-02" && copy.photo.editedFromId == "photo-02")
        #expect(copy.tagBatches.flatMap(\.tagIds) == tagsBefore)
        #expect(copies.notices.map(\.message) == ["새 사진으로 저장하는 중이에요"])
    }

    @Test func trashedBaseIsNotSaved() async throws {
        let backend = RecordingCopies()
        let copies = EditCopies(repository: base, backend: backend)
        let opened = try await base.photo(id: "photo-02")
        _ = try await base.trashPhotos(["photo-02"], confirmedCount: nil, changeId: PhotoChange.newId())
        let session = try #require(PhotoEditSession(photo: opened, editor: PhotoEditor(repository: base)))
        session.turn()
        #expect(await session.saveAsNew(with: copies) == false)
        #expect(session.state == .failed("휴지통에 들어간 사진이라 새 사진으로 저장하지 않았어요"))
        #expect(await backend.added.isEmpty)
    }
}
