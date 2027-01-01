import AVFoundation
import CoreImage
import Foundation
import ImageIO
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
        #expect(!SecretPlace.isFound(in: copy) && copy.range(of: Data("Jeju".utf8)) == nil)
        #expect(latitude.allSatisfy { copy.range(of: $0) == nil })
        #expect(after.shotAt == "2026:10:04 23:30:20")
        #expect(after.offset == "+09:00")
        #expect(after.pixels == before.pixels && after.size == before.size && after.orientation == 6)
        #expect(after.exif[kCGImagePropertyExifLensModel] as? String == "Test Lens")
        // 남기기로 한 정보가 아니면 위치가 아니어도 뺀다.
        #expect(after.exif[kCGImagePropertyExifDateTimeDigitized] == nil)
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
            .export(photos, settings: ExportSettings(quality: quality, packaging: .zip(keepsFolders: true), removesLocation: true))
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
        #expect(SecretPlace.isFound(in: data))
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
        #expect(!stripped.metadata.contains("Test"))
    }

    @Test("동영상의 정보가 위치뿐일 때, 빼고 나서 원본의 정보가 다시 복사되지 않아야 한다", arguments: [(AVFileType.mov, "mov"), (.mp4, "mp4")])
    func videoWithOnlyLocation(_ type: AVFileType, _ fileExtension: String) async throws {
        let data = try await videoData(type, onlyLocation: true)
        #expect(SecretPlace.isFound(in: data))
        var settings = original
        settings.removesLocation = true
        let photo = Photo.exported("a", data: data, fileExtension: fileExtension, mime: "video/\(fileExtension)", kind: .video)
        let result = try await export([photo], ["a": data], settings)
        #expect(result.failures.isEmpty)
        #expect(try !SecretPlace.isFound(in: only(result)))
    }

    /// 압축된 채로 읽은 화면.
    private func samples(_ data: Data, _ fileExtension: String, of type: AVMediaType = .video) async throws -> [Data] {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(fileExtension)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try #require(await asset.loadTracks(withMediaType: type).first), outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var samples: [Data] = []
        while let sample = output.copyNextSampleBuffer() {
            if let bytes = try sample.dataBuffer?.dataBytes() { samples.append(bytes) }
        }
        #expect(!samples.isEmpty)
        return samples
    }

    @Test("사진의 어느 자리에 위치가 있더라도, 위치를 빼고 만든 사본에는 남지 않고 픽셀은 원본과 같아야 한다", arguments: HiddenPhotoPlace.allCases)
    func hiddenPhotoPlaces(_ place: HiddenPhotoPlace) async throws {
        let data = place.jpeg
        #expect(SecretPlace.isFound(in: data))
        let copies = try await stripped(data, "jpg")
        #expect(!SecretPlace.isFound(in: copies.original) && !SecretPlace.isFound(in: copies.compressed))
        #expect(try ReadImage(copies.original).pixels == ReadImage(data).pixels)
    }

    @Test("위치를 나타내는 줄 모르는 이름으로 좌표를 적었을 때, 형식과 상관없이 사본에 남지 않아야 한다", arguments: [
        (UTType.jpeg, "jpg"), (.heic, "heic"), (.png, "png"), (.tiff, "tiff"),
    ])
    func geoTags(_ type: UTType, _ fileExtension: String) async throws {
        let data = imageData(type, hasLocation: false, hasGeoTags: true)
        #expect(try ReadImage(data).tagNames.contains("lat"))
        let copies = try await stripped(data, fileExtension)
        for copy in [copies.original, copies.compressed] {
            #expect(!SecretPlace.isFound(in: copy))
            #expect(try !ReadImage(copy).tagNames.contains { ["lat", "long"].contains($0) })
        }
        #expect(try ReadImage(copies.original).pixels == ReadImage(data).pixels)
    }

    @Test("PNG의 글 조각에 장소가 있을 때, 사본에 남지 않아야 한다")
    func pngText() async throws {
        let data = pngWithPlaceText()
        #expect(SecretPlace.isFound(in: data))
        let copies = try await stripped(data, "png")
        #expect(!SecretPlace.isFound(in: copies.original) && copies.original.range(of: Data("tEXt".utf8)) == nil)
        #expect(try ReadImage(copies.original).pixels == ReadImage(data).pixels)
    }

    @Test("JPG 뒤에 영상이 붙은 사진일 때, 위치를 빼면 영상은 잘라 내고 사진은 그대로여야 한다")
    func motionPhoto() async throws {
        let data = imageData(.jpeg) + (try await videoData(.mp4))
        let copies = try await stripped(data, "jpg")
        #expect(!SecretPlace.isFound(in: copies.original) && copies.original.range(of: Data("moov".utf8)) == nil)
        #expect(try ReadImage(copies.original).pixels == ReadImage(data).pixels)
    }

    @Test("HDR 사진에서 위치를 뺄 때, 밝기를 올리는 정보는 원본과 같아야 한다", arguments: [(UTType.jpeg, "jpg"), (.heic, "heic")])
    func hdr(_ type: UTType, _ fileExtension: String) async throws {
        let data = hdrImageData(type)
        let before = try #require(gainMap(of: data))
        let copy = try await stripped(data, fileExtension).original
        #expect(gainMap(of: copy) == before)
        // 게인맵이 남아도 밝기 값이 없으면 1.0, 곧 HDR이 아닌 사진으로 열린다.
        if #available(iOS 18, *) {
            let headroom = try #require(CIImage(data: data, options: [.expandToHDR: true])).contentHeadroom
            #expect(headroom > 1)
            #expect(CIImage(data: copy, options: [.expandToHDR: true])?.contentHeadroom == headroom)
        }
        #expect(try ReadImage(copy).shotAt == "2026:10:01 10:00:00")
        #expect(try ReadImage(copy).exif[kCGImagePropertyExifLensModel] as? String == "Test Lens")
        let maker = try #require(ReadImage(copy).properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any])
        #expect(Set(maker.keys) == ["33", "48"] && SecretPlace.isFound(in: data) && !SecretPlace.isFound(in: copy))
        #expect(try !ReadImage(copy).hasLocation && ReadImage(copy).pixels == ReadImage(data).pixels)
    }

    @Test("HDR HEIC에서 사진이 쓰지 않는 바이트에 위치가 있을 때, 그것만 지우고 사진과 밝기는 그대로여야 한다", arguments: UnusedHEIFBytes.allCases)
    func hdrWithUnusedBytes(_ place: UnusedHEIFBytes) async throws {
        let photo = hdrImageData(.heic)
        let data = try await place.added(to: photo)
        let result = try await export(
            [.exported("a", data: data, fileExtension: "heic")], ["a": data],
            ExportSettings(quality: .original, packaging: .each, removesLocation: true)
        )
        #expect(result.failures.isEmpty && result.exported.first?.notices == [])
        let copy = try only(result)
        #expect(SecretPlace.isFound(in: data) && !SecretPlace.isFound(in: copy))
        #expect(try ReadImage(copy).pixels == ReadImage(photo).pixels && gainMap(of: copy) == gainMap(of: photo))
        let maker = try ReadImage(copy).properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        #expect(Set(try #require(maker).keys) == ["33", "48"])
    }

    @Test("HEIC의 XMP 항목에 이름이 있을 때, 이름은 지우고 게인맵의 XMP는 남겨야 한다")
    func namedXMP() async throws {
        let data = heicWithNamedXMP(hdrImageData(.heic))
        #expect(data.range(of: Data("\(SecretPlace.city)\0application/rdf+xml".utf8)) != nil)
        #expect(gainMapTags(of: data).contains("HDRGainMapVersion"))
        let copy = try await stripped(data, "heic").original
        #expect(gainMapTags(of: copy).contains("HDRGainMapVersion"))
        #expect(!SecretPlace.isFound(in: copy))
        #expect(try ReadImage(copy).pixels == ReadImage(data).pixels)
    }

    @Test("사진 XMP의 HDR 이름공간에서 구조, 목록, 지어낸 이름, 모양이 다른 값, 게인맵 표시에 위치가 있을 때, 위치는 빠지고 정해진 HDR 값은 남아야 한다",
          arguments: HDRXMP.allCases, HDRXMP.File.allCases)
    func hdrXMP(_ shape: HDRXMP, _ file: HDRXMP.File) async throws {
        let data = shape.image(file)
        #expect(SecretPlace.isFound(in: data) == shape.hasPlace)
        let copies = try await stripped(data, file.fileExtension)
        for copy in [copies.original, copies.compressed] {
            #expect(!SecretPlace.isFound(in: copy))
            let values = HDRXMP.values(of: copy)
            #expect(values["HDRGainMapVersion"] == "65536")
            #expect(values["HDRGainMapHeadroom"] == (shape == .numbers ? "2.5" : nil))
            #expect(values["Extra"] == nil)
            let gainMapType = ShortHDRXMP.values(of: copy)["apdi:AuxiliaryImageType"]
            #expect(gainMapType == (shape == .gainMapType ? HDRXMP.gainMapURN : nil))
        }
    }

    @Test("HDR 값만 든 XMP가 한 줄로 짧게 적힌 JPG에서 원본 화질로 위치를 뺄 때, 사진이 빠지지 않고 HDR 값은 남아야 한다",
          arguments: ShortHDRXMP.allCases)
    func shortHDRXMP(_ shape: ShortHDRXMP) async throws {
        // 위치를 넣으면 ImageIO가 XMP 칸을 하나 더 만들어, 한 칸짜리 원본을 흉내 내지 못한다.
        let data = HDRXMP.jpeg(withXMP: shape.xmp, hasLocation: false)
        let result = try await export(
            [.exported("a", data: data, fileExtension: "jpg")], ["a": data],
            ExportSettings(quality: .original, packaging: .each, removesLocation: true)
        )
        #expect(result.failures.isEmpty)
        let copy = try only(result)
        // EXIF에서 읽어 낸 값도 함께 오므로 HDR 이름공간만 견준다.
        #expect(ShortHDRXMP.values(of: copy).filter { $0.key.hasPrefix("HDRGainMap:") || $0.key.hasPrefix("hdrgm:") } == shape.values)
        #expect(try ReadImage(copy).pixels == ReadImage(data).pixels)
    }

    @Test("HEIC에서 사진이 여러 조각이거나 겹칠 때, 사진이 쓰는 바이트는 남기고 나머지만 지워야 한다", arguments: HEIFItems.readable)
    func unusedHEIFBytes(_ file: HEIFItems) throws {
        let erased = try #require(try ImageInfoBlocks.erased(file.bytes, type: .heic))
        #expect(Array(erased[file.mdat]) == file.mdat.map { file.kept.contains($0) ? file.bytes[$0] : 0 })
        #expect(erased.count == file.bytes.count)
        #expect(try !ImageInfoBlocks.hasOnlyKept(Data(file.bytes), type: .heic) && ImageInfoBlocks.hasOnlyKept(Data(erased), type: .heic))
    }

    @Test("HEIC에서 어디까지 사진인지 알 수 없을 때, 바이트를 지우지 않고 읽을 수 없는 파일로 봐야 한다", arguments: HEIFItems.unclear)
    func unclearHEIF(_ file: HEIFItems) {
        #expect(throws: ExportCopyError.unsupported) { try ImageInfoBlocks.erased(file.bytes, type: .heic) }
    }

    @Test("HEIC의 구조 안에 글을 적을 수 있는 자리마다 지명이 있을 때, 모두 지워야 한다", arguments: HEIFItems.withText)
    func textInHEIF(_ file: HEIFItems) throws {
        #expect(SecretPlace.isFound(in: Data(file.bytes)))
        #expect(try !ImageInfoBlocks.hasOnlyKept(Data(file.bytes), type: .heic))
        let erased = Data(try #require(try ImageInfoBlocks.erased(file.bytes, type: .heic)))
        #expect(!SecretPlace.isFound(in: erased))
        #expect(try ImageInfoBlocks.hasOnlyKept(erased, type: .heic))
    }

    @Test("HDR 밝기 값을 적을 자리가 모자랄 때, 사진은 넣고 밝기가 빠졌다고 알려야 한다")
    func hdrWithoutRoom() async throws {
        // 바꾼 날짜와 시차가 들어가면서 EXIF가 원본보다 길어진다.
        let data = hdrImageData(.heic, hasOtherInfo: false)
        let photo = Photo.exported("a", data: data, fileExtension: "heic", override: changed)
        let result = try await export([photo], ["a": data], ExportSettings(quality: .original, packaging: .each, removesLocation: true))
        #expect(result.exported.first?.notices == [.hdrBrightnessLost])
        #expect(try gainMap(of: only(result)) == gainMap(of: data))
    }

    @Test("제조사 정보에 HDR 밝기 두 값 말고 다른 것이 있을 때, 남겨도 되는 정보로 보지 않아야 한다")
    func makerNoteWithOtherInfo() throws {
        let source = try #require(CGImageSourceCreateWithData(hdrImageData(.heic) as CFData, nil))
        // 표가 둘뿐인 EXIF. 뒤의 60바이트가 제조사 정보가 된다.
        let empty: [UInt8] = [0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 1, 0x87, 0x69, 0, 4, 0, 0, 0, 1, 0, 0, 0, 26, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let exif = Data(try #require(AppleHDR(source)?.added(to: empty)))
        #expect(KeptImageInfo.isOnlyKept(exif: exif))
        let note = Data(exif.suffix(60))
        #expect(AppleHDR.isOnlyBrightness(note))
        // 항목의 번호, 종류, 자리와 분수의 아래쪽. 값(위쪽)만 무엇이든 된다.
        for index in note.indices where !(44..<48).contains(index) && !(52..<56).contains(index) {
            var changed = note
            changed[index] ^= 0x10
            #expect(!AppleHDR.isOnlyBrightness(changed), "\(index)")
        }
        #expect(!AppleHDR.isOnlyBrightness(note + Data([0])) && !AppleHDR.isOnlyBrightness(note.dropLast()))
        #expect(!AppleHDR.isOnlyBrightness(Data()))
    }

    @Test("크기를 적은 값이 이상한 HEIC일 때, 앱이 꺼지지 않고 읽을 수 없는 파일로 봐야 한다", arguments: HEIFSkeleton.damaged)
    func damagedHEIF(_ file: HEIFSkeleton) throws {
        #expect(throws: ExportCopyError.self) { try ImageInfoBlocks(file.bytes, type: .heic) }
    }

    @Test("HEIC의 빈 속성에 글이 있을 때, 지우고 나서 남은 것이 없다고 봐야 한다")
    func freeProperty() throws {
        let bytes = HEIFSkeleton(testDescription: "", property: Data(SecretPlace.city.utf8)).bytes
        #expect(try !ImageInfoBlocks.hasOnlyKept(Data(bytes), type: .heic))
        let erased = try #require(try ImageInfoBlocks.erased(bytes, type: .heic))
        #expect(!SecretPlace.isFound(in: Data(erased)))
    }

    @Test("동영상의 어느 자리에 위치가 있더라도, 위치를 빼고 만든 사본에는 화면만 남아야 한다", arguments: HiddenVideoPlace.allCases)
    func hiddenVideoPlaces(_ place: HiddenVideoPlace) async throws {
        let data = try await place.movie()
        #expect(SecretPlace.isFound(in: data))
        let copy = try await stripped(data, place.fileExtension, kind: .video).original
        #expect(!SecretPlace.isFound(in: copy))
        #expect(try await tracks(copy, place.fileExtension).map(\.type) == [.video])
        #expect(try await samples(copy, place.fileExtension) == samples(data, place.fileExtension))
    }

    @Test("소리가 있고 세로로 찍은 동영상에서 위치를 뺄 때, 소리와 방향은 원본과 같아야 한다")
    func videoWithSound() async throws {
        let data = try await videoData(.mov, extra: .sound)
        let copy = try await stripped(data, "mov", kind: .video).original
        let (before, after) = (try await tracks(data, "mov"), try await tracks(copy, "mov"))
        #expect(after.map(\.type) == [.video, .audio])
        #expect(after.map(\.transform) == before.map(\.transform) && after[0].transform != .identity)
        #expect(try await samples(copy, "mov", of: .audio) == samples(data, "mov", of: .audio))
    }

    /// 위치 빼기를 켜고 원본 화질과 압축으로 만든 사본.
    private func stripped(_ data: Data, _ fileExtension: String, kind: Photo.Kind = .photo) async throws -> (original: Data, compressed: Data) {
        let photo = Photo.exported("a", data: data, fileExtension: fileExtension, mime: "\(kind == .video ? "video" : "image")/\(fileExtension)", kind: kind)
        func copy(_ quality: ExportSettings.Quality) async throws -> Data {
            try await only(export([photo], ["a": data], ExportSettings(quality: quality, packaging: .each, removesLocation: true)))
        }
        return (try await copy(.original), try await copy(.compressed(maxEdge: 160)))
    }

    private func tracks(_ data: Data, _ fileExtension: String) async throws -> [(type: AVMediaType, transform: CGAffineTransform)] {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(fileExtension)")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var tracks: [(AVMediaType, CGAffineTransform)] = []
        for track in try await AVURLAsset(url: url).load(.tracks) { tracks.append((track.mediaType, try await track.load(.preferredTransform))) }
        return tracks
    }

    @Test("위치를 뺐는지 확인할 수 없는 파일일 때, 넣지 않고 빼면서 이유를 알려야 한다")
    func locationNotRemovable() async throws {
        let broken = Data("not a photo".utf8)
        let files = [
            "broken": broken, "cut": imageData(.heic).dropLast(2_000), "gif": imageData(.gif, hasLocation: false),
            "pages": multiImageData(.tiff), "good": imageData(.jpeg), "clip": broken,
        ]
        var settings = original
        settings.removesLocation = true
        let result = try await export([
            .exported("broken", data: broken), .exported("cut", data: files["cut"]!, fileExtension: "heic"),
            .exported("gif", data: files["gif"]!, fileExtension: "gif"), .exported("pages", data: files["pages"]!, fileExtension: "tiff"),
            .exported("good", data: files["good"]!),
            .exported("clip", data: broken, fileExtension: "mov", mime: "video/quicktime", kind: .video),
        ], files, settings)
        #expect(result.failures == ["broken", "cut", "gif", "pages", "clip"].map { .init(photoId: $0, reason: .locationNotRemovable) })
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

    @Test("사본의 화면 프레임이 원본보다 적을 때, 다 쓰지 못한 사본으로 봐야 한다")
    func incompleteVideo() async throws {
        func file(_ data: Data) throws -> URL {
            let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
            try data.write(to: url)
            return url
        }
        let original = try file(try await videoData(.mov, extra: .sound))
        let fewer = try file(try await videoData(.mov, extra: .sound, frames: 3))
        let silent = try file(try await videoData(.mov))
        defer { for url in [original, fewer, silent] { try? FileManager.default.removeItem(at: url) } }
        #expect(await VideoCopy.isComplete(original, comparedTo: AVURLAsset(url: original)))
        #expect(await !VideoCopy.isComplete(fewer, comparedTo: AVURLAsset(url: original)))
        #expect(await !VideoCopy.isComplete(silent, comparedTo: AVURLAsset(url: original)))
    }

    @Test("공간이 모자라 샘플을 다 쓰지 못하고 표만 쓴 사본일 때, 다 쓰지 못한 사본으로 봐야 한다", arguments: [0, 4_000, -1])
    func cutSamples(_ kept: Int) async throws {
        let data = try await videoData(.mov, extra: .sound)
        let original = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        let cut = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        defer { for url in [original, cut] { try? FileManager.default.removeItem(at: url) } }
        try data.write(to: original)
        // 디스크가 찼을 때처럼 mdat의 앞부분만 남기고, 표(moov)는 그대로 붙인다. -1이면 마지막 1바이트만 빠진다.
        let bytes = [UInt8](data)
        let mdat = try #require(data.range(of: Data("mdat".utf8))).lowerBound - 4
        let size = bytes[mdat..<(mdat + 4)].reduce(0) { $0 << 8 | Int($1) }
        let content = kept < 0 ? size - 8 + kept : kept
        let header = withUnsafeBytes(of: UInt32(8 + content).bigEndian, Array.init) + Array("mdat".utf8)
        try Data(bytes[..<mdat] + header + bytes[(mdat + 8)..<(mdat + 8 + content)] + bytes[(mdat + size)...]).write(to: cut)

        #expect(try MovieFile(original).hasAllSamples() && !MovieFile(cut).hasAllSamples())
        #expect(await VideoCopy.isComplete(original, comparedTo: AVURLAsset(url: original)))
        #expect(await !VideoCopy.isComplete(cut, comparedTo: AVURLAsset(url: original)))
    }

    /// 시뮬레이터 사진 앱에 든 아이폰 샘플(4032×3024). 레포에 넣지 않고, 없으면 시험을 건너뛴다.
    static let iPhoneSample: URL? = {
        let home = NSHomeDirectory()
        guard let device = home.range(of: "/data/") else { return nil }
        let url = URL(filePath: String(home[..<device.upperBound]) + "Media/DCIM/100APPLE/IMG_0006.HEIC")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }()

    @Test("4032×3024 사진에서 위치를 빼고 압축할 때, ImageIO가 넣는 위치 표(AROT)가 있어도 빠지지 않아야 한다", arguments: [
        ExportSettings.Quality.compressed(maxEdge: 2048), .compressed(maxEdge: 1600), .compressed(maxEdge: 1080), .original,
    ])
    func bigPhoto(_ quality: ExportSettings.Quality) async throws {
        let data = imageData(.heic, width: 4032, height: 3024)
        let photo = Photo.exported("a", data: data, fileExtension: "heic")
        let result = try await export([photo], ["a": data], ExportSettings(quality: quality, packaging: .each, removesLocation: true))
        #expect(result.failures.isEmpty)
        #expect(try !ReadImage(only(result)).hasLocation)
    }

    @Test("시뮬레이터의 아이폰 샘플에서 위치를 뺄 때, 압축 크기와 상관없이 빠지지 않아야 한다", .enabled(if: iPhoneSample != nil), arguments: [
        ExportSettings.Quality.compressed(maxEdge: 2048), .compressed(maxEdge: 1600), .compressed(maxEdge: 1080), .original,
    ])
    func iPhonePhoto(_ quality: ExportSettings.Quality) async throws {
        let data = try Data(contentsOf: #require(Self.iPhoneSample))
        let photo = Photo.exported("a", data: data, fileExtension: "heic")
        let result = try await export([photo], ["a": data], ExportSettings(quality: quality, packaging: .each, removesLocation: true))
        #expect(result.failures.isEmpty)
        #expect(try !ReadImage(only(result)).hasLocation)
    }

    @Test("위치 표(AROT)의 모양이 다를 때, 남겨도 되는 정보로 보지 않아야 한다")
    func restartTable() async throws {
        let data = imageData(.heic, width: 4032, height: 3024)
        let result = try await export(
            [.exported("a", data: data, fileExtension: "heic")], ["a": data],
            ExportSettings(quality: .compressed(maxEdge: 2048), packaging: .each, removesLocation: true)
        )
        let jpeg = try only(result)
        let table = try #require(jpeg.range(of: Data("AROT\0\0".utf8)))
        #expect(try ImageInfoBlocks.hasOnlyKept(jpeg, type: .jpeg))
        let size = Int(jpeg[table.lowerBound - 2]) << 8 + Int(jpeg[table.lowerBound - 1]) - 2
        let count = jpeg[(table.upperBound)..<(table.upperBound + 4)].reduce(0) { $0 << 8 | Int($1) }
        // 개수, 첫 위치, 뒤의 빈칸에 글을 넣는다.
        for position in [table.upperBound + 3, table.upperBound + 4, table.lowerBound + 10 + count * 4] where position < table.lowerBound + size {
            var changed = jpeg
            changed[position] ^= 0x41
            #expect(try !ImageInfoBlocks.hasOnlyKept(changed, type: .jpeg), "\(position - table.lowerBound)")
        }
        // 개수를 하나 줄이고 마지막 위치를 지우면 모양은 맞지만 표시 하나를 빼고 고른 것이다.
        var fewer = jpeg
        let last = table.upperBound + 4 + (count - 1) * 4
        fewer.replaceSubrange(table.upperBound..<(table.upperBound + 4), with: withUnsafeBytes(of: UInt32(count - 1).bigEndian, Array.init))
        fewer.replaceSubrange(last..<(last + 4), with: [0, 0, 0, 0])
        #expect(try !ImageInfoBlocks.hasOnlyKept(fewer, type: .jpeg))
    }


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
        #expect(!copy.hasLocation && !SecretPlace.isFound(in: bytes))
        #expect(copy.shotAt == "2026:10:04 23:30:20" && copy.offset == "+09:00")

        settings.quality = .compressed(maxEdge: 2048)
        #expect(try await ReadImage(only(export([photo], ["a": data], settings))).size.max() == 320)
    }

    @Test("여러 장이 든 TIFF나 움직이는 GIF를 압축할 때, 첫 장만 넣었다고 알려야 한다", arguments: [(UTType.tiff, "tiff"), (.gif, "gif")])
    func onlyFirstImage(_ type: UTType, _ fileExtension: String) async throws {
        let settings = ExportSettings(quality: .compressed(maxEdge: 160), packaging: .each)
        func notices(_ data: Data) async throws -> [ExportResult.Notice]? {
            try await export([.exported("a", data: data, fileExtension: fileExtension)], ["a": data], settings).exported.first?.notices
        }
        #expect(try await notices(multiImageData(type)) == [.onlyFirstImage])
        #expect(try await notices(imageData(type)) == [])
    }

    @Test("압축에서 영상을 원본으로 고르면, 영상은 원본 화질 그대로 넣고 위치 빼기는 따라야 한다")
    func compressWithOriginalVideo() async throws {
        let video = try await videoData(.mov)
        let photo = Photo.exported("a", data: video, fileExtension: "mov", mime: "video/quicktime", kind: .video)
        var settings = ExportSettings(quality: .compressed(maxEdge: 160), video: .original, packaging: .each)
        let result = try await export([photo], ["a": video], settings)
        #expect(try only(result) == video)
        #expect(result.exported == [.init(photoId: "a", path: "20261002_1437.mov", notices: [])])

        settings.removesLocation = true
        #expect(try await !SecretPlace.isFound(in: only(export([photo], ["a": video], settings))))
    }

    // MARK: 영상 줄이기

    private func videoTracks(_ url: URL) async throws -> [(type: AVMediaType, size: CGSize, transform: CGAffineTransform, codec: FourCharCode, duration: Double, transfer: String?)] {
        var tracks: [(AVMediaType, CGSize, CGAffineTransform, FourCharCode, Double, String?)] = []
        for track in try await AVURLAsset(url: url).load(.tracks) {
            let (size, transform, formats, range) = try await track.load(.naturalSize, .preferredTransform, .formatDescriptions, .timeRange)
            let format = try #require(formats.first)
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            tracks.append((track.mediaType, size, transform, CMFormatDescriptionGetMediaSubType(format), range.duration.seconds, transfer))
        }
        return tracks
    }

    @Test("영상을 줄일 때, 고른 상자에 맞춘 H.264 MP4가 되고 세로 방향, 소리, 길이를 지키며 원본보다 작아야 한다", arguments: [
        (ExportSettings.Video.p1080, CGSize(width: 1080, height: 1920)), (.p720, CGSize(width: 720, height: 1280)),
    ])
    func compressVideo(_ video: ExportSettings.Video, _ size: CGSize) async throws {
        // 1920×1080으로 찍고 세로로 돌린 영상이라 1080×1920으로 보인다. 1080p에서는 크기가 그대로다.
        let data = try await videoData(.mov, extra: .sound, big: BigVideo())
        let photo = Photo.exported("a", data: data, fileExtension: "mov", mime: "video/quicktime", kind: .video)
        let result = try await export([photo], ["a": data], ExportSettings(quality: .compressed(maxEdge: 2048), video: video, packaging: .each))
        #expect(result.exported == [.init(photoId: "a", path: "20261002_1437.mp4", notices: [])])
        let file = try #require(result.files.first)
        #expect(try only(result).count < data.count)
        let tracks = try await videoTracks(file)
        #expect(tracks.map(\.type) == [.video, .audio])
        #expect(tracks[0].size == size && tracks[0].transform == .identity && tracks[0].codec == kCMVideoCodecType_H264)
        #expect(abs(tracks[0].duration - 1) < 0.1)
        #expect(tracks[1].codec == kAudioFormatMPEG4AAC)
        // 받은 원본과 중간 파일은 남지 않는다.
        #expect(leftovers.filter { $0.contains(".") } == ["\(file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent)/output/20261002_1437.mp4"])
    }

    @Test("줄일 상자는 원본보다 키우지 않고, 가로와 세로에 상관없이 긴 변과 짧은 변으로 맞추며 짝수여야 한다", arguments: [
        (ExportSettings.Video.p1080, 320, 240, 320, 240), (.p1080, 3840, 2160, 1920, 1080), (.p1080, 2160, 3840, 1080, 1920),
        (.p720, 1440, 1080, 960, 720), (.p720, 1920, 1080, 1280, 720), (.p1080, 1001, 501, 1000, 500), (.original, 3840, 2160, 3840, 2160),
    ])
    func videoSize(_ video: ExportSettings.Video, _ width: Int, _ height: Int, _ fittedWidth: Int, _ fittedHeight: Int) {
        let fitted = video.size(fitting: width, height)
        #expect(fitted.width == fittedWidth && fitted.height == fittedHeight)
    }

    @Test("줄인 영상이 원본보다 클 때, 원본 화질로 넣고 알려야 한다")
    func compressedLarger() async throws {
        let data = try await videoData(.mov)
        let photo = Photo.exported("a", data: data, fileExtension: "mov", mime: "video/quicktime", kind: .video)
        let exporter = PhotoExporter(originals: TestOriginals(data: ["a": data]), folders: [], workspace: workspace, videos: VideoCompression(
            compress: { _, copy, _, _, _, _ in try Data(count: data.count).write(to: copy) }
        ))
        let result = try await exporter.export([photo], settings: ExportSettings(quality: .compressed(maxEdge: 2048), packaging: .each))
        #expect(try only(result) == data)
        #expect(result.exported == [.init(photoId: "a", path: "20261002_1437.mov", notices: [.videoLargerWhenCompressed])])
    }

    @Test("줄인 영상에서 위치를 빼고 날짜를 쓸 때, 사본에 위치가 없고 바꾼 날짜가 있어야 하며 끄면 원본의 날짜가 남아야 한다")
    func compressVideoWithLocationAndDate() async throws {
        let data = try await videoData(.mov, big: BigVideo(frames: 10))
        #expect(SecretPlace.isFound(in: data))
        func copy(removesLocation: Bool, override: Date?) async throws -> (data: Data, metadata: [String]) {
            let photo = Photo.exported("a", data: data, fileExtension: "mov", mime: "video/quicktime", kind: .video, override: override)
            let result = try await export([photo], ["a": data], ExportSettings(
                quality: .compressed(maxEdge: 2048), packaging: .each, removesLocation: removesLocation
            ))
            #expect(result.exported.map { ($0.path as NSString).pathExtension } == ["mp4"] && result.exported.first?.notices == [])
            let asset = AVURLAsset(url: try #require(result.files.first))
            var values: [String] = []
            for format in try await asset.load(.availableMetadataFormats) {
                for item in try await asset.loadMetadata(for: format) { values.append(try await item.load(.stringValue) ?? "") }
            }
            return (try only(result), values)
        }

        let stripped = try await copy(removesLocation: true, override: changed)
        #expect(!SecretPlace.isFound(in: stripped.data))
        for trace in ["+33.", "126.3", "ISO6709", "loci"] { #expect(stripped.data.range(of: Data(trace.utf8)) == nil, "\(trace)") }
        #expect(movieCreation(stripped.data) == changed)
        #expect(stripped.metadata == ["2026-10-04T23:30:20+0900"])

        let kept = try await copy(removesLocation: false, override: nil)
        #expect(movieCreation(kept.data) == oldMovieDate)
        #expect(kept.metadata.contains("2026-10-01T10:00:00+0900"))
    }

    @Test("원본 영상의 어느 자리에 위치가 있더라도, 줄이면서 위치를 빼면 화면과 찍은 날만 남아야 한다", arguments: HiddenVideoPlace.allCases)
    func compressHiddenVideoPlaces(_ place: HiddenVideoPlace) async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(place.fileExtension)")
        let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { [url, copy].forEach { try? FileManager.default.removeItem(at: $0) } }
        try await place.movie().write(to: url)
        try await VideoCompressor.compress(url, to: copy, video: .p720, date: nil, removesLocation: true)
        #expect(try !SecretPlace.isFound(in: Data(contentsOf: copy)))
        #expect(try await videoTracks(copy).map(\.type) == [.video])
    }

    @Test("HDR 영상을 줄일 때, 보통 밝기(BT.709)로 바꿔야 한다")
    func compressHDR() async throws {
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        let copy = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        defer { [url, copy].forEach { try? FileManager.default.removeItem(at: $0) } }
        try await videoData(.mov, big: BigVideo(frames: 5, isHDR: true)).write(to: url)
        #expect(try await videoTracks(url).first?.transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        try await VideoCompressor.compress(url, to: copy, video: .p1080, date: nil, removesLocation: false)
        #expect(try await videoTracks(copy).first?.transfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String))
    }

    /// 앞의 몇 번은 앱이 뒤로 간 것처럼 끊고, 그 뒤로는 그대로 돌린다.
    private actor Interruptions {
        private(set) var restarts: [Photo.ID] = []
        private(set) var asked: [Photo.ID] = []
        private var remaining: Int
        private var answers: [Bool]

        init(_ count: Int, answers: [Bool] = []) {
            remaining = count
            self.answers = answers
        }

        func run(_ work: @Sendable () async throws -> Void) async throws {
            guard remaining == 0 else {
                remaining -= 1
                throw VideoInterrupted()
            }
            try await work()
        }

        func restart(_ photo: Photo) { restarts.append(photo.id) }

        func ask(_ photo: Photo) -> Bool {
            asked.append(photo.id)
            return answers.isEmpty ? false : answers.removeFirst()
        }
    }

    private func exporter(_ interruptions: Interruptions, _ data: [Photo.ID: Data]) -> PhotoExporter {
        PhotoExporter(originals: TestOriginals(data: data), folders: [], workspace: workspace, videos: VideoCompression(
            compress: { _, copy, _, _, _, _ in try Data(count: 10).write(to: copy) },
            whileActive: { try await interruptions.run($0) },
            restarting: { await interruptions.restart($0) },
            shouldRetry: { await interruptions.ask($0) }
        ))
    }

    @Test("영상을 줄이다 앱이 뒤로 갈 때, 한 번은 처음부터 다시 줄이고 연달아 끊기면 물어서 다시 줄이거나 원본으로 넣어야 한다")
    func interruptedVideo() async throws {
        let video = Data(count: 1_000)
        let photo = Photo.exported("v", data: video, fileExtension: "mov", mime: "video/quicktime", kind: .video)
        let settings = ExportSettings(quality: .compressed(maxEdge: 2048), packaging: .each)

        let once = Interruptions(1)
        let restarted = try await exporter(once, ["v": video]).export([photo], settings: settings)
        #expect(try only(restarted) == Data(count: 10) && restarted.exported.first?.path == "20261002_1437.mp4")
        #expect(await once.restarts == ["v"])
        #expect(await once.asked == [])

        // 두 번 끊기면 묻고, 다시 줄이기를 고르면 처음부터 다시 센다. 세 번째로 끊기면 묻지 않고 다시 줄인다.
        let retried = Interruptions(3, answers: [true])
        #expect(try await only(exporter(retried, ["v": video]).export([photo], settings: settings)) == Data(count: 10))
        #expect(await retried.restarts == ["v", "v"])
        #expect(await retried.asked == ["v"])

        let kept = Interruptions(2, answers: [false])
        let original = try await exporter(kept, ["v": video]).export([photo], settings: settings)
        #expect(try only(original) == video)
        #expect(original.exported == [.init(photoId: "v", path: "20261002_1437.mov", notices: [])])
        #expect(await kept.asked == ["v"])
    }

    @Test("영상을 줄이다 취소할 때, 다 줄인 영상은 남기고 남은 영상은 취소했다고 돌려줘야 한다")
    func cancelKeepsDoneVideos() async throws {
        let video = Data(count: 1_000)
        let photos = ["a", "b", "c"].map { Photo.exported($0, data: video, fileExtension: "mov", mime: "video/quicktime", kind: .video) }
        let gate = Gate()
        let exporter = PhotoExporter(
            originals: TestOriginals(data: ["a": video, "b": video, "c": video], gate: gate), folders: [], workspace: workspace,
            videos: VideoCompression(compress: { _, copy, _, _, _, _ in try Data(count: 10).write(to: copy) }),
            keepsDoneWhenCancelled: true
        )
        let task = Task { try await exporter.export(photos, settings: ExportSettings(quality: .compressed(maxEdge: 2048), packaging: .each)) }
        await gate.waitForCalls(1)
        await gate.open(1)
        await gate.waitForCalls(2)
        task.cancel()
        let result = try await task.value
        #expect(result.exported.map(\.photoId) == ["a"])
        #expect(result.failures == ["b", "c"].map { .init(photoId: $0, reason: .cancelled) })
        #expect(try only(result) == Data(count: 10))
        // 받던 원본은 지우고 다 줄인 파일만 남는다.
        #expect(leftovers.filter { $0.contains(".") }.count == 1)
        result.discard()
        #expect(leftovers.isEmpty)
    }

    // MARK: 실패와 취소

    @Test("일부를 받지 못하거나 받은 파일이 다를 때, 나머지는 넣고 빠진 사진마다 이유를 남겨야 한다")
    func failures() async throws {
        let data = imageData(.jpeg)
        let live = Photo.exported("live", data: data, kind: .live)
        let result = try await export(
            [.exported("missing", data: data), .exported("damaged", data: data), live],
            ["damaged": data.dropLast(), "live": data],
            ExportSettings(quality: .original, packaging: .zip(keepsFolders: true))
        )
        #expect(result.failures == [
            .init(photoId: "missing", reason: .originalUnavailable), .init(photoId: "damaged", reason: .originalDamaged),
        ])
        #expect(result.exported == [.init(photoId: "live", path: "20261002_1437.jpg", notices: [])])
        #expect(try readZip(#require(result.files.first)) == ["20261002_1437.jpg": data])
        // 중간 파일은 남지 않고 ZIP 하나만 있다.
        #expect(leftovers.filter { $0.contains(".") }.count == 1)
    }

    @Test("모두 실패할 때, 빈 ZIP을 만들지 않고 이유만 돌려줘야 한다")
    func allFailed() async throws {
        let result = try await export([.exported("a")], [:], ExportSettings(packaging: .zip(keepsFolders: true)))
        #expect(result.files.isEmpty && result.failures.count == 1 && leftovers.isEmpty)
    }

    @Test("두 번째 사진을 받다가 취소할 때, 실패한 사진으로 세지 않고 멈추며 임시 파일을 모두 지워야 한다")
    func cancel() async throws {
        let data = imageData(.jpeg)
        let gate = Gate()
        let exporter = PhotoExporter(originals: TestOriginals(data: ["a": data, "b": data], gate: gate), folders: [], workspace: workspace)
        let task = Task { try await exporter.export([.exported("a", data: data), .exported("b", data: data)], settings: ExportSettings(packaging: .zip(keepsFolders: true))) }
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
        await #expect(throws: CocoaError.self) { try await exporter.export([.exported("a"), .exported("b")], settings: ExportSettings(packaging: .zip(keepsFolders: true))) }
        #expect(leftovers.isEmpty)
    }

    /// 사본을 쓸 자리를 폴더가 차지하고 있어, 열 수 있는 사진인데 쓰지 못한다.
    private struct BlockedOriginals: OriginalFiles {
        let data: Data

        func copyOriginal(of photo: Photo, to url: URL) async throws {
            try data.write(to: url)
            let copy = url.deletingLastPathComponent().appending(path: "copy.jpg", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: copy.appending(path: "blocked"), withIntermediateDirectories: true)
        }

        func copyLiveVideo(of photo: Photo, to url: URL) async throws { throw URLError(.fileDoesNotExist) }
    }

    @Test("사본을 쓰지 못한 까닭을 모를 때, 빈 공간이 모자라면 전체를 멈추고 넉넉하면 그 사진만 빼야 한다")
    func outOfSpaceWhileCopying() async throws {
        let data = imageData(.jpeg)
        func exporter(free: Int) -> PhotoExporter {
            PhotoExporter(originals: BlockedOriginals(data: data), folders: [], workspace: workspace, freeSpace: { _ in free })
        }
        let error = await #expect(throws: CocoaError.self) {
            try await exporter(free: 1_000_000).export([.exported("a", data: data)], settings: ExportSettings(packaging: .zip(keepsFolders: true)))
        }
        #expect(error?.code == .fileWriteOutOfSpace && leftovers.isEmpty)
        let result = try await exporter(free: 1_000_000_000).export([.exported("a", data: data)], settings: ExportSettings(packaging: .zip(keepsFolders: true)))
        #expect(result.failures == [.init(photoId: "a", reason: .notCompressible)])
    }

    @Test("사본이 비었거나 잘렸을 때, 바꿀 것이 없어도 원본의 형식이 아니라 쓰기의 문제로 봐야 한다", arguments: [
        UTType.jpeg, .heic, .png,
    ], [0, 50, 99])
    func cutCopy(_ type: UTType, percent: Int) throws {
        let whole = imageData(type, hasLocation: false)
        let copy = URL.temporaryDirectory.appending(path: "cut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try whole.write(to: copy)
        try ImageCopy.verify(copy, type: type, date: nil, removesLocation: false)
        try whole.prefix(whole.count * percent / 100).write(to: copy)
        for removesLocation in [false, true] {
            #expect(throws: ExportCopyError.notApplied) {
                try ImageCopy.verify(copy, type: type, date: nil, removesLocation: removesLocation)
            }
        }
    }

    @Test("빈 공간이 적어도 지원하지 않는 형식이라 실패했을 때, 그 사진만 빼고 나머지는 넣어야 한다")
    func unsupportedWithLittleSpace() async throws {
        let data = [
            "gif": imageData(.gif, hasLocation: false), "jpg": imageData(.jpeg), "mov": Data("not a movie".utf8),
            // ImageIO로는 열리지만 구조가 끝까지 있지 않은 원본.
            "cut": imageData(.heic).dropLast(2_000),
        ]
        let exporter = PhotoExporter(originals: TestOriginals(data: data), folders: [], workspace: workspace, freeSpace: { _ in 40_000_000 })
        let result = try await exporter.export([
            .exported("gif", data: data["gif"]!, fileExtension: "gif"), .exported("cut", data: data["cut"]!, fileExtension: "heic"),
            .exported("jpg", data: data["jpg"]!),
            .exported("mov", data: data["mov"]!, fileExtension: "mov", mime: "video/quicktime", kind: .video),
        ], settings: ExportSettings(quality: .original, packaging: .each, removesLocation: true))
        #expect(result.failures == ["gif", "cut", "mov"].map { .init(photoId: $0, reason: .locationNotRemovable) })
        #expect(result.exported.map(\.photoId) == ["jpg"])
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
        let kept = try await export(photos, files, ExportSettings(quality: .original, packaging: .zip(keepsFolders: true)), folders: folders)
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
        let names = ["IMG_1.JPG", "img_1.jpg", "../../evil.jpg", "img_1_2.jpg", " .jpg", ".jpg", Self.longCharacter + ".jpg"]
        let photos = names.enumerated().map { Photo.exported("\($0)", data: data, fileName: $1) }
        let result = try await export(photos, Dictionary(uniqueKeysWithValues: photos.map { ($0.id, data) }), settings)
        #expect(result.exported.map(\.path) == [
            "IMG_1.JPG", "img_1_2.jpg", "_.._evil.jpg", "img_1_2_2.jpg", "이름 없음.jpg", "jpg.jpg", "이름 없음_2.jpg",
        ])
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
        // 잘린 끝에 점이 드러난다.
        #expect(ExportNames.safeName(String(repeating: "a", count: 239) + ".가나다라마바사") == String(repeating: "a", count: 239))
    }

    /// 기호를 200개 붙여 401바이트가 된 한 글자.
    private static let longCharacter = "e" + String(repeating: "\u{0301}\u{0323}", count: 100)

    @Test("한 글자가 240바이트를 넘는 폴더 이름일 때, 폴더 단계가 사라져 다른 사진을 덮지 않아야 한다")
    func longCharacterFolder() async throws {
        #expect(Self.longCharacter.count == 1 && ExportNames.safeName(Self.longCharacter) == "이름 없음")
        let files = ["1": Data("1".utf8), "2": Data("2".utf8)]
        let result = try await export(
            [.exported("1", data: files["1"]!, folderId: "trip"), .exported("2", data: files["2"]!, folderId: "long")], files,
            ExportSettings(quality: .original, packaging: .zip(keepsFolders: true)), folders: [Self.folder("trip", "여행"), Self.folder("long", Self.longCharacter, in: "trip")]
        )
        #expect(result.exported.map(\.path) == ["여행/20261002_1437.jpg", "여행/이름 없음/20261002_1437.jpg"])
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
        #expect(ExportSettings(quality: .original, packaging: .zip(keepsFolders: true)).estimatedSize(of: photos) == ExportSize(bytes: 5_000_000, isEstimate: true))
        let changedPhoto = Photo.exported("c", data: Data(count: 10), override: changed)
        #expect(original.estimatedSize(of: [changedPhoto]) == ExportSize(bytes: 10, isEstimate: true))
        var settings = original
        settings.removesLocation = true
        #expect(settings.estimatedSize(of: photos).isEstimate)
        // 4000×3000을 2000×1500으로 줄인다. 길이를 모르는 동영상은 원본 크기로 본다.
        settings.quality = .compressed(maxEdge: 2000)
        let video = Photo.exported("v", data: Data(count: 7), mime: "video/mp4", kind: .video)
        #expect(settings.estimatedSize(of: [photos[0], video]) == ExportSize(bytes: 1_050_007, isEstimate: true))
        // 10초짜리 4K 영상은 1080p에서 (6Mbps + 128kbps) × 10초 = 7,660,000바이트, 720p는 화면이 픽셀 수만큼 줄어 3,493,332바이트.
        let long = Photo.exported("long", data: Data(count: 50_000_000), mime: "video/mp4", kind: .video, width: 3840, height: 2160, durationMs: 10_000)
        #expect(settings.estimatedSize(of: [long]) == ExportSize(bytes: 7_660_000, isEstimate: true))
        settings.video = .p720
        #expect(settings.estimatedSize(of: [long]).bytes == 3_493_332)
        // 줄여도 원본보다 크면 원본을 넣으니 원본 크기를 넘지 않는다.
        let small = Photo.exported("small", data: Data(count: 100), mime: "video/mp4", kind: .video, durationMs: 10_000)
        #expect(settings.estimatedSize(of: [small]).bytes == 100)
        settings.video = .original
        #expect(settings.estimatedSize(of: [long]).bytes == 50_000_000)
        #expect(settings.estimatedSize(of: [.exported("s", width: 1000, height: 500)]).bytes == 175_000)
    }
}
