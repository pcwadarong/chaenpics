import Foundation
import Photos
import Testing
@testable import Chaenpics

/// 사진 앱에서 지우기. 사진 앱은 가짜(`MockPhotoLibrary`)라 iOS의 확인창 답도 가짜가 정한다.
/// 되돌릴 수 없는 일이라, 지우는 사진은 가짜 사진 앱에 넘어온 id(`eraseRequests`)로 직접 본다.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct DeleteFromLibraryTests {
    private let directory = URL.temporaryDirectory.appending(path: "delete-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 2026-12-18 03:10:00 UTC
    private let day = Date(timeIntervalSince1970: 1_797_563_400)

    private func photo(_ id: String, _ seed: Int) -> MockPhotoLibrary.Item {
        MockPhotoLibrary.Item(
            asset: asset(id),
            files: [(LibraryResource(role: .original, fileName: "IMG_\(id).JPG", uti: "public.jpeg"),
                     imageData(.jpeg, width: 100 + seed, height: 80, hasLocation: false))]
        )
    }

    private func asset(_ id: String, kind: Photo.Kind = .photo) -> LibraryAsset {
        LibraryAsset(id: id, kind: kind, takenAt: day, width: 64, height: 48, duration: nil)
    }

    /// 서버 목록. 기본은 가짜 서버에 기록된 그대로다.
    @MainActor
    private final class ServerList {
        var answer: Result<LibraryDeletionTarget.Server, any Error>?
    }

    /// 가짜 서버에 기록된 사진을 휴지통 밖과 안으로 나눠 목록으로 만든다.
    private func list(_ server: FakeUploadServer) async -> LibraryDeletionTarget.Server {
        let stored = await server.photos.values
        return LibraryDeletionTarget.Server(
            photos: stored.filter { $0.deletedAt == nil }.map { serverPhoto($0.body) },
            trashedAssetIds: Set(stored.filter { $0.deletedAt != nil }.compactMap(\.body.sourceAssetId))
        )
    }

    private func serverPhoto(_ body: NewPhoto) -> Photo {
        serverPhoto(sha256: body.sha256, assetId: body.sourceAssetId ?? body.sha256, kind: body.kind, liveVideoSha256: body.liveVideo?.sha256)
    }

    private func serverPhoto(sha256: String, assetId: String, kind: Photo.Kind = .photo, liveVideoSha256: String? = nil) -> Photo {
        Photo(
            id: "photo-\(assetId)", folderId: "inbox", sha256: sha256, r2Key: "originals/\(sha256).jpg", thumbSmKey: "", thumbLgKey: "",
            mime: "image/jpeg", bytes: 1, width: 64, height: 48, durationMs: nil, kind: kind,
            liveVideoKey: liveVideoSha256.map { "live/\($0).mov" }, favorite: false, filmStock: nil, rollNo: nil,
            takenAtOriginal: day, takenAtOverride: nil, tzOffset: 540, lat: nil, lng: nil, locationOverride: nil,
            placeName: nil, source: .photoLibrary, sourceAssetId: assetId, fileName: "\(assetId).jpg", importedAt: day,
            exifJson: nil, deletedAt: nil
        )
    }

    /// 사진을 큐에 넣고 가짜 서버로 올린다. `failing`은 꺼내다 실패하고, `waiting`은 다 올린 뒤에 넣어 올릴 차례로 남는다.
    private func importModel(
        _ library: MockPhotoLibrary, server: FakeUploadServer, list: ServerList,
        uploading ids: [String], waiting: [String] = []
    ) async throws -> ImportModel {
        let model = ImportModel(
            library: library, queue: UploadQueue(directory: directory, library: library, server: server),
            server: { ImportModel.ServerPhotos() }, resume: { _ in },
            deletion: LibraryDeletionTools(eraser: library) {
                guard let answer = list.answer else { return await self.list(server) }
                return try answer.get()
            }
        )
        try await model.queue.open()
        try await model.queue.add(try await library.assets(ids: ids))
        try await model.queue.run(known: KnownOriginals())
        try await model.queue.add(try await library.assets(ids: waiting))
        await model.refresh()
        return model
    }

    private func ids(_ form: DeleteFromLibraryForm) -> [String] { form.target?.ids ?? [] }

    // MARK: 대상

    @Test("올림 확인 전인 사진(올릴 차례, 실패)은 지울 사진에서 빠지고, 지우기를 눌러도 사진 앱에 넘기지 않아야 한다")
    func notUploadedIsNeverErased() async throws {
        let library = MockPhotoLibrary((1...4).map { photo("a\($0)", $0) })
        await library.makeUnreadable(.original, of: "a3")
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2", "a3"], waiting: ["a4"])
        #expect(model.summary.recorded == 2)

        let form = try #require(model.deletionForm())
        await form.check()
        #expect(ids(form) == ["a1", "a2"])
        #expect(form.target?.kept == ["a3": .notUploaded, "a4": .notUploaded])

        #expect(await form.erase())
        #expect(await library.eraseRequests == [["a1", "a2"]], "올리지 않은 a3, a4는 사진 앱에 넘어가면 안 된다")
        #expect(try await library.assets(ids: ["a1", "a2", "a3", "a4"]).map(\.id) == ["a3", "a4"])
    }

    @Test("다른 서버에만 올린 사진은 이 서버의 큐에도 목록에도 없으니 지우지 않아야 하고, 옛 큐의 올림 확인이 남아도 같아야 한다")
    func photosOnlyOnOtherServerAreKept() async throws {
        let library = MockPhotoLibrary((1...2).map { photo("a\($0)", $0) })
        let stagingServer = FakeUploadServer()
        // staging 앱으로 두 장을 올렸다. 같은 번들 id라 prod 앱이 이 폰의 사진 앱을 그대로 본다.
        let staging = try await importModel(library, server: stagingServer, list: ServerList(), uploading: ["a1", "a2"])
        #expect(staging.summary.recorded == 2)

        // prod 앱은 서버마다 가른 제 큐(비어 있음)와 prod 목록(a2 한 장은 해시가 다른 같은 사진 앱 id)을 본다.
        let prodServer = FakeUploadServer()
        let prodList = ServerList()
        prodList.answer = .success(LibraryDeletionTarget.Server(
            photos: [serverPhoto(sha256: "ff", assetId: "a2")], trashedAssetIds: []
        ))
        let prodDirectory = directory.appending(path: "prod", directoryHint: .isDirectory)
        let prod = ImportModel(
            library: library, queue: UploadQueue(directory: prodDirectory, library: library, server: prodServer),
            server: { ImportModel.ServerPhotos() }, resume: { _ in },
            deletion: LibraryDeletionTools(eraser: library) { try prodList.answer!.get() }
        )
        try await prod.queue.open()
        await prod.refresh()
        #expect(prod.deletionForm() == nil, "prod 큐에 올림 확인이 없으면 지우기를 열지 않는다")

        // 서버를 가르기 전의 큐처럼 staging의 올림 확인이 이 큐에 남았어도 prod 목록으로 다시 가른다.
        let leftover = await staging.queue.items
        let target = LibraryDeletionTarget(
            ids: leftover.map(\.id), items: leftover, library: try await library.assets(ids: ["a1", "a2"]),
            server: try prodList.answer!.get()
        )
        #expect(target.ids.isEmpty)
        #expect(target.kept == ["a1": .notOnServer, "a2": .notOnServer])
        #expect(await library.eraseRequests.isEmpty)
    }

    @Test("장 수를 확인하기 전에는 지우지 않고, 지울 사진이 없으면 지우기를 기다리지 않아야 한다")
    func needsConfirmedCount() async throws {
        let library = MockPhotoLibrary([photo("a1", 1), photo("a2", 2)])
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: [], waiting: ["a1", "a2"])

        let form = try #require(model.deletionForm())
        #expect(await form.erase() == false, "확인 전")
        await form.check()
        #expect(ids(form).isEmpty)
        #expect(!form.isConfirming)
        #expect(await form.erase() == false, "지울 사진이 없음")
        #expect(await library.eraseRequests.isEmpty)
    }

    @Test("확인한 뒤 지울 수 있는 사진이 달라지면 아무것도 지우지 않고, 새 장 수를 다시 확인받은 뒤에만 지워야 한다")
    func changedTargetNeedsNewConfirmation() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let server = FakeUploadServer()
        let model = try await importModel(library, server: server, list: ServerList(), uploading: ["a1", "a2"], waiting: ["a3"])
        let form = try #require(model.deletionForm())
        await form.check()
        #expect(ids(form) == ["a1", "a2"])

        // 시트를 보는 사이 a3이 올라갔다.
        try await model.queue.run(known: KnownOriginals())
        #expect(await form.erase() == false)
        #expect(await library.eraseRequests.isEmpty, "확인한 2장과 달라 하나도 지우지 않는다")
        #expect(ids(form) == ["a1", "a2", "a3"])
        #expect(form.errorMessage?.contains("3장을 다시 확인해 주세요") == true)
        #expect(!form.isConfirming)
        #expect(await form.erase() == false, "다시 확인하기 전에는 이어서 눌러도 지우지 않는다")

        await form.check()
        #expect(await form.erase())
        #expect(await library.eraseRequests == [["a1", "a2", "a3"]])
    }

    @Test("서버 목록을 받지 못하면 지우지 않고 이유를 보이며, 목록이 바뀌는 중이면 그렇게 알려야 한다")
    func blocksWithoutServerList() async throws {
        let library = MockPhotoLibrary([photo("a1", 1)])
        let list = ServerList()
        list.answer = .failure(APIError.unreachable(.notConnectedToInternet))
        let model = try await importModel(library, server: FakeUploadServer(), list: list, uploading: ["a1"])

        let form = try #require(model.deletionForm())
        await form.check()
        guard case let .unchecked(message) = form.step else { Issue.record("확인하지 못했는데 지울 사진을 보였다"); return }
        #expect(message.contains("서버 목록을 받지 못해"))
        #expect(await form.erase() == false)

        list.answer = .failure(ListChanged())
        await form.check()
        guard case let .unchecked(changing) = form.step else { Issue.record("확인하지 못했는데 지울 사진을 보였다"); return }
        #expect(changing.contains("서버 목록이 바뀌는 중"))
        #expect(await library.eraseRequests.isEmpty)
    }

    @Test("지우기 직전 다시 확인할 때 서버에 닿지 못하면 지우지 않고 다시 확인하게 해야 한다")
    func blocksWhenRecheckFails() async throws {
        let library = MockPhotoLibrary([photo("a1", 1)])
        let list = ServerList()
        let model = try await importModel(library, server: FakeUploadServer(), list: list, uploading: ["a1"])
        let form = try #require(model.deletionForm())
        await form.check()
        #expect(form.isConfirming)

        list.answer = .failure(APIError.unreachable(.notConnectedToInternet))
        #expect(await form.erase() == false)
        #expect(await library.eraseRequests.isEmpty)
        #expect(form.errorMessage?.contains("서버 목록을 받지 못해") == true)
        #expect(!form.isConfirming)
    }

    @Test("큐에 올림 확인으로 남아도 서버에서 완전히 지웠거나, 휴지통에 있거나, 해시가 다르면 지우지 않아야 한다")
    func trustsServerOverQueue() {
        let recorded = { (id: String, sha: String) in
            UploadItem(asset: asset(id), state: .recorded(RecordedUpload(photoId: "photo-\(id)", sha256: sha, wasDuplicate: false, inTrash: false, leftOut: [])))
        }
        let items = [recorded("kept", "aa"), recorded("purged", "bb"), recorded("trashed", "cc"), recorded("other", "dd")]
        let target = LibraryDeletionTarget(
            ids: items.map(\.id), items: items, library: items.map(\.asset),
            server: .init(
                photos: [serverPhoto(sha256: "AA", assetId: "kept"), serverPhoto(sha256: "ee", assetId: "other")],
                trashedAssetIds: ["trashed"]
            )
        )
        #expect(target.ids == ["kept"], "해시는 대소문자를 가리지 않는다")
        #expect(target.kept == ["purged": .notOnServer, "trashed": .inAppTrash, "other": .notOnServer])
    }

    @Test("올리지 않은 파일이 있거나, 올릴 때 휴지통이던 사진은 서버 기준으로 가르고, 사진 앱에 없는 사진은 세지 않아야 한다")
    func keepsPartlyUploadedAndSkipsGone() {
        let items = [
            UploadItem(asset: asset("raw"), state: .recorded(RecordedUpload(photoId: "p1", sha256: "aa", wasDuplicate: false, inTrash: false, leftOut: [.alternate]))),
            UploadItem(asset: asset("restored"), state: .recorded(RecordedUpload(photoId: "p2", sha256: "bb", wasDuplicate: false, inTrash: true, leftOut: []))),
            UploadItem(asset: asset("gone"), state: .recorded(RecordedUpload(photoId: "p3", sha256: "cc", wasDuplicate: false, inTrash: false, leftOut: []))),
            UploadItem(asset: asset("skipped"), state: .skipped(.alreadyImported)),
        ]
        let target = LibraryDeletionTarget(
            ids: items.map(\.id), items: items, library: items.map(\.asset).filter { $0.id != "gone" },
            server: .init(
                photos: [serverPhoto(sha256: "aa", assetId: "raw"), serverPhoto(sha256: "bb", assetId: "restored"),
                         serverPhoto(sha256: "cc", assetId: "gone"), serverPhoto(sha256: "dd", assetId: "skipped")],
                trashedAssetIds: []
            )
        )
        #expect(target.ids == ["restored"], "올린 뒤 복구했으면 서버의 지금 값대로 지울 수 있다")
        #expect(target.kept == ["raw": .partlyUploaded, "skipped": .notUploaded], "꺼내지 않은 사진은 해시를 견줄 수 없다")
    }

    @Test("라이브 포토는 사진과 영상이 모두 서버에 있을 때만 지워야 한다. 사진 앱에서 라이브를 바꿨어도 같다")
    func livePhotoNeedsVideoOnServer() {
        let recorded = { (id: String, kind: Photo.Kind) in
            UploadItem(asset: asset(id, kind: kind), state: .recorded(RecordedUpload(photoId: "p-\(id)", sha256: id, wasDuplicate: false, inTrash: false, leftOut: [])))
        }
        let items = [recorded("both", .live), recorded("noVideo", .live), recorded("turnedOn", .photo), recorded("serverLive", .photo)]
        let target = LibraryDeletionTarget(
            ids: items.map(\.id), items: items,
            library: [asset("both", kind: .live), asset("noVideo", kind: .live), asset("turnedOn", kind: .live), asset("serverLive")],
            server: .init(
                photos: [
                    serverPhoto(sha256: "both", assetId: "both", kind: .live, liveVideoSha256: String(repeating: "ab", count: 32)),
                    serverPhoto(sha256: "noVideo", assetId: "noVideo"),
                    serverPhoto(sha256: "turnedOn", assetId: "turnedOn"),
                    // 영상 키가 깨져 있으면 영상이 없는 것으로 본다(`Photo.hasLiveVideo`).
                    serverPhoto(sha256: "serverLive", assetId: "serverLive", kind: .live, liveVideoSha256: nil),
                ],
                trashedAssetIds: []
            )
        )
        #expect(target.ids == ["both"])
        #expect(target.kept == ["noVideo": .liveVideoMissing, "turnedOn": .liveVideoMissing, "serverLive": .liveVideoMissing])
    }

    @Test("사진 앱에서 고친 사진과 연속 촬영 사진은 서버에 있어도 지우지 않아야 한다")
    func keepsEditedAndBurst() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        await library.mark("a2", as: .edited)
        await library.mark("a3", as: .burst)
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2", "a3"])
        let form = try #require(model.deletionForm())
        await form.check()
        #expect(ids(form) == ["a1"])
        #expect(form.target?.kept == ["a2": .edited, "a3": .burst])

        #expect(await form.erase())
        #expect(await library.eraseRequests == [["a1"]], "고친 a2와 연속 촬영 a3은 사진 앱에 넘어가면 안 된다")
    }

    @Test("장 수를 확인한 뒤 사진 앱에서 고치면 지우지 않고 다시 확인하게 해야 한다")
    func editedAfterConfirmationBlocks() async throws {
        let library = MockPhotoLibrary([photo("a1", 1), photo("a2", 2)])
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2"])
        let form = try #require(model.deletionForm())
        await form.check()
        #expect(ids(form) == ["a1", "a2"])

        await library.mark("a2", as: .edited)
        #expect(await form.erase() == false)
        #expect(await library.eraseRequests.isEmpty)
        #expect(ids(form) == ["a1"])
        #expect(form.target?.kept == ["a2": .edited])
    }

    @Test("보내지 못한 휴지통 변경이 걸린 사진은 앱 휴지통에 있는 것으로 보고 지우지 않아야 한다")
    func pendingTrashCountsAsTrash() {
        let items = ["kept", "trashing"].map { id in
            UploadItem(asset: asset(id), state: .recorded(RecordedUpload(photoId: "photo-\(id)", sha256: id, wasDuplicate: false, inTrash: false, leftOut: [])))
        }
        let server = LibraryDeletionTarget.Server(
            photos: [serverPhoto(sha256: "kept", assetId: "kept"), serverPhoto(sha256: "trashing", assetId: "trashing")],
            trashedAssetIds: []
        ).trashing(["photo-trashing", "photo-elsewhere"])
        let target = LibraryDeletionTarget(ids: items.map(\.id), items: items, library: items.map(\.asset), server: server)
        #expect(target.ids == ["kept"])
        #expect(target.kept == ["trashing": .inAppTrash])
    }

    @Test("보내지 못한 라이브 끄기가 걸린 라이브 포토는 영상이 서버에 없는 것으로 보고 지우지 않아야 한다")
    func pendingLiveOffCountsAsVideoMissing() {
        let items = ["kept", "turningOff"].map { id in
            UploadItem(
                asset: asset(id, kind: .live),
                state: .recorded(RecordedUpload(photoId: "photo-\(id)", sha256: id, wasDuplicate: false, inTrash: false, leftOut: []))
            )
        }
        let server = LibraryDeletionTarget.Server(
            photos: items.map { item in
                serverPhoto(sha256: item.id, assetId: item.id, kind: .live, liveVideoSha256: String(repeating: item.id == "kept" ? "a" : "b", count: 64))
            },
            trashedAssetIds: []
        ).turningLiveOff(["photo-turningOff", "photo-elsewhere"])
        let target = LibraryDeletionTarget(ids: items.map(\.id), items: items, library: items.map(\.asset), server: server)
        #expect(target.ids == ["kept"])
        #expect(target.kept == ["turningOff": .liveVideoMissing])
    }

    enum ServerVideo: CaseIterable { case on, off, erased, turningOff }

    @Test("종류가 사진이어도 폰에 영상 파일이 있으면, 라이브를 끈 사진은 지우지 않아야 한다", arguments: ServerVideo.allCases)
    func stillKindWithVideoFileNeedsVideoOnServer(video: ServerVideo) async throws {
        let still = photo("a1", 1)
        let motion = (resource: LibraryResource(role: .pairedVideo, fileName: "IMG_a1.MOV", uti: "com.apple.quicktime-movie"), data: Data("motion".utf8))
        let library = MockPhotoLibrary([MockPhotoLibrary.Item(asset: still.asset, files: still.files + [motion])])
        let server = FakeUploadServer(), answers = ServerList()
        let model = try await importModel(library, server: server, list: answers, uploading: ["a1"])

        var uploaded = try #require(await list(server).photos.first)
        #expect(uploaded.hasLiveVideo, "영상 파일이 있으면 서버에는 라이브로 올라간다")
        switch video {
        case .on, .turningOff: break
        case .off: uploaded.apply(PhotoEdits(liveVideo: Photo.LiveVideo(kind: .photo, key: nil, offAt: day)))
        case .erased: uploaded.apply(PhotoEdits(liveVideo: .erased))
        }
        let current = LibraryDeletionTarget.Server(photos: [uploaded], trashedAssetIds: [])
        answers.answer = .success(video == .turningOff ? current.turningLiveOff([uploaded.id]) : current)

        let form = try #require(model.deletionForm())
        await form.check()
        #expect(await form.erase() == (video == .on))
        #expect(await library.eraseRequests == (video == .on ? [["a1"]] : []))
        #expect(form.target?.kept == (video == .on ? [:] : ["a1": .liveVideoMissing]))
    }

    // MARK: 결과

    @Test("iOS 확인창에서 거절하면 사진 앱의 사진은 그대로이고, 그렇게 알려야 한다")
    func declinedKeepsPhotos() async throws {
        let library = MockPhotoLibrary([photo("a1", 1), photo("a2", 2)])
        await library.answerErase(.decline)
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2"])
        let form = try #require(model.deletionForm())
        await form.check()

        #expect(await form.erase())
        #expect(form.result == LibraryErasure(answer: .declined, erased: 0, remaining: 2))
        #expect(form.result?.messages == ["지우지 않았어요. 사진 앱의 사진은 그대로예요"])
        #expect(try await library.assets(ids: ["a1", "a2"]).count == 2)
        #expect(await form.erase() == false, "한 번 요청한 시트에서 다시 지우지 않는다")
    }

    @Test("일부만 지워지면 지운 수와 남은 수를 그대로 알리고, 지운 사진은 최근 삭제된 항목에 30일 남는다고 알려야 한다")
    func reportsPartialAndFailure() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        await library.answerErase(.keep(["a2"]))
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2", "a3"])
        let form = try #require(model.deletionForm())
        await form.check()
        #expect(await form.erase())
        #expect(form.result?.messages == [
            "사진 앱에서 2장을 지웠어요. 1장은 지우지 못해 사진 앱에 그대로 있어요",
            "지운 사진은 사진 앱의 최근 삭제된 항목에 30일 남아요",
        ])

        #expect(LibraryErasure(answer: .accepted, erased: 1_200, remaining: 0).messages == [
            "사진 앱에서 1,200장을 지웠어요", "지운 사진은 사진 앱의 최근 삭제된 항목에 30일 남아요",
        ])
        #expect(LibraryErasure(answer: .failed, erased: 0, remaining: 3).messages == ["사진 앱이 지우지 못했어요. 사진 앱의 사진은 그대로예요"])
    }

    // MARK: 가져온 뒤 묻기

    @Test("올린 뒤 지우기를 켜고 넣으면 그 사진이 다 끝난 뒤 한 번만 묻고, 끄면 묻지 않아야 한다")
    func promptsAfterMarkedBatch() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: [])
        await model.load()

        let first = try #require(model.confirmation(for: model.newPhotos))
        await model.importConfirmed(ImportModel.Confirmation(assets: Array(first.assets.prefix(2))), deleteAfterUpload: true)
        #expect(!model.isDeletionPromptReady, "아직 올리는 중")
        await model.importConfirmed(ImportModel.Confirmation(assets: [first.assets[2]]), deleteAfterUpload: false)

        try await model.queue.run(known: KnownOriginals())
        await model.refresh()
        #expect(model.isDeletionPromptReady)
        let form = try #require(model.takeDeletionPrompt())
        #expect(!model.isDeletionPromptReady, "한 번만 묻는다")

        await form.check()
        #expect(ids(form) == ["a1", "a2"], "끄고 넣은 a3은 묻지 않는다")
        #expect(await library.eraseRequests.isEmpty, "묻기만 하고 지우지 않는다")
    }

    @Test("지우기 시트는 지울 장 수와 빠진 사진의 이유를 보이고, 누르면 지운 결과를 보여야 한다")
    func sheetShowsCountAndResult() async throws {
        let library = MockPhotoLibrary((1...3).map { photo("a\($0)", $0) })
        let model = try await importModel(library, server: FakeUploadServer(), list: ServerList(), uploading: ["a1", "a2"], waiting: ["a3"])
        let form = try #require(model.deletionForm())

        let screen = try HostedScreen(DeleteFromLibrarySheet(form: form))
        try await screen.find("지울 사진, 2장")
        try await screen.find("올림 확인 전, 1장")
        try await screen.find(LibraryDeletionTarget.recentlyDeletedNote)
        try await screen.find(LibraryDeletionTarget.iCloudNote)
        try await screen.tap("사진 앱에서 2장 지우기")
        try await screen.find("사진 앱에서 2장을 지웠어요")
        #expect(await library.eraseRequests == [["a1", "a2"]])
    }
}

