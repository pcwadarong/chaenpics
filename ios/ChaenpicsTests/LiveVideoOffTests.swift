import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// 라이브 포토의 영상만 끄고 다시 켜기(api/README "영상 끄기"). 끈 사진은 보통 사진으로 보이고 30일 동안 다시 켤 수 있다.
@MainActor
struct LiveVideoOffTests {
    private let library: MockLibrary
    private let base: MockPhotoRepository
    /// 목데이터의 라이브 포토.
    private let liveId = "photo-03"

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func form(_ isOn: Bool, _ editor: PhotoEditor) async throws -> BatchForm {
        BatchForm(target: BatchTarget(action: .liveVideo(isOn), photos: [try await base.photo(id: liveId)]), editor: editor)
    }

    @Test("라이브를 끄면 사진 화면과 그리드에서 LIVE와 재생 없이 보통 사진으로 보이고, 되돌리면 라이브로 돌아와야 한다")
    func offShowsPlainPhotoAndUndoBringsItBack() async throws {
        let editor = PhotoEditor(repository: base)
        let screen = PhotoLibrary.loader(repository: base, editor: editor)
        await screen.load()
        let key = try await base.photo(id: liveId).liveVideoKey
        #expect(screen.value?.info(of: liveId)?.photo.badgeText == "LIVE")

        let form = try await form(false, editor)
        #expect(form.target.title == "라이브 끄기" && form.target.confirmTitle == "1장 라이브 끄기")
        #expect(form.target.detail == "고른 사진 1장의 짧은 영상만 꺼요. 사진은 그대로 남아요. 30일 안에는 다시 켤 수 있고, 그 뒤에는 영상이 지워져요")
        #expect(await form.save())
        screen.applySavedEdits()

        let off = try #require(screen.value?.info(of: liveId)?.photo)
        #expect(off.kind == .photo && !off.hasLiveVideo && off.badgeText == nil && off.canTurnLiveVideoOn)
        #expect(try await base.allPhotos().first { $0.id == liveId } == off, "화면의 값이 저장소와 같다")
        let change = try #require(editor.batchChanges.last)
        #expect(change.summary == "사진 1장의 라이브를 껐어요. 30일 안에 다시 켤 수 있어요")
        #expect(change.undoTitle == "라이브 끄기 되돌리기" && change.undoDetail == "사진 1장의 라이브를 다시 켜요")

        try await editor.undo(change)
        screen.applySavedEdits()
        let back = try #require(screen.value?.info(of: liveId)?.photo)
        #expect(back.kind == .live && back.liveVideoKey == key && back.liveVideoOffAt == nil && back.badgeText == "LIVE")
        #expect(editor.batchChanges.isEmpty)
    }

    @Test("끈 사진을 다시 켜면 라이브로 돌아오고, 켜기를 되돌리면 예전 시각이 아니라 지금부터 30일을 다시 세야 한다")
    func turnOnAgainAndUndoRestartsThirtyDays() async throws {
        let clock = TestClock(try Date("2026-12-01T00:00:00Z", strategy: .iso8601))
        let base = MockPhotoRepository(library: library, now: { [clock] in clock.now })
        let editor = PhotoEditor(repository: base)
        let photo = { try await base.photo(id: self.liveId) }
        #expect(await BatchForm(target: BatchTarget(action: .liveVideo(false), photos: [try await photo()]), editor: editor).save())
        clock.advance(20 * 86_400)

        let on = BatchForm(target: BatchTarget(action: .liveVideo(true), photos: [try await photo()]), editor: editor)
        #expect(on.target.title == "라이브 다시 켜기" && on.target.confirmTitle == "1장 라이브 다시 켜기")
        #expect(await on.save())
        #expect(try await photo().hasLiveVideo)

        let change = try #require(editor.batchChanges.last)
        #expect(change.undoDetail == "사진 1장의 라이브를 다시 꺼요. 영상은 지금부터 30일이 지나면 지워져요")
        try await editor.undo(change)
        #expect(try await photo().liveVideoOffAt == clock.now)
        #expect(try await photo().liveVideoDaysLeft(at: clock.now) == 30)
    }

