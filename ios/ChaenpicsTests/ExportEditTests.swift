import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 내보내기와 새 사진으로 저장에 편집을 입히는 길(docs/PHOTO_EDIT.md 3절, 4-4, 7절 조각 5).
/// 원본 바이트, 해시 확인, 위치 빼기는 사진을 잃거나 위치가 새는 문제라 처음부터 하나씩 본다. 그림은 모두 코드로 그린다.
@Suite(.timeLimit(.minutes(1)))
struct ExportEditTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 10월 4일 23시 30분 20초(한국).
    private let changed = Date(timeIntervalSince1970: 1_791_124_220)
    private static let turned = #"{"v":1,"turns":1}"#
    private static let colored = #"{"v":1,"color":{"brightness":40}}"#

    private func export(
        _ photos: [Photo], _ originals: TestOriginals, _ settings: ExportSettings
    ) async throws -> ExportResult {
        try await PhotoExporter(originals: originals, folders: [], workspace: workspace).export(photos, settings: settings)
    }

    /// 파일 이름을 사진 id로 보려고 원래 파일 이름으로 내보낸다.
    private var original: ExportSettings { ExportSettings(quality: .original, packaging: .each, naming: .original) }

    private func files(_ result: ExportResult) throws -> [String: Data] {
        Dictionary(uniqueKeysWithValues: try result.files.map { ($0.lastPathComponent, try Data(contentsOf: $0)) })
    }

    private func photo(
        _ id: String, _ data: Data, edit: String?, fileExtension: String = "jpg", mime: String = "image/jpeg",
        override: Date? = nil, liveVideo: Data? = nil
    ) -> Photo {
        var photo = Photo.exported(
            id, data: data, fileExtension: fileExtension, mime: mime, override: override, width: 240, height: 320, liveVideo: liveVideo
        )
        photo.editJson = edit
        return photo
    }

    // MARK: 원본 화질

    @Test("원본 화질일 때, 편집한 사진은 기본으로 편집한 모습을 넣고 편집이 없는 사진은 원본 바이트 그대로여야 한다")
    func editedByDefault() async throws {
        // 320×240에 방향 6이라 방향을 적용하면 240×320이고, 90도 돌리면 320×240이다.
        let (a, b) = (imageData(.jpeg), imageData(.jpeg, width: 300))
        let result = try await export(
            [photo("a", a, edit: Self.turned), photo("b", b, edit: nil)], TestOriginals(data: ["a": a, "b": b]), original
        )

        #expect(result.failures.isEmpty && result.exported.allSatisfy(\.notices.isEmpty))
        let files = try files(result)
        let edited = try ReadImage(#require(files["a.jpg"]))
        #expect(edited.size == [320, 240] && edited.orientation == 1)
        #expect(edited.shotAt == "2026:10:01 10:00:00", "원본의 찍은 날을 옮긴다")
        // 받은 원본의 해시는 편집을 입히기 전에 맞춰 봤다. 그린 파일은 해시가 달라도 실패가 아니다.
        #expect(files["a.jpg"]?.sha256 != a.sha256)
        #expect(files["b.jpg"] == b)
    }

    @Test("원본 화질에서 '원본 파일'을 고를 때, 편집한 사진도 받은 원본과 바이트가 같아야 한다", arguments: [false, true])
    func originalFileKeepsBytes(_ isHEIC: Bool) async throws {
        let data = imageData(isHEIC ? .heic : .jpeg)
        let ext = isHEIC ? "heic" : "jpg"
        var settings = original
        settings.editedPhotos = .originalFile
        let result = try await export(
            [photo("a", data, edit: Self.colored, fileExtension: ext, mime: isHEIC ? "image/heic" : "image/jpeg")],
            TestOriginals(data: ["a": data]), settings
        )
        #expect(try files(result) == ["a.\(ext)": data])
        #expect(result.exported.first?.notices == [])
    }

    @Test("원본 화질의 편집한 모습일 때, HEIC는 HEIC로, PNG는 JPG로 다시 그려야 한다")
    func editedFormats() async throws {
        let (heic, png) = (imageData(.heic), imageData(.png))
        var settings = original
        settings.naming = .original
        let result = try await export(
            [
                photo("a", heic, edit: Self.turned, fileExtension: "heic", mime: "image/heic"),
                photo("b", png, edit: Self.turned, fileExtension: "png", mime: "image/png"),
            ],
            TestOriginals(data: ["a": heic, "b": png]), settings
        )
        let files = try files(result)
        #expect(Set(files.keys) == ["a.heic", "b.jpg"])
        let heicFile = try #require(files["a.heic"])
        let source = try #require(CGImageSourceCreateWithData(heicFile as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.heic.identifier)
    }

    // MARK: 압축

    @Test("압축일 때, 편집을 입힌 뒤 긴 변에 맞춘 JPG여야 한다")
    func compressedIsEdited() async throws {
        let data = imageData(.heic)
        // 방향 적용 240×320 → 왼쪽 절반 120×320 → 긴 변 160이면 60×160.
        let edit = #"{"v":1,"crop":{"x":0,"y":0,"w":0.5,"h":1}}"#
        let result = try await export(
            [photo("a", data, edit: edit, fileExtension: "heic", mime: "image/heic")], TestOriginals(data: ["a": data]),
            ExportSettings(quality: .compressed(maxEdge: 160), packaging: .each)
        )
        let file = try #require(try files(result)["20261002_1437.jpg"])
        #expect(try ReadImage(file).size == [60, 160] && ReadImage(file).orientation == 1)
        #expect(result.exported.first?.path == "20261002_1437.jpg")
    }

    // MARK: 해시, 실패

    @Test("받은 원본이 저장한 원본과 다를 때, 편집을 입히지 않고 그 사진을 빼야 한다")
    func damagedOriginalIsNotEdited() async throws {
        let data = imageData(.jpeg)
        let result = try await export(
            [photo("a", data, edit: Self.turned)], TestOriginals(data: ["a": imageData(.jpeg, width: 200)]), original
        )
        #expect(result.failures == [.init(photoId: "a", reason: .originalDamaged)] && result.files.isEmpty)
    }

    @Test("편집한 모습을 그리지 못할 때, 그 사진만 빼고 원본으로 바꿔 넣지 않아야 한다", arguments: [
        ExportSettings.Quality.original, .compressed(maxEdge: 1080),
    ])
    func failedEditIsLeftOut(_ quality: ExportSettings.Quality) async throws {
        let (broken, good) = (Data("그림이 아닌 파일".utf8), imageData(.jpeg))
        let result = try await export(
            [photo("broken", broken, edit: Self.turned), photo("good", good, edit: Self.turned)],
            TestOriginals(data: ["broken": broken, "good": good]), ExportSettings(quality: quality, packaging: .each)
        )
        #expect(result.failures == [.init(photoId: "broken", reason: .editNotApplied)])
        #expect(result.exported.map(\.photoId) == ["good"] && result.files.count == 1)
        #expect(try files(result).values.allSatisfy { $0 != broken })
    }

    // MARK: 위치와 날짜

    @Test("편집한 사진에서 위치를 빼고 날짜를 쓸 때, 제조사 칸과 XMP를 포함해 위치가 남지 않아야 한다", arguments: [
        (UTType.jpeg, ExportSettings.Quality.original), (.heic, .original), (.jpeg, .compressed(maxEdge: 160)), (.heic, .compressed(maxEdge: 160)),
    ])
    func locationRemoved(_ type: UTType, _ quality: ExportSettings.Quality) async throws {
        // GPS, IPTC 도시, 지어낸 회사의 XMP 좌표, 애플 제조사 칸의 지명, geo XMP가 모두 든 HDR 사진.
        let data = hdrImageData(type)
        let ext = type == .heic ? "heic" : "jpg"
        #expect(SecretPlace.isFound(in: data))
        #expect(try ReadImage(data).hasLocation)
        var settings = ExportSettings(quality: quality, packaging: .each)
        settings.removesLocation = true
        let result = try await export(
            [photo("a", data, edit: Self.turned, fileExtension: ext, mime: type.preferredMIMEType!, override: changed)],
            TestOriginals(data: ["a": data]), settings
        )

        #expect(result.failures.isEmpty && result.exported.first?.notices == [])
        let copy = try #require(try files(result).values.first)
        let read = try ReadImage(copy)
        #expect(!read.hasLocation && !SecretPlace.isFound(in: copy))
        #expect(copy.range(of: Data("Jeju".utf8)) == nil && copy.range(of: Data("drone".utf8)) == nil)
        // 제조사 칸은 원본 화질의 HDR 밝기 값 두 개만 옮긴다. 지명이 든 17번은 빠진다.
        let maker = read.properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any]
        #expect(quality == .original ? maker.map { Set($0.keys) } == ["33", "48"] : maker == nil)
        // 원본 화질은 게인맵과 밝기 값이 남아 HDR로 열린다. 압축은 지금처럼 보통 밝기 JPG다.
        if #available(iOS 18, *) {
            let headroom = CIImage(data: copy, options: [.expandToHDR: true])?.contentHeadroom ?? 1
            #expect(quality == .original ? headroom > 1 : headroom == 1)
        }
        #expect(read.shotAt == "2026:10:04 23:30:20" && read.offset == "+09:00")
        #expect(read.size == (quality == .original ? [320, 240] : [160, 120]) && read.orientation == 1)
    }

    @Test("편집한 사진에 위치를 빼지 않고 날짜만 쓸 때, 위치는 남고 바꾼 날짜가 있어야 한다")
    func dateWritten() async throws {
        let data = imageData(.jpeg)
        let result = try await export(
            [photo("a", data, edit: Self.turned, override: changed)], TestOriginals(data: ["a": data]), original
        )
        let read = try ReadImage(#require(try files(result).values.first))
        #expect(read.hasLocation && read.shotAt == "2026:10:04 23:30:20")
        #expect(result.exported.first?.notices == [])
    }

    // MARK: 라이브 포토, RAW, 모르는 편집

    @Test("편집한 라이브 포토일 때, 편집한 모습이면 사진만 넣고 알리며 원본 파일이면 사진과 영상 둘 다여야 한다", arguments: [
        ExportSettings.EditedPhotos.edited, .originalFile,
    ])
    func editedLivePhoto(_ choice: ExportSettings.EditedPhotos) async throws {
        let (image, video) = (imageData(.heic), try await videoData(.mov, hasLocation: false))
        var settings = original
        settings.editedPhotos = choice
        let result = try await export(
            [photo("live", image, edit: Self.turned, fileExtension: "heic", mime: "image/heic", liveVideo: video)],
            TestOriginals(data: ["live": image], liveVideos: ["live": video]), settings
        )
        let files = try files(result)
        switch choice {
        case .edited:
            #expect(Set(files.keys) == ["live.heic"])
            #expect(result.exported.first?.notices == [.liveVideoLeftOutForEdit])
        case .originalFile:
            #expect(files == ["live.heic": image, "live.mov": video])
            #expect(result.exported.first?.notices == [])
        }
    }

    @Test("RAW와 함께 찍은 사진일 때, 표지에만 편집을 입히고 RAW는 받은 그대로여야 한다")
    func bundledRawIsUntouched() async throws {
        let (jpeg, raw) = (imageData(.jpeg), Data("RAW 파일".utf8))
        var cover = photo("jpeg", jpeg, edit: Self.turned)
        cover.bundleId = "b"
        var rawPhoto = Photo.exported("raw", data: raw, fileExtension: "dng", mime: "image/x-adobe-dng")
        rawPhoto.bundleId = "b"
        let result = try await export([cover, rawPhoto], TestOriginals(data: ["jpeg": jpeg, "raw": raw]), original)
        let files = try files(result)
        #expect(files["jpeg.dng"] == raw)
        #expect(try ReadImage(#require(files["jpeg.jpg"])).size == [320, 240])
    }

    @Test("앱이 모르는 편집일 때, 화면처럼 편집 전 모습으로 넣고 알려야 한다")
    func unreadableEdit() async throws {
        let data = imageData(.jpeg)
        let result = try await export([photo("a", data, edit: #"{"v":2,"turns":1}"#)], TestOriginals(data: ["a": data]), original)
        #expect(try files(result).values.first == data)
        #expect(result.exported.first?.notices == [.editNotReadable])
    }

    // MARK: HDR

    @Test("HDR 사진을 돌리기만 했을 때, 게인맵에도 같은 기하를 입혀 밝은 자리가 같이 돌아야 한다", arguments: [
        (UTType.heic, 1), (.jpeg, 1), (.heic, 6),
    ])
    func hdrFollowsGeometry(_ type: UTType, _ orientation: Int) throws {
        let source = try file(hdrPatternData(type, orientation: orientation))
        let output = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(EditedImageFile.fileExtension(of: type))")
        var edit = PhotoEdit()
        edit.turns = 1
        let written = try EditedImageFile.write(source, edit: edit, to: output, type: type)

        #expect(written.hdr == .kept)
        let data = try Data(contentsOf: output)
        // 방향 1이면 밝은 자리는 왼쪽 위이고, 시계 방향으로 90도 돌리면 오른쪽 위로 간다.
        // 방향 6이면 저장된 왼쪽 위가 보이는 오른쪽 위이고, 90도 돌리면 오른쪽 아래로 간다.
        let bright = orientation == 1 ? (0.75, 0.25) : (0.75, 0.75)
        #expect(written.pixels == (orientation == 1 ? CGSize(width: 48, height: 64) : CGSize(width: 64, height: 48)))
        for x in [0.25, 0.75] {
            for y in [0.25, 0.75] {
                let level = try hdrLevel(data, x: x, y: y)
                #expect((x, y) == bright ? level > 1.5 : level < 1.2, "\(x), \(y): \(level)")
            }
        }
        #expect(try ReadImage(data).orientation == 1)
    }

    @Test("HDR 사진을 돌리기만 하고 날짜만 쓸 때, 게인맵과 밝기 값이 남아야 한다")
    func hdrKeptWithDate() async throws {
        let data = try hdrPatternData(.heic)
        let result = try await export(
            [photo("a", data, edit: Self.turned, fileExtension: "heic", mime: "image/heic", override: changed)],
            TestOriginals(data: ["a": data]), original
        )
        #expect(result.exported.first?.notices == [])
        let copy = try #require(try files(result).values.first)
        #expect(try ReadImage(copy).shotAt == "2026:10:04 23:30:20" && hdrLevel(copy, x: 0.75, y: 0.25) > 1.5)
    }

    @Test("HDR 사진에 색 보정이 있을 때, 게인맵을 빼고 원본 화질 내보내기 결과에 알려야 한다")
    func hdrDroppedByColor() async throws {
        let data = try hdrPatternData(.heic)
        let result = try await export(
            [photo("a", data, edit: Self.colored, fileExtension: "heic", mime: "image/heic")], TestOriginals(data: ["a": data]), original
        )
        #expect(result.exported.first?.notices == [.hdrDroppedByColor])
        let copy = try #require(try files(result).values.first)
        #expect(!EditedImageFile.hasGainMap(CGImageSourceCreateWithData(copy as CFData, nil)!))
    }

    @Test("HDR 사진을 돌리기만 하고 원본 화질로 위치를 뺄 때, 게인맵은 남고 위치는 빠져야 한다")
    func hdrKeptWithoutLocation() async throws {
        let data = try hdrPatternData(.heic)
        #expect(try ReadImage(data).hasLocation)
        var settings = original
        settings.removesLocation = true
        let result = try await export(
            [photo("a", data, edit: Self.turned, fileExtension: "heic", mime: "image/heic")], TestOriginals(data: ["a": data]), settings
        )
        #expect(result.failures.isEmpty && result.exported.first?.notices == [])
        let copy = try #require(try files(result).values.first)
        #expect(EditedImageFile.hasGainMap(CGImageSourceCreateWithData(copy as CFData, nil)!))
        #expect(try !ReadImage(copy).hasLocation && hdrLevel(copy, x: 0.75, y: 0.25) > 1.5)
    }

    // MARK: 시트의 값

    @Test("압축으로 바꿀 때, 편집한 사진 값은 편집한 모습으로 두고 원본으로 돌아오면 고른 값이 남아야 한다")
    func draftKeepsChoice() throws {
        var draft = ExportDraft(original)
        draft.editedPhotos = .originalFile
        draft.isCompressed = true
        #expect(draft.settings?.editedPhotos == .edited)
        draft.isCompressed = false
        #expect(draft.settings?.editedPhotos == .originalFile)

        // 이 칸이 없던 프리셋은 편집한 모습으로 읽는다.
        let old = Data(#"{"quality":{"original":{}},"packaging":{"each":{}},"writesChangedDates":true,"removesLocation":false,"naming":{"takenAt":{}}}"#.utf8)
        #expect(try JSONDecoder().decode(ExportSettings.self, from: old).editedPhotos == .edited)
    }

    @Test("파일 이름 예시는 편집한 모습이면 다시 그린 형식의 확장자여야 한다")
    func exampleName() {
        let png = photo("a", Data(), edit: Self.turned, fileExtension: "png", mime: "image/png")
        let heic = photo("b", Data(), edit: Self.turned, fileExtension: "heic", mime: "image/heic")
        var draft = ExportDraft(original)
        #expect(draft.exampleName(of: png) == "a.jpg" && draft.exampleName(of: heic) == "b.heic")
        draft.editedPhotos = .originalFile
        #expect(draft.exampleName(of: png) == "a.png")
    }

    @Test("편집한 사진 줄은 모습을 바꾸는 편집이 있는 사진이나 동영상(RAW 빼고)이 있을 때만 보여야 한다") @MainActor
    func editedRowShows() {
        func form(_ photos: [Photo]) -> ExportForm { ExportForm(photos: photos, repository: MockPhotoRepository(library: try! .load())) }
        let edited = photo("a", Data(), edit: Self.turned)
        var video = Photo.exported("v", fileExtension: "mov", mime: "video/quicktime", kind: .video)
        video.editJson = Self.turned
        #expect(form([edited]).hasEditedPhotos)
        // 돌린 동영상도 원본 화질에서 편집한 모습과 원본 파일을 고른다.
        #expect(form([video]).hasEditedPhotos)
        #expect(!form([photo("b", Data(), edit: nil), photo("c", Data(), edit: #"{"v":2}"#)]).hasEditedPhotos)
    }

    @Test("편집한 사진의 예상 용량은 '약'이 붙고, 압축이면 자른 크기로 어림해야 한다")
    func estimatedSize() {
        let edited = photo("a", Data(count: 1000), edit: #"{"v":1,"crop":{"x":0,"y":0,"w":0.5,"h":1}}"#)
        #expect(original.estimatedSize(of: [edited]) == ExportSize(bytes: 1000, isEstimate: true))
        let compressed = ExportSettings(quality: .compressed(maxEdge: 2048), packaging: .each)
        // 240×320의 왼쪽 절반 120×320을 줄이지 않는다.
        #expect(compressed.estimatedSize(of: [edited]).bytes == Int(120.0 * 320 * 0.35))
    }

    // MARK: 도구

    private func file(_ data: Data) throws -> URL {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try data.write(to: url)
        return url
    }
}

/// 새 사진으로 저장도 같은 HDR 규칙을 따른다(docs/PHOTO_EDIT.md 5절).
@Suite(.timeLimit(.minutes(1)))
struct EditCopyHDRTests {
    private let work = URL.temporaryDirectory.appending(path: "edit-copy-hdr-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test("HDR 사진을 새 사진으로 저장할 때, 돌리기만 했으면 게인맵을 남기고 색 보정이 있으면 빼고 알려야 한다", arguments: [false, true])
    @MainActor func saveAsNewHDR(_ changesColor: Bool) async throws {
        let data = try hdrPatternData(.heic)
        let base = Photo.exported("base-1", data: data, fileExtension: "heic", mime: "image/heic", width: 64, height: 48)
        var edit = PhotoEdit()
        if changesColor { edit.color[PhotoColor.Item.brightness.rawValue] = 30 } else { edit.turns = 1 }
        let (folder, copy) = try await EditCopyMaker.make(
            base: base, edit: edit, tagIds: [], saveId: UUID().uuidString.lowercased(),
            originals: TestOriginals(data: [base.id: data]), in: work
        )
        let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: copy.original) as CFURL, nil))
        #expect(EditedImageFile.hasGainMap(source) == !changesColor)
        #expect(copy.hdr == (changesColor ? .droppedByColor : .kept))

        var saved = copy
        saved.state = .saved(photoId: "new-1")
        let message = EditCopies.notice(for: saved).message
        #expect(message == (changesColor ? "새 사진으로 저장했어요. 색을 보정해서 HDR 밝기는 빠졌어요" : "새 사진으로 저장했어요"))
    }
}

/// 왼쪽 위 4분의 1만 HDR로 밝은 64×48 무늬. 코드로 그린 그림이고, 위치와 찍은 날을 정보에 넣는다.
/// 아이폰처럼 애플 게인맵(32×24, 왼쪽 위만 255)을 붙이고 얼마나 밝힐지는 제조사 칸 33번과 48번에 적는다.
func hdrPatternData(_ type: UTType, orientation: Int = 1) throws -> Data {
    let context = CGContext(
        data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let metadata = CGImageMetadataCreateMutable()
    CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.apple.com/HDRGainMap/1.0/" as CFString, "HDRGainMap" as CFString, nil)
    CGImageMetadataSetValueWithPath(metadata, nil, "HDRGainMap:HDRGainMapVersion" as CFString, "65536" as CFString)
    let gainMap: [CFString: Any] = [
        kCGImageAuxiliaryDataInfoData: Data((0..<24).flatMap { row in (0..<32).map { column in UInt8(row < 12 && column < 16 ? 255 : 0) } }),
        kCGImageAuxiliaryDataInfoDataDescription: [
            "PixelFormat": kCVPixelFormatType_OneComponent8, "Width": 32, "Height": 24, "BytesPerRow": 32,
        ],
        kCGImageAuxiliaryDataInfoMetadata: metadata,
    ]
    let data = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, context.makeImage()!, [
        kCGImagePropertyMakerAppleDictionary: ["33": 1.0, "48": 0.0],
        kCGImagePropertyOrientation: orientation,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:10:01 10:00:00"],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 33.46, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 126.31, kCGImagePropertyGPSLongitudeRef: "E",
        ],
    ] as CFDictionary)
    CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeHDRGainMap, gainMap as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let made = data as Data
    // `hdrLevel`은 방향을 적용하지 않고 읽어서, 저장된 왼쪽 위를 본다.
    try #require(try hdrLevel(made, x: 0.25, y: 0.25) > 1.5, "시험 그림의 밝은 자리가 HDR로 밝아야 한다")
    try #require(try hdrLevel(made, x: 0.75, y: 0.75) < 1.2)
    return made
}

/// HDR로 풀었을 때 화면 좌표(왼쪽 위 원점, 0~1)의 밝기. 1보다 크면 보통 밝기보다 밝다.
func hdrLevel(_ data: Data, x: Double, y: Double) throws -> Float {
    let image = try #require(CIImage(data: data, options: [.expandToHDR: true]))
    let extent = image.extent
    let point = CGRect(x: extent.minX + (extent.width * x).rounded(.down), y: extent.minY + (extent.height * (1 - y)).rounded(.down), width: 1, height: 1)
    var pixel = [Float](repeating: 0, count: 4)
    let linear = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
    CIContext().render(image, toBitmap: &pixel, rowBytes: 16, bounds: point, format: .RGBAf, colorSpace: linear)
    return pixel[0]
}
