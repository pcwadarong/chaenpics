import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 설정을 고르고, 만들고, 공유하는 순서에서 어떤 파일이 나가고 언제 지워지는지.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ExportFormTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-form-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let repository: ScriptedRepository

    init() throws { repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) }

    private var leftovers: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: workspace.path)) ?? [] }

    private func form(
        _ picked: [Photo], _ data: [Photo.ID: Data], latest: [Photo]? = nil, gate: Gate? = nil, error: (any Error)? = nil,
        _ choose: (inout ExportDraft) -> Void = { _ in },
        compress: @escaping VideoCompression.Compress = VideoCompressor.compress
    ) -> ExportForm {
        var repository = repository
        repository.exported = (latest ?? picked, TestOriginals(data: data, gate: gate, error: error))
        let form = ExportForm(photos: picked, repository: repository, workspace: workspace, compressVideo: compress)
        choose(&form.draft)
        return form
    }

    private func finishMaking(_ form: ExportForm) async throws {
        try await waitForMaking { if case .making = form.phase { false } else { true } }
    }

    private func made(_ form: ExportForm) throws -> ExportReport {
        guard case .made(let report) = form.phase else { return try #require(nil, "멈춰서 알리지 않았다: \(form.phase)") }
        return report
    }

    private func shared(_ form: ExportForm) throws -> ExportReport {
        guard case .sharing(let report) = form.phase else { return try #require(nil, "공유하지 않았다: \(form.phase)") }
        return report
    }

    // MARK: 공유와 임시 파일

    @Test("알릴 것이 없을 때, 바로 공유를 시작하고 그만두면 파일을 남겨 다시 공유하며 마치면 지워야 한다")
    func shareAgainAndFinish() async throws {
        let data = imageData(.jpeg)
        let form = form([.exported("a", data: data)], ["a": data]) { $0 = ExportDraft(.init(quality: .original, packaging: .each)) }
        form.make()
        try await finishMaking(form)
        let files = try shared(form).result.files
        #expect(try files.map { try Data(contentsOf: $0) } == [data])

        #expect(!form.finishSharing(files, .cancelled))
        #expect(try made(form).result.files == files && leftovers.count > 0)
        form.share()
        #expect(!form.finishSharing(files, .failed))
        #expect(form.errorMessage == ExportText.shareFailed)
        form.share()
        #expect(form.finishSharing(files, .completed))
        #expect(leftovers.isEmpty && form.isChoosing)
    }

    @Test("공유하는 중에 시트가 닫혔을 때, 공유가 끝날 때까지 파일을 남기고 그 뒤에 지워야 한다", arguments: [ShareOutcome.completed, .cancelled])
    func closeWhileSharing(_ outcome: ShareOutcome) async throws {
        let data = imageData(.jpeg)
        let form = form([.exported("a", data: data)], ["a": data])
        form.make()
        try await finishMaking(form)
        let files = try shared(form).result.files
        form.close()
        #expect(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        form.finishSharing(files, outcome)
        #expect(leftovers.isEmpty)
    }

    @Test("만든 파일이 있을 때, 설정을 바꾸려면 그 파일을 먼저 지워야 하고 새 설정으로 만든 것만 공유돼야 한다")
    func oldSettingsNeverShared() async throws {
        let data = imageData(.jpeg)
        let form = form([.exported("a", data: data)], ["a": data]) { $0 = ExportDraft(.init(quality: .original, packaging: .each)) }
        form.make()
        // 만드는 중, 공유하는 중, 그만둔 뒤에 눌러도 설정이 바뀌지 않는다.
        form.draft.removesLocation = true
        try await finishMaking(form)
        let old = try shared(form).result.files
        form.draft.removesLocation = true
        form.finishSharing(old, .cancelled)
        form.draft.removesLocation = true
        #expect(try !form.draft.removesLocation && !made(form).settings.removesLocation)

        form.chooseAgain()
        #expect(leftovers.isEmpty)
        form.draft.removesLocation = true
        form.make()
        try await finishMaking(form)
        let new = try shared(form).result.files
        #expect(try !ReadImage(Data(contentsOf: #require(new.first))).hasLocation)
        // 앞에서 공유한 파일의 소식이 늦게 와도 지금 공유하는 파일은 남는다.
        #expect(!form.finishSharing(old, .completed))
        #expect(new.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        form.finishSharing(new, .completed)
        #expect(leftovers.isEmpty)
    }

    @Test("만드는 중에 취소하거나 시트를 닫았을 때, 파일을 지우고 공유하지 않아야 한다", arguments: [true, false])
    func stopMaking(_ closes: Bool) async throws {
        let data = imageData(.jpeg)
        let gate = Gate()
        let photos = [Photo.exported("a", data: data), .exported("b", data: data)]
        let form = form(photos, ["a": data, "b": data], gate: gate)
        form.make()
        await gate.waitForCalls(1)
        await gate.open(1)
        await gate.waitForCalls(2)
        #expect(form.makingText(step: 2) == "2장 중 2번째 만드는 중")
        #expect(leftovers.count > 0)
        if closes { form.close() } else { form.cancel() }
        #expect(form.isChoosing)
        try await waitUntil { leftovers.isEmpty }
        #expect(form.isChoosing && form.errorMessage == nil)
    }

    @Test("취소하고 바로 다시 만들 때, 앞에서 멈춘 일이 새로 만드는 상태를 바꾸지 않아야 한다")
    func makeAfterCancel() async throws {
        let data = imageData(.jpeg)
        let gate = Gate()
        let form = form([.exported("a", data: data)], ["a": data], gate: gate)
        form.make()
        await gate.waitForCalls(1)
        form.cancel()
        form.make()
        await gate.waitForCalls(2)
        // 앞의 일이 지운 뒤에는 새로 만드는 폴더 하나만 남는다.
        try await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: workspace.path).count) == 1 }
        guard case .making(step: 1) = form.phase else { return #expect(Bool(false), "\(form.phase)") }
        await gate.open(2)
        try await finishMaking(form)
        form.finishSharing(try shared(form).result.files, .completed)
        #expect(leftovers.isEmpty)
    }

    @Test("저장 공간이 모자라거나 사진이 모두 없어졌을 때, 파일을 남기지 않고 이유를 알려야 한다")
    func stopped() async throws {
        let photo = Photo.exported("a")
        let full = form([photo], [:], error: CocoaError(.fileWriteOutOfSpace))
        full.make()
        try await finishMaking(full)
        #expect(full.errorMessage == ExportText.outOfSpace && full.isChoosing)
        let gone = form([photo], [:], latest: [])
        gone.make()
        try await finishMaking(gone)
        #expect(gone.errorMessage == ExportText.allGone && gone.isChoosing)
        #expect(leftovers.isEmpty)
    }

    @Test("앱이 꺼져 남은 파일이 있을 때, 다시 켜면 지워야 한다")
    func removeLeftovers() throws {
        try FileManager.default.createDirectory(at: workspace.appending(path: "old/output"), withIntermediateDirectories: true)
        try Data([1]).write(to: workspace.appending(path: "old/output/a.jpg"))
        ExportWorkspace.removeLeftovers(in: workspace)
        #expect(!FileManager.default.fileExists(atPath: workspace.path))
    }

    // MARK: 영상 줄이기

    private static let video = Data(count: 1_000)

    private static func video(_ id: String) -> Photo {
        .exported(id, data: video, fileExtension: "mov", mime: "video/quicktime", kind: .video)
    }

    /// 줄인 영상 대신 작은 파일을 쓴다. `gate`가 있으면 거기서 기다리고, 취소되면 던진다.
    private static func fakeCompress(_ gate: Gate? = nil) -> VideoCompression.Compress {
        { _, copy, _, _, _, _ in
            if let gate { _ = await gate.enter() }
            try Task.checkCancellation()
            try Data(count: 10).write(to: copy)
        }
    }

    @Test("사진과 줄일 영상을 함께 고를 때, 사진 ZIP을 먼저 공유하고 그 뒤에 영상을 하나씩 줄여 따로 공유해야 한다")
    func photosThenVideos() async throws {
        let image = imageData(.jpeg)
        let picked = [Self.video("v1"), .exported("p", data: image), Self.video("v2")]
        let form = form(picked, ["p": image, "v1": Self.video, "v2": Self.video], { $0.isZip = true }, compress: Self.fakeCompress())
        #expect(form.summary.hasSuffix(" · 긴 변 2048px · 영상 1080p"))
        form.make()
        try await finishMaking(form)
        let photos = try shared(form)
        #expect(try photos.result.files.map(\.pathExtension) == ["zip"] && readZip(#require(photos.result.files.first)).keys.sorted() == ["20261002_1437.jpg"])
        #expect(form.waitingVideoCount == 2)
        // 영상이 남아 있어 시트를 닫지 않고 이어서 줄인다. 공유한 사진 파일은 지운다.
        #expect(!form.finishSharing(photos.result.files, .completed))
        #expect(!FileManager.default.fileExists(atPath: photos.result.files[0].path))
        try await finishMaking(form)
        let videos = try shared(form)
        #expect(videos.result.exported.map(\.path) == ["20261002_1437.mp4", "20261002_1437_2.mp4"])
        #expect(videos.title == "영상 2개를 모두 줄였어요" && videos.shareTitle == "영상 2개 공유하기")
        #expect(form.makingText(step: 2) == "영상 2/2 줄이는 중")
        #expect(form.finishSharing(videos.result.files, .completed))
        #expect(leftovers.isEmpty && form.isChoosing)
    }

    @Test("영상을 줄이다 취소할 때, 다 줄인 영상은 공유할 수 있게 남기고, 시트를 닫으면 모두 지워야 한다", arguments: [false, true])
    func stopVideos(_ closes: Bool) async throws {
        let gate = Gate()
        let form = form([Self.video("v1"), Self.video("v2")], ["v1": Self.video, "v2": Self.video], compress: Self.fakeCompress(gate))
        form.make()
        await gate.waitForCalls(1)
        await gate.open(1)
        await gate.waitForCalls(2)
        if closes {
            form.close()
            #expect(form.isChoosing)
            try await waitUntil { leftovers.isEmpty }
            return
        }
        form.cancel()
        #expect(form.isStopping && form.makingText(step: 2) == "줄인 영상을 모으는 중")
        try await finishMaking(form)
        let report = try made(form)
        #expect(report.title == "영상 2개 중 1개만 만들었어요" && report.shareTitle == "영상 1개 빼고 1개 공유하기")
        #expect(report.missing == [.init(message: "취소해서 줄이지 않았어요", fileNames: ["v2.mov"])])
        form.close()
        #expect(leftovers.isEmpty)
    }

    @Test("영상을 줄이다 앱이 뒤로 갈 때, 돌아오면 처음부터 다시 줄이고 연달아 끊기면 멈춰서 기다려야 한다")
    func interruptedVideo() async throws {
        let gate = Gate()
        let form = form([Self.video("v")], ["v": Self.video], compress: Self.fakeCompress(gate))
        form.make()
        await gate.waitForCalls(1)
        form.activity.set(isActive: false)
        try await waitUntil { form.makingNotice == ExportText.videoRestarting }
        // 뒤에 있는 동안에는 다시 줄이지 않는다.
        try await Task.sleep(for: .milliseconds(300))
        #expect(await gate.calls == 1)
        form.activity.set(isActive: true)
        await gate.waitForCalls(2)
        form.activity.set(isActive: false)
        try await waitUntil { form.stoppedVideo?.id == "v" }
        form.activity.set(isActive: true)
        form.decideStoppedVideo(retry: true)
        await gate.waitForCalls(3)
        #expect(form.stoppedVideo == nil)
        await gate.open(3)
        try await finishMaking(form)
        #expect(try shared(form).result.exported.map(\.path) == ["20261002_1437.mp4"])
        form.close()
    }

    @Test("영상을 확인하다가 취소해 저장소 읽기가 멈출 때, 설정으로 돌아가고 다시 만들어 취소할 수 있어야 한다")
    func cancelWhileReadingVideos() async throws {
        var repository = ScriptedRepository(base: repository.base, step: { _ in .wait })
        repository.exported = ([Self.video("v")], TestOriginals(data: ["v": Self.video]))
        let form = ExportForm(photos: [Self.video("v")], repository: repository, workspace: workspace, compressVideo: Self.fakeCompress())
        for _ in 0..<2 {
            let calls = await repository.gate.calls
            form.make()
            await repository.gate.waitForCalls(calls + 1)
            form.cancel()
            try await waitUntil { form.isChoosing }
            #expect(!form.isStopping && form.errorMessage == nil)
        }
        #expect(leftovers.isEmpty)
    }

    @Test("사진을 하나도 만들지 못하거나 모두 휴지통에 있을 때, 이유를 보여 주고 남은 영상으로 넘어갈 수 있어야 한다", arguments: [false, true])
    func noPhotosThenVideos(_ isTrashed: Bool) async throws {
        let picked = [Photo.exported("p"), Self.video("v")]
        let form = form(picked, ["v": Self.video], latest: isTrashed ? [Self.video("v")] : picked, compress: Self.fakeCompress())
        form.make()
        try await finishMaking(form)
        let report = try made(form)
        #expect(report.exportedCount == 0 && report.missing.map(\.message) == [isTrashed ? ExportText.notFound : "원본을 받지 못했어요"])
        #expect(form.waitingVideoCount == 1)
        form.continueToVideos()
        try await finishMaking(form)
        let videos = try shared(form).result
        #expect(videos.exported.map(\.path) == ["20261002_1437.mp4"])
        #expect(form.finishSharing(videos.files, .completed))
        #expect(leftovers.isEmpty)
    }

    @Test("연달아 끊긴 영상을 기다리는 중에 취소할 때, 멈추고 남은 파일이 없어야 한다")
    func cancelWhileStopped() async throws {
        let gate = Gate()
        let form = form([Self.video("v")], ["v": Self.video], compress: Self.fakeCompress(gate))
        form.make()
        for call in 1...2 {
            await gate.waitForCalls(call)
            form.activity.set(isActive: false)
            form.activity.set(isActive: true)
        }
        try await waitUntil { form.stoppedVideo != nil }
        form.cancel()
        try await finishMaking(form)
        #expect(form.isChoosing && form.stoppedVideo == nil)
        try await waitUntil { leftovers.isEmpty }
    }

    @Test("공유 시트를 띄우지 못할 때, 실패로 알려 '공유하는 중'에서 멈추지 않아야 한다")
    func shareSheetNotPresented() {
        var outcomes: [ShareOutcome] = []
        // 창에 붙지 않은 화면에서는 띄울 수 없다.
        let presenter = ShareSheet.Presenter(files: [], finished: { _, outcome in outcomes.append(outcome) })
        presenter.viewDidAppear(false)
        #expect(outcomes == [.failed])
    }

    // MARK: 공유하기 전에 알리기

    @Test("빠진 사진이나 고른 대로 되지 않은 사진이 있을 때, 공유하지 않고 멈춰서 파일 이름과 이유를 알려야 한다")
    func partialResult() async throws {
        let files = ["ok": imageData(.jpeg), "gif": imageData(.gif), "movie": try await videoData(.mov), "live": imageData(.heic)]
        let picked = [
            Photo.exported("ok", data: files["ok"]!),
            .exported("gif", data: files["gif"]!, fileExtension: "gif", mime: "image/gif"),
            .exported("lost"), .exported("trashed"),
            .exported("movie", data: files["movie"]!, fileExtension: "mov", mime: "video/quicktime", kind: .video),
            // 영상 키는 있지만 영상을 받지 못한다.
            .exported("live", data: files["live"]!, fileExtension: "heic", mime: "image/heic", liveVideo: Data("영상".utf8)),
        ]
        let form = form(picked, files, latest: picked.filter { $0.id != "trashed" }) {
            $0 = ExportDraft(.init(quality: .original, packaging: .zip(keepsFolders: false), removesLocation: true))
        }
        form.make()
        try await finishMaking(form)
        let report = try made(form)
        #expect(report.title == "6장 중 3장만 만들었어요" && report.shareTitle == "3장 빼고 3장 공유하기")
        #expect(report.missing == [
            .init(message: ExportText.notFound, fileNames: ["trashed.jpg"]),
            .init(message: "위치를 모두 뺐는지 확인할 수 없어요", fileNames: ["gif.gif"]),
            .init(message: "원본을 받지 못했어요", fileNames: ["lost.jpg"]),
        ])
        #expect(report.notices == [
            .init(message: "라이브 포토의 짧은 영상을 받지 못해 사진만 넣었어요", fileNames: ["live.heic"]),
        ])

        // 압축에서 영상을 원본으로 고르면 영상은 사진과 함께 넣고, 고른 대로라 따로 알리지 않는다.
        form.chooseAgain()
        form.draft.isCompressed = true
        form.draft.video = .original
        form.make()
        try await finishMaking(form)
        #expect(try made(form).notices.allSatisfy { !$0.fileNames.contains("movie.mov") })
        #expect(try made(form).result.exported.contains { $0.photoId == "movie" })
        form.close()
        #expect(leftovers.isEmpty)
    }

    @Test("HDR 밝기가 빠지거나, 첫 장만 들어가거나, 날짜를 쓰지 못했을 때, 빠진 사진이 없어도 멈춰서 알려야 한다")
    func noticesStopSharing() async throws {
        let changed = Photo.exportedAt.addingTimeInterval(86_400)
        func report(_ data: Data, _ type: UTType, _ settings: ExportSettings) async throws -> ExportReport {
            let photo = Photo.exported("a", data: data, fileExtension: try #require(type.preferredFilenameExtension), override: changed)
            let form = form([photo], ["a": data]) { $0 = ExportDraft(settings) }
            form.make()
            try await finishMaking(form)
            let report = try made(form)
            form.close()
            return report
        }
        let cases: [(Data, UTType, ExportSettings, ExportResult.Notice)] = [
            (hdrImageData(.heic, hasOtherInfo: false), .heic, .init(quality: .original, removesLocation: true), .hdrBrightnessLost),
            (multiImageData(.tiff), .tiff, .init(), .onlyFirstImage),
            (imageData(.gif, hasLocation: false), .gif, .init(quality: .original), .dateNotWritten),
        ]
        for (data, type, settings, notice) in cases {
            let report = try await report(data, type, settings)
            #expect(report.missingCount == 0 && report.notices.map(\.message) == [notice.message])
        }
        #expect(leftovers.isEmpty)
    }

    @Test("모두 실패했을 때, 공유할 수 없고 이유만 보여야 한다")
    func allFailed() async throws {
        let form = form([.exported("a"), .exported("b")], [:])
        form.make()
        try await finishMaking(form)
        #expect(try made(form).title == "내보낼 수 있는 사진이 없어요")
        form.share()
        _ = try made(form)
        #expect(leftovers.isEmpty)
    }

    // MARK: 고른 사진

    @Test("목데이터에서 고른 사진을 원본으로 내보낼 때, 고른 사진만 고른 순서대로 원본 그대로 나가고 옮긴 폴더와 바꾼 날짜를 따라야 한다")
    func onlyPickedPhotos() async throws {
        let library = try MockLibrary.load()
        let base = MockPhotoRepository(library: library)
        let picked = try ["photo-46", "photo-01", "photo-52"].map { id in try #require(library.photos.first { $0.id == id }) }
        _ = try await base.editPhotos(["photo-01": PhotoEdits(folderId: "folder-keep")], confirmedCount: nil)
        let form = ExportForm(photos: picked, repository: base, workspace: workspace)
        form.draft = ExportDraft(.init(quality: .original, packaging: .zip(keepsFolders: true), writesChangedDates: false, naming: .original))
        form.make()
        try await finishMaking(form)
        let report = try shared(form)
        #expect(report.result.exported.map(\.photoId) == picked.map(\.id))
        #expect(report.result.exported[1].path == "간직/\(picked[1].fileName)")
        let latest = try await base.photosToExport(Set(picked.map(\.id)))
        #expect(try Set(readZip(#require(report.result.files.first)).values.map(\.sha256)) == Set(latest.map(\.sha256)))
        form.finishSharing(report.result.files, .completed)
        #expect(leftovers.isEmpty)
    }

    @Test("목데이터의 원본을 만들 때, 형식과 크기가 사진 정보와 같고 위치가 들어 있으며 다시 받아도 같은 파일이어야 한다", arguments: [
        ("image/heic", UTType.heic), ("image/jpeg", .jpeg), ("image/png", .png),
    ])
    func mockOriginals(_ mime: String, _ type: UTType) async throws {
        let library = try MockLibrary.load()
        let base = MockPhotoRepository(library: library)
        let photo = try #require(library.photos.first { $0.mime == mime && (mime != "image/heic" || $0.lat != nil) })
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try await base.copyOriginal(of: photo, to: url)
        let data = try Data(contentsOf: url)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        #expect(CGImageSourceGetType(source) == type.identifier as CFString)
        #expect(try ReadImage(data).size == [photo.width, photo.height])
        #expect(try ReadImage(data).hasLocation == (photo.lat != nil))
        #expect(try await base.photosToExport([photo.id]).map(\.sha256) == [data.sha256])
    }

    // MARK: 설정과 글

    @Test("긴 변을 직접 적을 때, 숫자가 아니거나 0이면 만들 수 없고 원본으로 바꾸면 만들 수 있어야 한다")
    func customEdge() {
        let form = form([.exported("a")], [:]) { $0.edge = .custom }
        for text in ["", "0", "큰 것", "-5", "100000"] {
            form.draft.customEdgeText = text
            #expect(!form.canMake && form.summary == "긴 변 크기를 적어 주세요", "\(text)")
        }
        form.draft.customEdgeText = "1280"
        #expect(form.canMake && form.draft.settings?.quality == .compressed(maxEdge: 1280))
        form.draft.customEdgeText = ""
        form.draft.isCompressed = false
        #expect(form.canMake && form.draft.settings?.quality == .original)
    }

    @Test("RAW와 함께 찍은 사진은 압축이면 JPEG만 나가니, 장 수와 저장 버튼도 JPEG만 세야 한다")
    func bundleCounts() {
        let data = Data(count: 2_000_000)
        var jpeg = Photo.exported("a", data: data)
        jpeg.bundleId = "b"
        var raw = Photo.exported("raw", data: data, fileExtension: "dng", mime: "image/x-adobe-dng", fileName: "a.DNG")
        raw.bundleId = "b"
        let form = form([jpeg, raw], [:])
        form.draft.isZip = false
        #expect(form.summary.hasPrefix("1장 · ") && form.makeTitle == "1장 저장하기")
        form.draft.isCompressed = false
        #expect(form.summary.hasPrefix("2장 · ") && form.makeTitle == "2장 저장하기")
    }

    @Test("시트를 처음 열 때, 각각 저장이 골라져 있고 ZIP을 고르면 폴더 구조 유지가 켜진 채로 나와야 한다")
    func defaultPackaging() {
        #expect(ExportSettings().packaging == .each)
        let form = form([.exported("a")], [:])
        #expect(!form.draft.isZip && form.draft.settings?.packaging == .each)
        form.draft.isZip = true
        #expect(form.draft.settings?.packaging == .zip(keepsFolders: true))
    }

    @Test("저장해 둔 프리셋을 읽을 때, 고른 저장 방식을 기본값으로 바꾸지 않아야 한다")
    func savedPackagingIsKept() throws {
        for packaging in [ExportSettings.Packaging.each, .zip(keepsFolders: true), .zip(keepsFolders: false)] {
            let saved = try JSONEncoder().encode(ExportSettings(packaging: packaging))
            #expect(try JSONDecoder().decode(ExportSettings.self, from: saved).packaging == packaging)
        }
    }

    @Test("예상 용량을 보여줄 때, 만들어 봐야 아는 크기에만 '약'이 붙어야 한다")
    func summary() {
        let data = Data(count: 2_000_000)
        let form = form([.exported("a", data: data), .exported("b", data: data)], [:])
        #expect(form.summary == "2장 · 약 2.2MB · 긴 변 2048px" && form.makeTitle == "2장 저장하기")
        form.draft.isCompressed = false
        #expect(form.summary == "2장 · 4.0MB · 원본")
        form.draft.isZip = true
        #expect(form.summary == "2장 · 약 4.0MB · 원본" && form.makeTitle == "ZIP 만들어 저장")
        form.draft.isZip = false
        form.draft.removesLocation = true
        #expect(form.summary == "2장 · 약 4.0MB · 원본")
    }

    @Test("파일명 예시는 실제로 만든 파일의 이름과 같아야 한다", arguments: [
        ExportSettings.Naming.takenAt, .original,
    ], [true, false])
    func exampleName(_ naming: ExportSettings.Naming, _ isCompressed: Bool) async throws {
        let data = imageData(.heic)
        // 다듬으면 남는 글자가 없는 이름도 확장자는 남는다.
        for fileName in ["제주/1.HEIC", " .HEIC"] {
            let photo = Photo.exported("a", data: data, fileExtension: "heic", mime: "image/heic", fileName: fileName)
            let form = form([photo], ["a": data]) {
                $0.naming = naming
                $0.isCompressed = isCompressed
                $0.keepsFolders = false
            }
            form.make()
            try await finishMaking(form)
            let report = try shared(form)
            #expect(report.result.exported.map(\.path) == [form.draft.exampleName(of: photo)], "\(fileName)")
            report.result.discard()
        }
    }

    // MARK: 프리셋

    @Test("프리셋을 저장하고 불러올 때, 고른 값이 모두 그대로 돌아와야 한다", arguments: [
        ExportSettings(quality: .original, packaging: .each, writesChangedDates: false, removesLocation: true, naming: .original),
        ExportSettings(quality: .compressed(maxEdge: 1280), packaging: .zip(keepsFolders: false)),
        ExportSettings(quality: .compressed(maxEdge: 1600), packaging: .zip(keepsFolders: true)),
        ExportSettings(quality: .compressed(maxEdge: 1080), video: .p720),
        ExportSettings(quality: .compressed(maxEdge: 2048), video: .original),
    ])
    func presetRoundTrip(_ settings: ExportSettings) async throws {
        #expect(ExportDraft(settings).settings == settings)
        let first = form([.exported("a")], [:]) { $0 = ExportDraft(settings) }
        await first.choices.load()
        first.presetForm.name = " 블로그 "
        let saving = first.savePreset(try #require(first.draft.settings))
        #expect(first.savePreset(settings) == nil, "저장하는 동안 또 저장했다")
        #expect(await saving?.value == ExportPreset(name: "블로그", settings: settings))

        let second = form([.exported("b")], [:])
        await second.choices.load()
        #expect(second.choices.value?.presets == [ExportPreset(name: "블로그", settings: settings)])
    }

    @Test("같은 이름의 프리셋이 있을 때, 한 번 더 눌러 확인해야 바꾸고 이름을 고치면 다시 물어야 한다")
    func presetNameTaken() async throws {
        let form = form([.exported("a")], [:])
        await form.choices.load()
        let (blog, backup) = (ExportSettings(), ExportSettings(quality: .original))
        form.presetForm.name = "블로그"
        _ = await form.savePreset(blog)?.value
        form.presetForm.name = "블로그"
        #expect(await form.savePreset(backup)?.value == nil)
        #expect(form.presetForm.isReplacing && form.choices.value?.presets.map(\.settings) == [blog])
        form.presetForm.name = "블로그 "
        #expect(await form.savePreset(backup)?.value == nil)
        #expect(form.choices.value?.presets.map(\.settings) == [blog])
        #expect(await form.savePreset(backup)?.value != nil)
        #expect(form.choices.value?.presets == [ExportPreset(name: "블로그", settings: backup)])
    }

    @Test("같은 이름이라고 알린 뒤 취소했을 때, 다시 이름을 적으면 처음부터 시작하고 묻지 않고 바꾸지 않아야 한다")
    func presetCancelAfterTaken() async throws {
        let form = form([.exported("a")], [:])
        await form.choices.load()
        let (blog, backup) = (ExportSettings(), ExportSettings(quality: .original))
        form.presetForm.startNaming()
        form.presetForm.name = "블로그"
        _ = await form.savePreset(blog)?.value
        #expect(!form.presetForm.isNaming)
        form.presetForm.startNaming()
        form.presetForm.name = "블로그"
        _ = await form.savePreset(backup)?.value
        #expect(form.presetForm.isReplacing)

        form.presetForm.cancel()
        form.presetForm.startNaming()
        #expect(form.presetForm.isNaming && form.presetForm.name.isEmpty)
        #expect(!form.presetForm.isReplacing && form.presetForm.errorMessage == nil)
        form.presetForm.name = "블로그"
        #expect(await form.savePreset(backup)?.value == nil)
        #expect(form.choices.value?.presets.map(\.settings) == [blog])
    }
}

/// 선택 바와 사진 한 장에서 시트가 열리고, 빠진 사진이 화면에 보이는지.
@MainActor
struct ExportScreenTests {
    @Test("고른 사진에 원본을 받지 못하는 것이 있을 때, 공유 시트 대신 빠진 사진이 보이고 설정으로 돌아갈 수 있어야 한다", .timeLimit(.minutes(1)))
    func exportFromSelectionBar() async throws {
        let library = try MockLibrary.load()
        let missing = library.photos.filter { $0.folderId == "folder-jeju-day2" }.map(\.id)
        let base = MockPhotoRepository(library: library, trouble: .init(missingOriginalIds: Set(missing)))
        let screen = try HostedScreen(FolderScreen(
            folder: try #require(library.folders.first { $0.id == "folder-jeju-day2" }), parents: [], repository: base,
            editor: PhotoEditor(repository: base), open: { _ in }
        ).exportsPhotos(from: base), pushed: true)
        let stack = "묶음 5장, 사진, 2026.10.03 · 서귀포, 즐겨찾기"
        try await screen.find(stack)
        try await screen.tap("선택")
        try await screen.find("선택 취소")
        try await screen.tap(stack)
        try await screen.tap("고른 사진 내보내기")
        try await screen.find("5장 내보내기")
        try await screen.find("2일차 · 원본 15.8MB")
        try await screen.tap("위치정보 빼기")
        try await waitUntil { screen.element("위치정보 빼기")?.accessibilityValue == "1" }
        try await screen.tap("ZIP 하나로, 파일 하나로")
        try await screen.tap("ZIP 만들어 저장")
        try await waitForMaking { screen.exists("내보낼 수 있는 사진이 없어요") }
        #expect(screen.elements.contains { $0.accessibilityLabel?.hasPrefix("원본을 받지 못했어요 · 5장") == true })
        try await screen.tap("설정 다시 고르기")
        try await waitUntil { screen.element("위치정보 빼기")?.accessibilityValue == "1" }
        #expect(screen.window.rootViewController?.presentedViewController?.presentedViewController == nil)
    }
}

/// 사진 파일을 만드는 데는 다른 테스트와 함께 돌 때 `waitUntil`의 2초보다 오래 걸릴 수 있다.
@MainActor
private func waitForMaking(_ condition: () -> Bool) async throws {
    for _ in 0..<3_000 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("30초 안에 다 만들지 못했다")
}

/// 서버에 붙은 앱이 프리셋을 두는 곳. 서버로 보내지 않고 이 폰에 둔다.
@Suite final class ExportPresetStoreTests {
    private let suiteName = "ExportPresetStoreTests-\(UUID().uuidString)"

    deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    @Test("저장한 프리셋을 앱을 다시 켠 뒤에도 고른 값 그대로 읽어야 한다", arguments: [
        ExportSettings(quality: .original, packaging: .each, writesChangedDates: false, removesLocation: true, naming: .original),
        ExportSettings(quality: .compressed(maxEdge: 1280), packaging: .zip(keepsFolders: false)),
        ExportSettings(quality: .compressed(maxEdge: 1080), video: .p720),
    ])
    func survivesRestart(_ settings: ExportSettings) throws {
        let saved = try ExportPresetStore(suiteName: suiteName).save(ExportPreset(name: " 블로그 ", settings: settings), replacing: false)
        #expect(saved == ExportPreset(name: "블로그", settings: settings))
        #expect(ExportPresetStore(suiteName: suiteName).presets == [saved])
    }

    @Test("같은 이름은 바꾸기로 했을 때만 바꾸고, 빈 이름은 저장하지 않아야 한다")
    func sameNameRule() throws {
        let store = ExportPresetStore(suiteName: suiteName)
        let (blog, backup) = (ExportSettings(), ExportSettings(quality: .original))
        _ = try store.save(ExportPreset(name: "블로그", settings: blog), replacing: false)
        #expect(throws: PhotoRepositoryError.presetNameTaken) {
            try store.save(ExportPreset(name: "블로그 ", settings: backup), replacing: false)
        }
        #expect(throws: PhotoRepositoryError.presetNameEmpty) {
            try store.save(ExportPreset(name: "  ", settings: backup), replacing: false)
        }
        _ = try store.save(ExportPreset(name: "블로그", settings: backup), replacing: true)
        #expect(store.presets == [ExportPreset(name: "블로그", settings: backup)])
    }

    @Test("읽지 못한 프리셋은 새로 저장할 때 덮지 않고 옆에 옮겨 두어야 한다")
    func unreadableIsSetAside() throws {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        let broken = Data("not json".utf8)
        defaults.set(broken, forKey: ExportPresetStore.key)
        let store = ExportPresetStore(suiteName: suiteName)
        #expect(store.presets.isEmpty)

        let saved = try store.save(ExportPreset(name: "블로그", settings: ExportSettings()), replacing: false)
        #expect(store.presets == [saved])
        #expect(defaults.data(forKey: ExportPresetStore.unreadableKey) == broken)
    }

    @Test("영상 화질이 없던 프리셋은 1080p로 읽어야 한다")
    func missingVideoReadsAs1080p() throws {
        var settings = ExportSettings(quality: .compressed(maxEdge: 1600), video: .p720)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any])
        json["video"] = nil
        settings = try JSONDecoder().decode(ExportSettings.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(settings.video == .p1080)
        #expect(settings.quality == .compressed(maxEdge: 1600))
    }
}