    @Test("끈 지 30일이 넘어 영상이 지워졌으면, 다시 켜기는 거짓 성공 없이 알리고 다시 누를 수 없어야 한다")
    func erasedVideoCannotBeTurnedOn() async throws {
        let repository = CountingLiveRepository(base: base)
        let editor = PhotoEditor(repository: repository)
        #expect(await BatchForm(target: BatchTarget(action: .liveVideo(false), photos: [try await base.photo(id: liveId)]), editor: editor).save())
        let screen = PhotoLibrary.loader(repository: base, editor: editor)
        await screen.load()
        let on = try await form(true, editor)
        // 확인한 뒤에 영상이 지워진다. 앱이 다시 읽기 전이라 서버만 안다.
        await base.eraseLiveVideos([liveId])
        await repository.skipCheck()

        #expect(await on.save() == false)
        #expect(on.errorMessage == "영상이 이미 지워졌어요. 다시 켤 수 없어요")
        #expect(!on.hasPhotosToChange && !on.isConfirming, "다시 눌러도 같으니 확인 버튼을 없앤다")
        #expect(await on.save() == false)
        #expect(await repository.liveRequests == 2, "끄기 한 번과 켜기 한 번만 보냈다")
        screen.applySavedEdits()
        let erased = try #require(screen.value?.info(of: liveId)?.photo)
        #expect(!erased.hasLiveVideo && !erased.canTurnLiveVideoOn, "라이브 칸이 사라진다")
    }

    @Test("확인하는 사이에 영상이 지워진 것을 다시 읽어 알았으면, 보내지 않고 지워졌다고 알려야 한다")
    func erasedBeforeSendingIsNotSent() async throws {
        let editor = PhotoEditor(repository: base)
        #expect(await BatchForm(target: BatchTarget(action: .liveVideo(false), photos: [try await base.photo(id: liveId)]), editor: editor).save())
        let on = try await form(true, editor)
        await base.eraseLiveVideos([liveId])

        #expect(await on.save() == false)
        #expect(on.errorMessage == "영상이 이미 지워졌어요. 다시 켤 수 없어요")
        #expect(!on.hasPhotosToChange)
    }

    @Test("끄기를 되돌리려는데 영상이 지워졌으면, 되돌리지 않고 알리며 되돌리기 알림을 없애야 한다")
    func undoAfterEraseIsRefused() async throws {
        let editor = PhotoEditor(repository: base)
        #expect(await BatchForm(target: BatchTarget(action: .liveVideo(false), photos: [try await base.photo(id: liveId)]), editor: editor).save())
        let change = try #require(editor.batchChanges.last)
        await base.eraseLiveVideos([liveId])

        let undo = UndoForm(laterChange: change.laterChange)
        #expect(await undo.undo(with: { try await editor.undo(change) }, fileName: { _ in nil }) == false)
        #expect(undo.errorMessage == "영상이 이미 지워졌어요. 라이브를 다시 켤 수 없어 되돌리지 않았어요")
        #expect(!undo.canUndo)
        #expect(editor.batchChanges.isEmpty)
        #expect(try await base.photo(id: liveId).kind == .photo)
    }

    @Test("끈 영상이 지워지기까지 남은 날은 휴지통처럼 30일부터 세고, 지나면 곧 지워진다고 알려야 한다")
    func daysLeftNote() throws {
        let offAt = try Date("2026-12-01T00:00:00Z", strategy: .iso8601)
        var photo = try #require(library.photos.first { $0.id == liveId })
        #expect(photo.liveVideoNote(at: offAt) == "라이브 포토예요. 사진을 길게 누르면 짧은 영상이 나와요")
        photo.apply(PhotoEdits(liveVideo: Photo.LiveVideo(kind: .photo, key: nil, offAt: offAt)))
        #expect(photo.liveVideoNote(at: offAt) == "라이브를 껐어요. 다시 켜지 않으면 30일 뒤 영상이 지워져요")
        #expect(photo.liveVideoNote(at: offAt + 29.5 * 86_400) == "라이브를 껐어요. 다시 켜지 않으면 1일 뒤 영상이 지워져요")
        #expect(photo.liveVideoNote(at: offAt + 30 * 86_400 + 1) == "라이브를 껐어요. 다시 켜지 않으면 곧 영상이 지워져요")
    }
}

/// 끈 사진을 사진 앱에서 지울 때와 다시 올릴 때. 폰의 영상을 잃지 않는지 본다.
struct LiveVideoOffLibraryTests {
    private let day = Date(timeIntervalSince1970: 1_790_000_000)

