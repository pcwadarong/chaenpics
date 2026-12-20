import AVFoundation
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

@Suite(.timeLimit(.minutes(1)))
struct ExportTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let original = ExportSettings(quality: .original, packaging: .each)
    /// 10월 4일 23시 30분 20초(한국). UTC로는 같은 날 14시 30분이다.
    private let changed = Date(timeIntervalSince1970: 1_791_124_220)

    private func export(
        _ photos: [Photo], _ data: [Photo.ID: Data], _ settings: ExportSettings, folders: [Folder] = []
    ) async throws -> ExportResult {
        try await PhotoExporter(originals: TestOriginals(data: data), folders: folders, workspace: workspace)
            .export(photos, settings: settings)
    }

    private func only(_ result: ExportResult) throws -> Data { try Data(contentsOf: #require(result.files.first)) }

    private var leftovers: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: workspace.path)) ?? [] }

    // MARK: 원본

    @Test("원본을 고르고 바꿀 것이 없을 때, 각각과 ZIP으로 내보낸 파일의 SHA-256은 원본과 같아야 한다", arguments: [
        ExportSettings.Packaging.each, .zip(keepsFolders: true), .zip(keepsFolders: false),
    ])
    func originalBytes(_ packaging: ExportSettings.Packaging) async throws {
        let files = ["a": imageData(.jpeg), "b": imageData(.heic), "c": try await videoData(.mov)]
        let photos = [
            Photo.exported("a", data: files["a"]!),
            .exported("b", data: files["b"]!, fileExtension: "heic", mime: "image/heic"),
            .exported("c", data: files["c"]!, fileExtension: "mov", mime: "video/quicktime", kind: .video),
        ]
        var settings = original
        settings.packaging = packaging
        let result = try await export(photos, files, settings)

        let exported = packaging == .each
            ? try result.files.map { try Data(contentsOf: $0) } : try Array(readZip(#require(result.files.first)).values)
        #expect(Set(exported.map(\.sha256)) == Set(photos.map(\.sha256)))
        #expect(result.exported.count == 3 && result.failures.isEmpty)
        result.discard()
        #expect(leftovers.isEmpty)
    }

    @Test("위치 빼기를 켰지만 파일에 위치가 없을 때, 원본과 바이트가 같아야 한다")
    func noLocationToRemove() async throws {
        let data = imageData(.heic, hasLocation: false)
        var settings = original
        settings.removesLocation = true
        let result = try await export([.exported("a", data: data, fileExtension: "heic", mime: "image/heic")], ["a": data], settings)
        #expect(try only(result) == data)
    }

    // MARK: 위치와 날짜

    @Test("원본에서 위치를 빼고 날짜를 쓸 때, 사본에는 위치가 없고 바꾼 날짜가 있으며 픽셀은 원본과 같아야 한다", arguments: [
        (UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png"), (.tiff, "tiff"),
    ])
    func rewriteImage(_ type: UTType, _ fileExtension: String) async throws {
        let data = imageData(type)
        #expect(try ReadImage(data).hasLocation && ReadImage(data).orientation == 6)
        // 33도 27분을 적은 바이트. 표는 지워지고 값만 남았는지 본다.
        let latitude = [Data([0, 0, 0, 33, 0, 0, 0, 1, 0, 0, 0, 27]), Data([33, 0, 0, 0, 1, 0, 0, 0, 27, 0, 0, 0])]
        #expect(latitude.contains { data.range(of: $0) != nil })
        let photo = Photo.exported("a", data: data, fileExtension: fileExtension, override: changed)
        var settings = original
        settings.removesLocation = true
        let result = try await export([photo], ["a": data], settings)

        #expect(result.failures.isEmpty && result.exported.first?.notices == [])
        let copy = try only(result)
        let (before, after) = (try ReadImage(data), try ReadImage(copy))
        #expect(!after.hasLocation)
        #expect(!LocationMarkers.isFound(in: copy) && copy.range(of: Data("Jeju".utf8)) == nil)
        #expect(latitude.allSatisfy { copy.range(of: $0) == nil })
        #expect(after.shotAt == "2026:10:04 23:30:20")
        #expect(after.offset == "+09:00")
        #expect(after.pixels == before.pixels && after.size == before.size && after.orientation == 6)
        #expect(after.exif[kCGImagePropertyExifLensModel] as? String == "Test Lens")
        #expect(after.exif[kCGImagePropertyExifDateTimeDigitized] as? String == "2026:10:01 10:00:00")
    }

    @Test("기기에 보관한 원본에서 날짜와 위치를 바꿔 내보낼 때, 보관한 파일은 그대로 남아야 한다", arguments: [
        ExportSettings.Quality.original, .compressed(maxEdge: 160),
    ])
    func originalFileUntouched(_ quality: ExportSettings.Quality) async throws {
        let stored = URL.temporaryDirectory.appending(path: "stored-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: stored, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stored) }
        let data = ["jpg": imageData(.jpeg), "mov": try await videoData(.mov)]
        let files = Dictionary(uniqueKeysWithValues: data.keys.map { ($0, stored.appending(path: "original.\($0)")) })
        for (id, url) in files { try data[id]!.write(to: url) }

        let photos = data.map {
            Photo.exported($0, data: $1, fileExtension: $0, mime: $0 == "mov" ? "video/quicktime" : "image/jpeg", override: changed)
        }
        let result = try await PhotoExporter(originals: TestOriginals(files: files), folders: [], workspace: workspace)
            .export(photos, settings: ExportSettings(quality: quality, removesLocation: true))
        let copies = try readZip(#require(result.files.first))
        #expect(copies.count == 2 && copies.values.allSatisfy { !data.values.contains($0) })
        result.discard()
        for (id, url) in files { #expect(try Data(contentsOf: url).sha256 == data[id]!.sha256) }
    }

    @Test("날짜만 쓸 때, 사본의 위치는 그대로 남고 날짜만 바뀌어야 한다", arguments: [(UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png")])
    func dateOnly(_ type: UTType, _ fileExtension: String) async throws {
        let data = imageData(type)
        let result = try await export(
            [.exported("a", data: data, fileExtension: fileExtension, override: changed)], ["a": data], original
        )
        let copy = try ReadImage(only(result))
        #expect(copy.hasLocation && copy.shotAt == "2026:10:04 23:30:20")
    }

    @Test("날짜 쓰기를 껐거나 바꾼 날짜가 없을 때, 원본과 바이트가 같아야 한다")
    func dateNotWritten() async throws {
        let data = imageData(.jpeg)
        var off = original
        off.writesChangedDates = false
        #expect(try await only(export([.exported("a", data: data, override: changed)], ["a": data], off)) == data)
        #expect(try await only(export([.exported("a", data: data)], ["a": data], original)) == data)
    }

    @Test("동영상에서 위치를 빼고 날짜를 쓸 때, 사본의 정보에만 들어가고 화면은 다시 압축하지 않아야 한다", arguments: [
        (AVFileType.mov, "mov"), (.mp4, "mp4"),
    ])
    func rewriteVideo(_ type: AVFileType, _ fileExtension: String) async throws {
        let data = try await videoData(type)
        #expect(LocationMarkers.isFound(in: data))
        var settings = original
        settings.removesLocation = true
        func copy(override: Date?) async throws -> (data: Data, metadata: [String]) {
            let photo = Photo.exported(
                "a", data: data, fileExtension: fileExtension, mime: "video/\(fileExtension)", kind: .video, override: override
            )
            let result = try await export([photo], ["a": data], settings)
            #expect(result.failures.isEmpty && result.exported.first?.notices == [])
            let asset = AVURLAsset(url: try #require(result.files.first))
            var values: [String] = []
            for format in try await asset.load(.availableMetadataFormats) {
                for item in try await asset.loadMetadata(for: format) { values.append(try await item.load(.stringValue) ?? "") }
            }
            return (try only(result), values)
        }

        let stripped = try await copy(override: nil)
        for trace in ["+33.", "126.3", "ISO6709", "loci"] { #expect(stripped.data.range(of: Data(trace.utf8)) == nil, "\(trace)") }
        #expect(!stripped.metadata.contains { $0.contains("33.4") })
        #expect(movieCreation(stripped.data) == oldMovieDate)
        #expect(try await samples(stripped.data, fileExtension) == samples(data, fileExtension))

        let dated = try await copy(override: changed)
        #expect(movieCreation(dated.data) == changed)
        #expect(!dated.metadata.contains { $0.contains("2026-10-01") })
        #expect(stripped.metadata.contains("2026-10-01T10:00:00+0900"))
        #expect(dated.metadata.contains("2026-10-04T23:30:20+0900"))
        if type == .mov { #expect(stripped.metadata.contains("Test")) }
    }

    @Test("동영상의 정보가 위치뿐일 때, 빼고 나서 원본의 정보가 다시 복사되지 않아야 한다", arguments: [(AVFileType.mov, "mov"), (.mp4, "mp4")])
    func videoWithOnlyLocation(_ type: AVFileType, _ fileExtension: String) async throws {
        let data = try await videoData(type, onlyLocation: true)
        #expect(LocationMarkers.isFound(in: data))
        var settings = original
        settings.removesLocation = true
        let photo = Photo.exported("a", data: data, fileExtension: fileExtension, mime: "video/\(fileExtension)", kind: .video)
        let result = try await export([photo], ["a": data], settings)
        #expect(result.failures.isEmpty)
        #expect(try !LocationMarkers.isFound(in: only(result)))
    }

    /// 압축된 채로 읽은 화면.
    private func samples(_ data: Data, _ fileExtension: String) async throws -> [Data] {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(fileExtension)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try #require(await asset.loadTracks(withMediaType: .video).first), outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var samples: [Data] = []
        while let sample = output.copyNextSampleBuffer() {
            if let bytes = try sample.dataBuffer?.dataBytes() { samples.append(bytes) }
        }
        #expect(!samples.isEmpty)
        return samples
    }

    @Test("위치를 뺄 수 없는 파일일 때, 위치가 남은 채로 넣지 않고 빼면서 이유를 알려야 한다")
    func locationNotRemovable() async throws {
        // 움직이는 사진은 JPG 뒤에 영상이 붙어 있고, 사진 정보를 바꿔도 뒤의 영상은 그대로 남는다.
        let motion = imageData(.jpeg) + (try await videoData(.mp4))
        let broken = Data("not a photo".utf8)
        let good = imageData(.jpeg)
        var settings = original
        settings.removesLocation = true
        let result = try await export(
            [.exported("motion", data: motion), .exported("broken", data: broken), .exported("good", data: good),
             .exported("clip", data: broken, fileExtension: "mov", mime: "video/quicktime", kind: .video)],
            ["motion": motion, "broken": broken, "good": good, "clip": broken], settings
        )
        #expect(result.failures == ["motion", "broken", "clip"].map { .init(photoId: $0, reason: .locationNotRemovable) })
        #expect(result.exported.map(\.photoId) == ["good"] && result.files.count == 1)
    }

    @Test("날짜를 쓸 수 없는 형식일 때, 원본을 그대로 넣고 쓰지 못했다고 알려야 한다")
    func dateUnsupported() async throws {
        let data = imageData(.gif, hasLocation: false)
        let result = try await export([.exported("a", data: data, fileExtension: "gif", override: changed)], ["a": data], original)
        #expect(try only(result) == data)
        #expect(result.exported.first?.notices == [.dateNotWritten])
    }

    // MARK: 압축

    @Test("압축할 때, 긴 변이 정한 크기인 똑바로 선 JPG가 되고 위치와 날짜 설정도 따라야 한다", arguments: [
        (UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png"),
    ])
    func compress(_ type: UTType, _ fileExtension: String) async throws {
        let data = imageData(type)
        let photo = Photo.exported("a", data: data, fileExtension: fileExtension, override: changed)
        var settings = ExportSettings(quality: .compressed(maxEdge: 160), packaging: .each)
        let kept = try await export([photo], ["a": data], settings)
        #expect(try ReadImage(only(kept)).hasLocation)

        settings.removesLocation = true
        let result = try await export([photo], ["a": data], settings)
        let bytes = try only(result)
        let copy = try ReadImage(bytes)
        #expect(bytes.starts(with: [0xFF, 0xD8]) && result.files.first?.lastPathComponent == "20261004_2330.jpg")
        // 옆으로 누운 320×240이라 똑바로 세우면 세로가 길다.
        #expect(copy.size.max() == 160 && copy.size[1] == 160 && copy.orientation == 1)
        #expect(!copy.hasLocation && !LocationMarkers.isFound(in: bytes))
        #expect(copy.shotAt == "2026:10:04 23:30:20" && copy.offset == "+09:00")

        settings.quality = .compressed(maxEdge: 2048)
        #expect(try await ReadImage(only(export([photo], ["a": data], settings))).size.max() == 320)
    }

    @Test("압축에 동영상이 섞였을 때, 줄이지 않고 넣고 알리되 위치는 빼야 한다")
    func compressWithVideo() async throws {
        let video = try await videoData(.mov)
        let photo = Photo.exported("a", data: video, fileExtension: "mov", mime: "video/quicktime", kind: .video)
        var settings = ExportSettings(quality: .compressed(maxEdge: 160), packaging: .each)
        let result = try await export([photo], ["a": video], settings)
        #expect(try only(result) == video)
        #expect(result.exported == [.init(photoId: "a", path: "20261002_1437.mov", notices: [.videoNotCompressed])])

        settings.removesLocation = true
        #expect(try await !LocationMarkers.isFound(in: only(export([photo], ["a": video], settings))))
    }

    // MARK: 실패와 취소

    @Test("일부를 받지 못하거나 받은 파일이 다를 때, 나머지는 넣고 빠진 사진마다 이유를 남겨야 한다")
    func failures() async throws {
        let data = imageData(.jpeg)
        let live = Photo.exported("live", data: data, kind: .live)
        let result = try await export(
            [.exported("missing", data: data), .exported("damaged", data: data), live],
            ["damaged": data.dropLast(), "live": data],
            ExportSettings(quality: .original)
        )
        #expect(result.failures == [
            .init(photoId: "missing", reason: .originalUnavailable), .init(photoId: "damaged", reason: .originalDamaged),
        ])
        #expect(result.exported == [.init(photoId: "live", path: "20261002_1437.jpg", notices: [.livePhotoVideoMissing])])
        #expect(try readZip(#require(result.files.first)) == ["20261002_1437.jpg": data])
        // 중간 파일은 남지 않고 ZIP 하나만 있다.
        #expect(leftovers.filter { $0.contains(".") }.count == 1)
    }

    @Test("모두 실패할 때, 빈 ZIP을 만들지 않고 이유만 돌려줘야 한다")
    func allFailed() async throws {
        let result = try await export([.exported("a")], [:], ExportSettings())
        #expect(result.files.isEmpty && result.failures.count == 1 && leftovers.isEmpty)
    }

    @Test("두 번째 사진을 받다가 취소할 때, 실패한 사진으로 세지 않고 멈추며 임시 파일을 모두 지워야 한다")
    func cancel() async throws {
        let data = imageData(.jpeg)
        let gate = Gate()
        let exporter = PhotoExporter(originals: TestOriginals(data: ["a": data, "b": data], gate: gate), folders: [], workspace: workspace)
        let task = Task { try await exporter.export([.exported("a", data: data), .exported("b", data: data)], settings: ExportSettings()) }
        await gate.waitForCalls(1)
        await gate.open(1)
        await gate.waitForCalls(2)
        #expect(!leftovers.isEmpty)
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(leftovers.isEmpty)
    }

    @Test("저장 공간이 모자랄 때, 사진마다 실패로 넘기지 않고 전체를 멈추고 지워야 한다")
    func outOfSpace() async throws {
        let exporter = PhotoExporter(
            originals: TestOriginals(error: CocoaError(.fileWriteOutOfSpace)), folders: [], workspace: workspace
        )
        await #expect(throws: CocoaError.self) { try await exporter.export([.exported("a"), .exported("b")], settings: ExportSettings()) }
        #expect(leftovers.isEmpty)
    }

    // MARK: 이름과 폴더

    private static func folder(_ id: String, _ name: String, in parentId: String? = nil) -> Folder {
        Folder(id: id, parentId: parentId, name: name, sortOrder: 0, coverPhotoId: nil, offlinePinned: false, updatedAt: .now)
    }

    @Test("폴더 구조를 유지할 때, 맨 위 폴더부터의 경로에 들어가고 같은 이름은 덮지 않아야 한다")
    func folderStructure() async throws {
        let files = Dictionary(uniqueKeysWithValues: (1...5).map { ("\($0)", Data("\($0)".utf8)) })
        let folders = [
            Self.folder("trip", "여행"), Self.folder("jeju", "2026.10 제주", in: "trip"),
            Self.folder("slash", "a/b"), Self.folder("colon", "a:b"), Self.folder("dots", ".."),
        ]
        let photos = zip(["1", "2", "3", "4", "5"], ["jeju", "jeju", "slash", "colon", "dots"]).map {
            Photo.exported($0, data: files[$0]!, folderId: $1)
        }
        let kept = try await export(photos, files, ExportSettings(quality: .original), folders: folders)
        #expect(try readZip(#require(kept.files.first)) == [
            "여행/2026.10 제주/20261002_1437.jpg": files["1"], "여행/2026.10 제주/20261002_1437_2.jpg": files["2"],
            "a_b/20261002_1437.jpg": files["3"], "a_b_2/20261002_1437.jpg": files["4"], "이름 없음/20261002_1437.jpg": files["5"],
        ])
        let flat = try await export(photos, files, ExportSettings(quality: .original, packaging: .zip(keepsFolders: false)), folders: folders)
        #expect(Set(flat.exported.map(\.path)) == ["", "_2", "_3", "_4", "_5"].reduce(into: []) { $0.insert("20261002_1437\($1).jpg") })
        #expect(try readZip(#require(flat.files.first)).count == 5)
    }

    @Test("원래 이름을 고를 때, 쓸 수 없는 글자를 바꾸고 대소문자만 다른 이름도 겹친 것으로 봐야 한다")
    func originalNames() async throws {
        let data = imageData(.jpeg)
        var settings = original
        settings.naming = .original
        let names = ["IMG_1.JPG", "img_1.jpg", "../../evil.jpg", "img_1_2.jpg"]
        let photos = names.enumerated().map { Photo.exported("\($0)", data: data, fileName: $1) }
        let result = try await export(photos, Dictionary(uniqueKeysWithValues: photos.map { ($0.id, data) }), settings)
        #expect(result.exported.map(\.path) == ["IMG_1.JPG", "img_1_2.jpg", "_.._evil.jpg", "img_1_2_2.jpg"])
        #expect(try result.files.allSatisfy { try Data(contentsOf: $0) == data })

        settings.quality = .compressed(maxEdge: 160)
        let compressed = try await export([.exported("a", data: data, fileExtension: "heic", fileName: "IMG_7.HEIC")], ["a": data], settings)
        #expect(compressed.exported.map(\.path) == ["IMG_7.jpg"])
    }

    @Test("이름에 쓸 수 없는 글자가 있을 때, 폴더 하나나 파일 하나의 이름이 되어야 한다", arguments: [
        ("..", "이름 없음"), (".", "이름 없음"), ("  ", "이름 없음"), (".숨김", "숨김"), ("끝. ", "끝"), ("a/b\\c:d", "a_b_c_d"),
        ("줄\n바꿈\u{202E}", "줄_바꿈_"), ("제주".decomposedStringWithCanonicalMapping, "제주"), ("👨‍👩‍👧 가족", "👨‍👩‍👧 가족"),
    ])
    func safeNames(_ name: String, _ expected: String) {
        #expect(ExportNames.safeName(name).unicodeScalars.elementsEqual(expected.unicodeScalars))
    }

    @Test("한글 100자인 이름일 때, 확장자를 지키면서 255바이트 안으로 줄여야 한다")
    func longNames() {
        let name = ExportNames.safeName(String(repeating: "가", count: 100) + ".jpg")
        #expect(name.utf8.count <= 240 && name.hasSuffix("가.jpg"))
    }

    // MARK: 시각과 용량

    @Test("찍은 곳의 시차가 다를 때, 기기 시간대가 아니라 찍은 곳의 날짜와 시각으로 적어야 한다", arguments: [
        (540, "2026:10:05 00:10:20", "+09:00", "20261005_0010"), (-570, "2026:10:04 05:40:20", "-09:30", "20261004_0540"),
        (0, "2026:10:04 15:10:20", "+00:00", "20261004_1510"),
    ])
    func shotTime(_ tzOffset: Int, _ exif: String, _ offset: String, _ fileName: String) {
        let time = ShotTime(of: .exported("a", takenAt: Date(timeIntervalSince1970: 1_791_126_620), tzOffset: tzOffset))
        #expect(time.exifText == exif && time.offsetText == offset && time.fileNameText == fileName)
    }

    @Test("예상 용량은 원본을 그대로 각각 저장할 때만 정확하고, 나머지는 추정이라고 구별해야 한다")
    func estimatedSize() {
        let photos = [Photo.exported("a", data: Data(count: 3_000_000)), .exported("b", data: Data(count: 2_000_000))]
        #expect(original.estimatedSize(of: photos) == ExportSize(bytes: 5_000_000, isEstimate: false))
        #expect(ExportSettings(quality: .original).estimatedSize(of: photos) == ExportSize(bytes: 5_000_000, isEstimate: true))
        let changedPhoto = Photo.exported("c", data: Data(count: 10), override: changed)
        #expect(original.estimatedSize(of: [changedPhoto]) == ExportSize(bytes: 10, isEstimate: true))
        var settings = original
        settings.removesLocation = true
        #expect(settings.estimatedSize(of: photos).isEstimate)
        // 4000×3000을 2000×1500으로 줄인다. 동영상은 줄이지 않는다.
        settings.quality = .compressed(maxEdge: 2000)
        let video = Photo.exported("v", data: Data(count: 7), mime: "video/mp4", kind: .video)
        #expect(settings.estimatedSize(of: [photos[0], video]) == ExportSize(bytes: 1_050_007, isEstimate: true))
        #expect(settings.estimatedSize(of: [.exported("s", width: 1000, height: 500)]).bytes == 175_000)
    }
}