/// 사진 앱 지우기를 "의심되면 지우지 않는" 쪽으로 가르는 규칙. 되돌릴 수 없는 일이라 경계마다 본다.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct LibraryDeletionSafetyTests {
    @Test("Local 빌드는 시뮬레이터에서만 사진 앱 지우기를 보여야 한다")
    func localBuildErasesOnlyOnSimulator() {
        #expect(ImportModel.allowsLibraryDeletion(isLocalBuild: true, isSimulator: true))
        #expect(
            !ImportModel.allowsLibraryDeletion(isLocalBuild: true, isSimulator: false),
            "맥의 Designed for iPhone이나 실제 폰은 다시 켜면 비는 로컬 서버를 믿고 실제 보관함을 지우게 된다"
        )
        #expect(ImportModel.allowsLibraryDeletion(isLocalBuild: false, isSimulator: false))
    }

    @Test("다시 보내려고 쉬는 휴지통 요청의 사진도 휴지통에 있는 것으로 봐야 한다")
    func trashWaitingToRetryCountsAsTrashed() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .drop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, maxAge: .zero, retryDelays: [.seconds(3)])

        let trash = Task { try await repository.trashPhotos(["photo-02"], confirmedCount: 1, changeId: PhotoChange.newId()) }
        while server.writeLog.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // 보내는 중이라 보내지 못한 변경 목록에는 없다. 이 틈에 확인해도 지울 사진에 들면 안 된다.
        #expect(try await repository.sender.unsent().isEmpty)
        let target = try await ImportModel.deletionServer(repository)

        #expect(!target.photos.contains { $0.id == "photo-02" })
        #expect(target.trashedAssetIds.contains("mock-asset-02"))
        await #expect(throws: APIError.self) { try await trash.value }
    }

    @Test("다시 보내려고 쉬는 라이브 끄기 요청의 사진도 영상이 없는 것으로 봐야 한다")
    func liveOffWaitingToRetryCountsAsVideoMissing() async throws {
        let server = try WriteServer()
        server.setMode { _, _ in .drop }
        let host = FakeServer.start(server.handle)
        let repository = makeRepository(host: host, maxAge: .zero, retryDelays: [.seconds(3)])

        let turnOff = Task { try await repository.setLiveVideo(false, of: ["photo-03"], confirmedCount: 1, changeId: PhotoChange.newId()) }
        while server.writeLog.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let target = try await ImportModel.deletionServer(repository)

        let photo = try #require(target.photos.first { $0.id == "photo-03" })
        #expect(!photo.hasLiveVideo, "서버 목록은 아직 라이브지만 이 끄기가 보내지면 30일 뒤 영상이 지워진다")
        #expect(target.photos.first { $0.id == "photo-35" }?.hasLiveVideo == true)
        await #expect(throws: APIError.self) { try await turnOff.value }
    }

    @Test("연속 촬영 묶음의 대표가 아닌 사진과 원본 파일 목록이 빈 사진은 지우지 않아야 한다")
    func burstMembersAndUnknownFilesAreKept() {
        #expect(PhotoKitLibrary.caution(burstIdentifier: "burst-1", resourceTypes: [.photo]) == .burst)
        #expect(PhotoKitLibrary.caution(burstIdentifier: nil, resourceTypes: []) == .filesUnknown)
        #expect(PhotoKitLibrary.caution(burstIdentifier: nil, resourceTypes: [.photo, .adjustmentData]) == .edited)
        #expect(PhotoKitLibrary.caution(burstIdentifier: nil, resourceTypes: [.photo, .pairedVideo]) == .pairedVideo)
        #expect(PhotoKitLibrary.caution(burstIdentifier: nil, resourceTypes: [.photo, .pairedVideo, .adjustmentData]) == .edited)
        #expect(PhotoKitLibrary.caution(burstIdentifier: nil, resourceTypes: [.photo]) == nil)
    }
}