    @Test("라이브를 끈 사진은 영상이 아직 서버에 있어도 30일 뒤 지워지므로, 폰의 라이브 포토를 지우지 않아야 한다")
    func offPhotoKeepsLibraryOriginal() {
        let asset = { (id: String) in LibraryAsset(id: id, kind: .live, takenAt: day, width: 64, height: 48, duration: nil) }
        let recorded = { (id: String) in
            UploadItem(asset: asset(id), state: .recorded(RecordedUpload(photoId: "p-\(id)", sha256: id, wasDuplicate: false, inTrash: false, leftOut: [])))
        }
        // 서버는 끈 사진과 영상을 지운 사진을 모두 영상 키 없는 보통 사진으로 준다.
        let server = [("on", Photo.LiveVideo(kind: .live, key: "live/\(String(repeating: "ab", count: 32)).mov", offAt: nil)),
                      ("off", Photo.LiveVideo(kind: .photo, key: nil, offAt: day)),
                      ("erased", Photo.LiveVideo.erased)]
        let photos = server.map { id, live in
            var photo = Photo(
                id: "p-\(id)", folderId: "inbox", sha256: id, r2Key: "originals/\(id).heic", thumbSmKey: "", thumbLgKey: "",
                mime: "image/heic", bytes: 1, width: 64, height: 48, durationMs: nil, kind: .photo, liveVideoKey: nil,
                favorite: false, filmStock: nil, rollNo: nil, takenAtOriginal: day, takenAtOverride: nil, tzOffset: 540,
                lat: nil, lng: nil, locationOverride: nil, placeName: nil, source: .photoLibrary, sourceAssetId: id,
                fileName: "\(id).heic", importedAt: day, exifJson: nil, deletedAt: nil
            )
            photo.apply(PhotoEdits(liveVideo: live))
            return photo
        }
        let ids = server.map(\.0)
        let target = LibraryDeletionTarget(
            ids: ids, items: ids.map(recorded), library: ids.map(asset), server: .init(photos: photos, trashedAssetIds: [])
        )
        #expect(target.ids == ["on"])
        #expect(target.kept == ["off": .liveVideoMissing, "erased": .liveVideoMissing])
    }
}

/// 서버와 주고받는 모양.
@Suite(.timeLimit(.minutes(1)))
struct LiveVideoOffHTTPTests {
    @Test("끄기와 켜기는 사진 id와 장 수를 보내고, 끈 사진은 응답대로 보통 사진에 끈 시각을 들고 와야 한다")
    func routesAndOffPhotoDecoding() async throws {
        let offAt = "2026-12-22T01:00:00Z"
        let host = FakeServer.start { request in
            guard request.httpMethod == "POST" else { return .json(404, "{}") }
            let isOff = request.path == "/photos/live-off"
            let photo = #"{"id":"photo-03","folder_id":"folder-inbox","sha256":"aa","r2_key":"originals/aa.heic","thumb_sm_key":"s","thumb_lg_key":"l","mime":"image/heic","bytes":1,"width":1,"height":1,"duration_ms":null,"kind":"\#(isOff ? "photo" : "live")","live_video_key":\#(isOff ? "null" : "\"live/\(String(repeating: "ab", count: 32)).mov\""),"live_video_off_at":\#(isOff ? "\"\(offAt)\"" : "null"),"bundle_id":null,"favorite":false,"film_stock":null,"roll_no":null,"taken_at_original":"2026-10-02T05:37:00Z","taken_at_override":null,"tz_offset":540,"lat":null,"lng":null,"location_override":null,"place_name":null,"place_detail":null,"source":"photo_library","source_asset_id":null,"file_name":"a.heic","imported_at":"2026-10-03T00:00:00Z","exif_json":null,"deleted_at":null}"#
            return .json(200, #"{"change_id":"\#(request.json["change_id"]!)","changed_count":1,"photos":[\#(photo)]}"#)
        }
        let repository = makeRepository(host: host)

        let off = try await repository.setLiveVideo(false, of: ["photo-03"], confirmedCount: nil, changeId: PhotoChange.newId())
        let on = try await repository.setLiveVideo(true, of: ["photo-35", "photo-03"], confirmedCount: 2, changeId: PhotoChange.newId())

        let requests = FakeServer.requests(host)
        #expect(requests.map(\.path) == ["/photos/live-off", "/photos/live-on"])
        #expect(requests[1].json["photo_ids"] as? [String] == ["photo-03", "photo-35"])
        #expect(requests[1].json["confirmed_count"] as? Int == 2 && requests[0].json["confirmed_count"] == nil)
        let offPhoto = try #require(off.photos.first)
        let offDate = try Date(offAt, strategy: .iso8601)
        #expect(offPhoto.kind == .photo && offPhoto.liveVideoOffAt == offDate && offPhoto.canTurnLiveVideoOn)
        #expect(on.photos.first?.hasLiveVideo == true && on.changedCount == 1)
    }

    @Test("서버가 영상이 이미 지워졌다고 하면 그 오류로 알리고, 다시 보내지도 남겨 두지도 않아야 한다")
    func erasedIsNotResent() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .reply(409, #"{"error":"live_video_erased","photo_ids":["photo-03"]}"#) }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host)

        await #expect(throws: PhotoRepositoryError.liveVideoErased(["photo-03"])) {
            try await repository.setLiveVideo(true, of: ["photo-03"], confirmedCount: nil, changeId: PhotoChange.newId())
        }
        await #expect(throws: PhotoRepositoryError.liveVideoErased(["photo-03"])) {
            try await repository.undoChange(id: PhotoChange.newId(), confirmedCount: nil)
        }
        #expect(server.writeLog.count == 2)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: pendingStore(host: host).directory.path())) ?? []).isEmpty)
    }
}

