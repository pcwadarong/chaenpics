import AVFoundation
import Foundation
import Testing
@testable import Chaenpics

/// 라이브 포토는 원본 화질이면 사진과 짧은 영상을 같은 이름의 두 파일로, 압축이면 사진만 내보낸다.
@Suite(.timeLimit(.minutes(1)))
struct ExportLivePhotoTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-live-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func export(
        _ photos: [Photo], originals: TestOriginals, _ settings: ExportSettings
    ) async throws -> ExportResult {
        try await PhotoExporter(originals: originals, folders: [], workspace: workspace).export(photos, settings: settings)
    }

    @Test("원본 화질일 때, 사진과 영상이 같은 이름의 두 파일로 들어가고 바이트는 저장한 것과 같아야 한다", arguments: [
        ExportSettings.Packaging.each, .zip(keepsFolders: false),
    ])
    func originalPair(_ packaging: ExportSettings.Packaging) async throws {
        let (image, video) = (imageData(.heic), try await videoData(.mov, hasLocation: false))
        let photo = Photo.exported("live", data: image, fileExtension: "heic", mime: "image/heic", liveVideo: video)
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image], liveVideos: ["live": video]),
            ExportSettings(quality: .original, packaging: packaging)
        )

        #expect(result.exported == [
            .init(photoId: "live", path: "20261002_1437.heic", videoPath: "20261002_1437.mov", notices: []),
        ])
        let files = packaging == .each
            ? Dictionary(uniqueKeysWithValues: try result.files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
            : try readZip(#require(result.files.first))
        #expect(files == ["20261002_1437.heic": image, "20261002_1437.mov": video])
        result.discard()
    }

    @Test("압축일 때, 사진만 JPG로 넣고 영상은 받지도 알리지도 않아야 한다")
    func compressedIsStill() async throws {
        let image = imageData(.heic)
        let photo = Photo.exported("live", data: image, fileExtension: "heic", mime: "image/heic", liveVideo: Data("영상".utf8))
        // 영상을 달라고 하면 실패하게 둔다. 받으려 했다면 알림이 남는다.
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image]),
            ExportSettings(quality: .compressed(maxEdge: 1080), packaging: .each)
        )

        #expect(result.exported == [.init(photoId: "live", path: "20261002_1437.jpg", notices: [])])
        #expect(result.files.map(\.lastPathComponent) == ["20261002_1437.jpg"])
        result.discard()
    }

    @Test("받은 영상이 이 사진의 것이 아닐 때, 사진만 넣고 알려야 한다")
    func otherPhotosVideoIsLeftOut() async throws {
        let image = imageData(.jpeg)
        let (mine, other) = (try await videoData(.mov, frames: 5), try await videoData(.mov, frames: 6))
        let photo = Photo.exported("live", data: image, liveVideo: mine)
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image], liveVideos: ["live": other]),
            ExportSettings(quality: .original, packaging: .each)
        )

        #expect(result.exported == [.init(photoId: "live", path: "20261002_1437.jpg", notices: [.liveVideoUnavailable])])
        #expect(result.files.map(\.lastPathComponent) == ["20261002_1437.jpg"])
        result.discard()
    }

    @Test("영상을 받지 못하면 알리고, 영상 키가 없는 라이브 포토는 화면처럼 사진으로 보고 알리지 않아야 한다")
    func missingVideo() async throws {
        let image = imageData(.jpeg)
        let unreachable = Photo.exported("a", data: image, liveVideo: Data("영상".utf8))
        let keyless = Photo.exported("b", data: image, kind: .live)
        let result = try await export(
            [unreachable, keyless], originals: TestOriginals(data: ["a": image, "b": image]),
            ExportSettings(quality: .original, packaging: .each)
        )

        #expect(result.failures.isEmpty)
        #expect(result.exported.map(\.notices) == [[.liveVideoUnavailable], []])
        #expect(result.exported.map(\.videoPath) == [nil, nil])
        result.discard()
    }

    @Test("위치 빼기와 날짜 쓰기를 켰을 때, 영상도 사진과 같은 규칙으로 사본을 만들어야 한다")
    func videoFollowsCopyRules() async throws {
        let (image, video) = (imageData(.jpeg), try await videoData(.mov))
        #expect(SecretPlace.isFound(in: video))
        let changed = Date(timeIntervalSince1970: 1_791_124_220)
        let photo = Photo.exported("live", data: image, override: changed, liveVideo: video)
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image], liveVideos: ["live": video]),
            ExportSettings(quality: .original, packaging: .each, writesChangedDates: true, removesLocation: true)
        )

        #expect(result.exported.map(\.notices) == [[]])
        let copy = try Data(contentsOf: #require(result.files.first { $0.pathExtension == "mov" }))
        #expect(!SecretPlace.isFound(in: copy))
        #expect(copy.range(of: Data("2026-10-04T23:30:20+0900".utf8)) != nil)
        result.discard()
    }

    @Test("영상의 위치를 모두 뺐는지 확인하지 못할 때, 영상은 넣지 않고 사진만 넣은 뒤 알려야 한다")
    func videoLocationNotRemovable() async throws {
        let image = imageData(.jpeg)
        // 열 수 없는 영상이라 위치를 뺀 사본을 만들 수 없다. 해시는 맞아서 받기까지는 된다.
        let broken = Data("영상이 아닌 바이트".utf8)
        let photo = Photo.exported("live", data: image, liveVideo: broken)
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image], liveVideos: ["live": broken]),
            ExportSettings(quality: .original, packaging: .each, removesLocation: true)
        )

        #expect(result.failures.isEmpty)
        #expect(result.exported.map(\.notices) == [[.liveVideoLocationNotRemovable]])
        #expect(result.files.map(\.pathExtension) == ["jpg"])
        result.discard()
    }

    @Test("원래 이름으로 내보낼 때, 영상은 사진 이름에 확장자의 대소문자까지 맞춰야 한다")
    func originalNames() async throws {
        let (image, video) = (imageData(.heic), try await videoData(.mov, hasLocation: false))
        let photo = Photo.exported(
            "live", data: image, fileExtension: "heic", mime: "image/heic", fileName: "IMG_4021.HEIC", liveVideo: video
        )
        let result = try await export(
            [photo], originals: TestOriginals(data: ["live": image], liveVideos: ["live": video]),
            ExportSettings(quality: .original, packaging: .each, naming: .original)
        )

        #expect(result.exported.map(\.path) == ["IMG_4021.HEIC"])
        #expect(result.exported.map(\.videoPath) == ["IMG_4021.MOV"])
        result.discard()
    }

    @Test("이름이 겹칠 때, 사진과 영상에 같은 번호가 붙어 짝이 어긋나지 않아야 한다")
    func pairedNames() {
        var names = ExportNames()
        #expect(names.path(for: "20261002_1437.mov") == "20261002_1437.mov")
        #expect(names.paths(for: "20261002_1437.heic", pairedWith: "mov") == ("20261002_1437_2.heic", "20261002_1437_2.mov"))
        #expect(names.paths(for: "20261002_1437.heic", pairedWith: "mov") == ("20261002_1437_3.heic", "20261002_1437_3.mov"))
        #expect(names.path(for: "20261002_1437.heic") == "20261002_1437.heic")
        #expect(names.paths(for: "a.jpg", pairedWith: "mov", in: "여행") == ("여행/a.jpg", "여행/a.mov"))
    }

    @Test("라이브 포토를 원본 화질로 내보낼 때, 예상 용량에 영상의 어림값이 더해져야 한다")
    func estimatedSize() {
        let photo = Photo.exported("live", data: Data(count: 1000), liveVideo: Data("영상".utf8))
        let original = ExportSettings(quality: .original, packaging: .each).estimatedSize(of: [photo])
        #expect(original == ExportSize(bytes: 1000 + ExportSettings.liveVideoBytes, isEstimate: true))
        let still = Photo.exported("still", data: Data(count: 1000))
        #expect(ExportSettings(quality: .original, packaging: .each).estimatedSize(of: [still]) == ExportSize(bytes: 1000, isEstimate: false))
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ExportLivePhotoFormTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-live-form-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test("목데이터의 라이브 포토를 원본으로 내보낼 때, 사진과 그 사진의 영상이 같은 이름으로 ZIP에 들어가야 한다")
    func mockLivePhoto() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let picked = try #require(library.photos.first { $0.id == "photo-03" })
        let form = ExportForm(photos: [picked], repository: repository, workspace: workspace)
        form.draft = ExportDraft(.init(quality: .original, packaging: .zip(keepsFolders: false), naming: .original))
        form.make()
        try await waitUntil { if case .sharing = form.phase { true } else { false } }
        guard case .sharing(let report) = form.phase else { return }

        let latest = try #require(try await repository.photosToExport(["photo-03"]).first)
        let files = try readZip(#require(report.result.files.first))
        #expect(Set(files.keys) == ["IMG_4021.HEIC", "IMG_4021.MOV"])
        #expect(files["IMG_4021.HEIC"]?.sha256 == latest.sha256)
        #expect(files["IMG_4021.MOV"]?.sha256 == latest.liveVideoSha256)
        form.finishSharing(report.result.files, .completed)
    }

    @Test("압축을 고르고 라이브 포토가 있을 때, 화질 줄 아래에 사진만 넣는다고 미리 보여야 한다")
    func compressedCaption() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let picked = library.photos.filter { ["photo-03", "photo-01"].contains($0.id) }
        let form = ExportForm(photos: picked, repository: repository, workspace: workspace)
        let screen = try HostedScreen(ExportSheet(form: form))
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.contains("압축") == true } }
        form.draft.isCompressed = true
        try await screen.find(ExportText.livePhotosAsStills)
        form.draft.isCompressed = false
        try await waitUntil { !screen.exists(ExportText.livePhotosAsStills) }
    }
}