extension LiveVideoOffHTTPTests {
    @Test("답을 받지 못한 끄기를 다시 누르면, 막지 않고 남은 변경의 id로 이어서 보내야 한다")
    func confirmingAgainReplacesPending() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .drop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, retryDelays: [])
        for _ in 0..<2 {
            await #expect(throws: APIError.self) {
                try await repository.setLiveVideo(false, of: ["photo-03"], confirmedCount: 1, changeId: PhotoChange.newId())
            }
        }
        let sent = server.writeLog
        #expect(sent.map(\.path) == ["/photos/live-off", "/photos/live-off"])
        #expect(Set(sent.compactMap { $0.json["change_id"] as? String }).count == 1, "앞의 요청이 늦게 닿아도 두 번 바뀌지 않는다")
        #expect(try await repository.sender.unsent().count == 1)
    }

    @Test("남은 끄기와 켜기는 같은 사진을 같은 쪽으로 다시 고를 때만 이어받아야 한다", arguments: ["/photos/live-off", "/photos/live-on"])
    func coversOnlySameChoice(path: String) {
        let change = { (path: String, photoIds: Set<Photo.ID>) in
            PendingChange(changeId: PhotoChange.newId(), method: .post, path: path, body: Data(), photoIds: photoIds, savedAt: .now)
        }
        let pending = change(path, ["a"])
        #expect(pending.isCovered(by: change(path, ["a"])))
        #expect(!pending.isCovered(by: change(path, ["b"])))
        #expect(!pending.isCovered(by: change(path == "/photos/live-off" ? "/photos/live-on" : "/photos/live-off", ["a"])))
    }
}

/// 끈 사진을 내보내면 사진만 들어간다.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LiveVideoOffExportTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-live-off-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test("라이브를 끈 사진을 원본으로 내보낼 때, 영상 없이 사진만 들어가고 알릴 것도 없어야 한다")
    func offPhotoExportsStillOnly() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        _ = try await repository.setLiveVideo(false, of: ["photo-03"], confirmedCount: nil, changeId: PhotoChange.newId())
        let picked = try await repository.photo(id: "photo-03")
        let form = ExportForm(photos: [picked], repository: repository, workspace: workspace)
        form.draft = ExportDraft(.init(quality: .original, packaging: .zip(keepsFolders: false), naming: .original))
        form.make()
        try await waitUntil { if case .sharing = form.phase { true } else { false } }
        guard case .sharing(let report) = form.phase else { return }

        let files = try readZip(#require(report.result.files.first))
        #expect(Set(files.keys) == ["IMG_4021.HEIC"])
        form.finishSharing(report.result.files, .completed)
    }
}

/// 테스트가 직접 옮기는 지금 시각.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ date: Date) { current = date }
    var now: Date { lock.withLock { current } }
    func advance(_ interval: TimeInterval) { lock.withLock { current += interval } }
}

/// 라이브 요청 수를 세고, 보내기 전 다시 읽기(`PhotoEditor.check`)가 지워진 영상을 보지 못하게 한 번 예전 목록을 준다.
/// 확인한 직후에 서버에서 영상이 지워진 경우를 만든다.
private actor CountingLiveRepository: PhotoRepository {
    let base: MockPhotoRepository
    private(set) var liveRequests = 0
    private var staleRead: [Photo]?

    init(base: MockPhotoRepository) { self.base = base }

    /// 다음 `allPhotos` 한 번은 영상이 지워지기 전의 값을 준다.
    func skipCheck() async {
        var photos = try! await base.allPhotos()
        for index in photos.indices where photos[index].id == "photo-03" {
            photos[index].apply(PhotoEdits(liveVideo: Photo.LiveVideo(kind: .photo, key: nil, offAt: .now)))
        }
        staleRead = photos
    }

    func setLiveVideo(_ isOn: Bool, of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        liveRequests += 1
        return try await base.setLiveVideo(isOn, of: photoIds, confirmedCount: confirmedCount, changeId: changeId)
    }
    func allPhotos() async throws -> [Photo] {
        if let staleRead {
            self.staleRead = nil
            return staleRead
        }
        return try await base.allPhotos()
    }

    func folders() async throws -> [Folder] { try await base.folders() }
    func inboxFolderId() async throws -> Folder.ID { try await base.inboxFolderId() }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder { try await base.createFolder(name: name, parentId: parentId) }
    func renameFolder(_ id: Folder.ID, to name: String) async throws -> Folder { try await base.renameFolder(id, to: name) }
    func setFolderBlogUrl(_ id: Folder.ID, to url: String?, changeId: PhotoChange.ID) async throws -> FolderBlogChange {
        try await base.setFolderBlogUrl(id, to: url, changeId: changeId)
    }
    func deleteFolder(
        _ id: Folder.ID, mode: FolderDeleteMode, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> FolderDeletion {
        try await base.deleteFolder(id, mode: mode, confirmed: confirmed, changeId: changeId)
    }
    func trashedFolders() async throws -> [TrashedFolder] { try await base.trashedFolders() }
    func restoreTrashedFolder(
        _ id: Folder.ID, confirmed: FolderCounts, changeId: PhotoChange.ID
    ) async throws -> TrashedFolderRestore {
        try await base.restoreTrashedFolder(id, confirmed: confirmed, changeId: changeId)
    }
    func clearTrashedFolder(_ id: Folder.ID) async throws { try await base.clearTrashedFolder(id) }
    func photos(in folderId: Folder.ID) async throws -> [Photo] { try await base.photos(in: folderId) }
    func photo(id: Photo.ID) async throws -> Photo { try await base.photo(id: id) }
    func memos() async throws -> [Memo] { try await base.memos() }
    func tags() async throws -> [Chaenpics.Tag] { try await base.tags() }
    func photoTags() async throws -> [PhotoTag] { try await base.photoTags() }
    func links() async throws -> [PhotoLink] { try await base.links() }
    func similarGroups() async throws -> [SimilarGroup] { try await base.similarGroups() }
    func similarMembers() async throws -> [SimilarMember] { try await base.similarMembers() }
    func faces() async throws -> [Face] { try await base.faces() }
    func dismissedSuggestions() async throws -> [DismissedSuggestion] { try await base.dismissedSuggestions() }
    func editPhotos(_ edits: [Photo.ID: PhotoEdits], confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        try await base.editPhotos(edits, confirmedCount: confirmedCount, changeId: changeId)
    }
    func saveEdit(_ editJson: String?, of photoId: Photo.ID, seen: String?, changeId: PhotoChange.ID) async throws -> PhotoChange {
        try await base.saveEdit(editJson, of: photoId, seen: seen, changeId: changeId)
    }
    func trashPhotos(_ photoIds: Set<Photo.ID>, keeping keptGroups: [KeptGroup], confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await base.trashPhotos(photoIds, keeping: keptGroups, confirmedCount: confirmedCount, changeId: changeId)
    }
    func trashedPhotos() async throws -> [TrashedPhoto] { try await base.trashedPhotos() }
    func restorePhotos(_ photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TrashChange {
        try await base.restorePhotos(photoIds, confirmedCount: confirmedCount, changeId: changeId)
    }
    func purgePhotos(_ deletedAtById: [Photo.ID: Date], confirmedCount: Int) async throws -> PurgeResult {
        try await base.purgePhotos(deletedAtById, confirmedCount: confirmedCount)
    }
    func createTag(name: String, kind: Chaenpics.Tag.Kind) async throws -> Chaenpics.Tag { try await base.createTag(name: name, kind: kind) }
    func editTags(_ choices: [Chaenpics.Tag.ID: Bool], of photoIds: Set<Photo.ID>, confirmedCount: Int?, changeId: PhotoChange.ID) async throws -> TagChange {
        try await base.editTags(choices, of: photoIds, confirmedCount: confirmedCount, changeId: changeId)
    }
    func deleteTags(_ confirmed: [TagUse], changeId: PhotoChange.ID) async throws -> TagDeletion { try await base.deleteTags(confirmed, changeId: changeId) }
    func keepTags(_ tagIds: Set<Chaenpics.Tag.ID>) async throws -> [Chaenpics.Tag] { try await base.keepTags(tagIds) }
    func editMemo(_ edit: AttachmentEdit<Memo>, unchangedFrom seen: Memo?, changeId: PhotoChange.ID) async throws -> AttachmentChange<Memo> { try await base.editMemo(edit, unchangedFrom: seen, changeId: changeId) }
    func editLink(_ edit: AttachmentEdit<PhotoLink>, unchangedFrom seen: PhotoLink?, changeId: PhotoChange.ID) async throws -> AttachmentChange<PhotoLink> {
        try await base.editLink(edit, unchangedFrom: seen, changeId: changeId)
    }
    func renamePerson(id: Chaenpics.Tag.ID, name: String) async throws -> Chaenpics.Tag { try await base.renamePerson(id: id, name: name) }
    func createPet(name: String) async throws -> Chaenpics.Tag { try await base.createPet(name: name) }
    func mergePerson(id: Chaenpics.Tag.ID, into otherId: Chaenpics.Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID) async throws -> PersonChange {
        try await base.mergePerson(id: id, into: otherId, confirmedCount: confirmedCount, changeId: changeId)
    }
    func setHidden(_ isHidden: Bool, kind: DismissedSuggestion.Kind, targetIds: Set<String>) async throws {
        try await base.setHidden(isHidden, kind: kind, targetIds: targetIds)
    }
    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] { try await base.dismissedCleanupItems() }
    func copyGroups() async throws -> CopyGroups? { try await base.copyGroups() }
    func setDismissed(_ isDismissed: Bool, _ id: DismissedCleanupItem.ID) async throws { try await base.setDismissed(isDismissed, id) }
    func addFaces(_ faces: [DetectedFace], changeId: PhotoChange.ID) async throws -> AddedFaces {
        try await base.addFaces(faces, changeId: changeId)
    }
    func saveSimilarGroups(_ upload: SimilarUpload, changeId: PhotoChange.ID) async throws -> SavedSimilarGroups {
        try await base.saveSimilarGroups(upload, changeId: changeId)
    }
    func saveBlurScores(_ scores: [BlurScore]) async throws -> [BlurScore] { try await base.saveBlurScores(scores) }
    func editSimilar(_ edit: SimilarEdit, changeId: PhotoChange.ID) async throws -> SimilarChange {
        try await base.editSimilar(edit, changeId: changeId)
    }
    func nameFaces(_ faceIds: Set<Face.ID>, as name: PersonName, confirmedCount: Int, changeId: PhotoChange.ID) async throws -> PersonChange {
        try await base.nameFaces(faceIds, as: name, confirmedCount: confirmedCount, changeId: changeId)
    }
    func unnameFaces(_ faceIds: Set<Face.ID>, from tagId: Chaenpics.Tag.ID, confirmedCount: Int, changeId: PhotoChange.ID) async throws -> PersonChange {
        try await base.unnameFaces(faceIds, from: tagId, confirmedCount: confirmedCount, changeId: changeId)
    }
    func undoChange(id: PhotoChange.ID, confirmedCount: Int?) async throws -> PhotoChange { try await base.undoChange(id: id, confirmedCount: confirmedCount) }
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] { try await base.photosToExport(photoIds) }
    func exportPresets() async throws -> [ExportPreset] { try await base.exportPresets() }
    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset { try await base.saveExportPreset(preset, replacing: replacing) }
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage { try await base.thumbnail(for: photoId, size: size) }
    func copyOriginal(of photo: Photo, to url: URL) async throws { try await base.copyOriginal(of: photo, to: url) }
    func copyLiveVideo(of photo: Photo, to url: URL) async throws { try await base.copyLiveVideo(of: photo, to: url) }
}
