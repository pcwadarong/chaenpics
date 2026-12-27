import CoreImage
import Foundation
import ImageIO
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Chaenpics

/// 사진 복사. 클립보드에 그림 말고 다른 것(주소, 이름, 위치)이 새지 않는지, 받지 못한 사진을 몰래 바꿔 넣지 않는지 본다.
/// 시스템 클립보드 대신 이 시험만의 이름 붙은 클립보드를 쓴다. 그림은 모두 코드로 그린다.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct PhotoClipboardTests {
    private let workspace = URL.temporaryDirectory.appending(path: "photo-copy-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let pasteboard = UIPasteboard.withUniqueName()
    private let repository: ScriptedRepository
    private nonisolated static let turned = #"{"v":1,"turns":1}"#
    private nonisolated static let colored = #"{"v":1,"color":{"brightness":40}}"#

    init() throws { repository = ScriptedRepository(base: MockPhotoRepository(library: try .load())) }

    private var leftovers: [String] { (try? FileManager.default.subpathsOfDirectory(atPath: workspace.path)) ?? [] }

    /// 이름과 id에 찾기 쉬운 글자를 넣어, 그림 바이트에 남았는지 본다.
    private func photo(
        _ data: Data, edit: String? = nil, type: UTType = .heic, liveVideo: Data? = nil, id: String = "SECRETID-a"
    ) -> Photo {
        let ext = type == .heic ? "heic" : "jpg"
        var photo = Photo.exported(
            id, data: data, fileExtension: ext, mime: type.preferredMIMEType!, fileName: "SECRETNAME.\(ext)",
            width: 240, height: 320, liveVideo: liveVideo
        )
        photo.editJson = edit
        return photo
    }

    private func form(
        _ picked: Photo, _ data: Data?, latest: [Photo]? = nil, gate: Gate? = nil, liveVideos: [Photo.ID: Data] = [:]
    ) -> ExportForm {
        var repository = repository
        let originals = TestOriginals(data: data.map { [picked.id: $0] } ?? [:], gate: gate, liveVideos: liveVideos)
        repository.exported = (latest ?? [picked], originals)
        return ExportForm(photos: [picked], repository: repository, workspace: workspace, pasteboard: pasteboard)
    }

    private func finishCopying(_ form: ExportForm) async throws {
        for _ in 0..<3_000 {
            if case .copying = form.phase { try await Task.sleep(for: .milliseconds(10)) } else { return }
        }
        Issue.record("30초 안에 복사를 끝내지 못했다")
    }

    // MARK: 무엇을 복사하나

    @Test("한 장일 때만 복사할 수 있고, 동영상은 줄이 없으며 RAW와 JPEG 묶음은 표지를 복사해야 한다")
    func targets() throws {
        let still = Photo.exported("a")
        let video = Photo.exported("v", fileExtension: "mov", mime: "video/quicktime")
        var cover = Photo.exported("cover")
        var raw = Photo.exported("raw", fileExtension: "dng", mime: "image/x-adobe-dng")
        cover.bundleId = "b"
        raw.bundleId = "b"
        let live = Photo.exported("live", liveVideo: Data("영상".utf8))

        #expect(PhotoClipboard.target(of: [still])?.id == "a")
        #expect(PhotoClipboard.target(of: [live])?.id == "live")
        #expect(PhotoClipboard.target(of: [cover, raw])?.id == "cover")
        #expect(PhotoClipboard.target(of: [raw, cover])?.id == "cover")
        #expect(PhotoClipboard.target(of: [video]) == nil)
        #expect(PhotoClipboard.target(of: [still, live]) == nil)
        #expect(PhotoClipboard.target(of: []) == nil)
    }

    // MARK: 클립보드에 남는 것

    @Test("복사하면 클립보드에 JPG 그림 하나만 있고, 위치, 제조사 칸, XMP, 이름, id, 저장소 키가 남지 않아야 한다", arguments: [
        (UTType.heic, turned), (.jpeg, turned), (.heic, colored), (.jpeg, nil),
    ] as [(UTType, String?)])
    func onlyPicture(_ type: UTType, _ edit: String?) async throws {
        // GPS, IPTC 도시, 지어낸 회사의 XMP 좌표, 애플 제조사 칸의 지명과 HDR 밝기가 모두 든 사진.
        let data = hdrImageData(type)
        #expect(SecretPlace.isFound(in: data))
        #expect(try ReadImage(data).hasLocation)
        let picked = photo(data, edit: edit, type: type)
        pasteboard.string = "앞서 복사한 글"
        let form = form(picked, data)

        form.copyPhoto()
        try await finishCopying(form)

        #expect(form.didCopy && form.errorMessage == nil && form.isChoosing)
        // 항목 하나에 형식 하나. 글, 주소, 파일 이름 같은 다른 형식이 같이 들어가지 않는다.
        #expect(pasteboard.numberOfItems == 1)
        #expect(pasteboard.types == [UTType.jpeg.identifier])
        #expect(!pasteboard.hasStrings && !pasteboard.hasURLs)
        let copy = try #require(pasteboard.data(forPasteboardType: UTType.jpeg.identifier))
        let source = try #require(CGImageSourceCreateWithData(copy as CFData, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)

        let read = try ReadImage(copy)
        #expect(!read.hasLocation && !SecretPlace.isFound(in: copy))
        #expect(read.properties[kCGImagePropertyMakerAppleDictionary] == nil)
        #expect(read.properties[kCGImagePropertyIPTCDictionary] == nil)
        // ImageIO는 남긴 EXIF(제조사, 렌즈, 찍은 날, 크기)를 XMP에 한 번 더 적는다. 그 밖의 이름은 없어야 한다.
        let allowed: Set = [
            "Make", "Model", "Orientation", "XResolution", "YResolution", "ResolutionUnit", "DateCreated", "DateTimeOriginal",
            "PixelXDimension", "PixelYDimension", "ColorSpace", "LensModel", "ExifVersion", "FlashPixVersion", "ComponentsConfiguration",
            "SceneCaptureType",
            // ImageIO가 XMP가 있다고 붙이는 표시. 파일에 적힌 이름이 아니다.
            "hasXMP",
        ]
        #expect(Set(read.tagNames).isSubset(of: allowed), "\(Set(read.tagNames).subtracting(allowed))")
        for text in ["Jeju", "drone", "SECRETNAME", "SECRETID", picked.sha256, picked.r2Key, "originals/"] {
            #expect(copy.range(of: Data(text.utf8)) == nil, "\(text)가 남았다")
        }
        // 제조사 칸에 들어가는 밝기 값을 빼서 보통 밝기다.
        #expect(gainMap(of: copy) == nil)
        if #available(iOS 18, *) {
            #expect((CIImage(data: copy, options: [.expandToHDR: true])?.contentHeadroom ?? 1) == 1)
        }
        // 화면에 보이는 모습이다. 방향 6이라 240×320이고, 90도 돌리면 320×240이다.
        #expect(read.size == (edit == Self.turned ? [320, 240] : [240, 320]) && read.orientation == 1)
        #expect(leftovers.isEmpty, "받은 원본과 그린 파일은 지운다")
    }

    @Test("라이브 포토일 때, 짧은 영상은 받지 않고 사진만 복사해야 한다")
    func livePhotoIsStill() async throws {
        let data = imageData(.heic)
        let picked = photo(data, liveVideo: Data("영상".utf8))
        let form = form(picked, data)
        form.copyPhoto()
        try await finishCopying(form)
        #expect(form.didCopy)
        #expect(pasteboard.types == [UTType.jpeg.identifier] && pasteboard.numberOfItems == 1)
    }

    // MARK: 받지 못했을 때

    @Test("원본을 받지 못했거나 받은 파일이 다를 때, 다른 그림을 넣지 않고 클립보드를 그대로 두고 알려야 한다", arguments: [false, true])
    func originalMissing(_ isDamaged: Bool) async throws {
        let data = imageData(.heic)
        let picked = photo(data)
        pasteboard.string = "앞서 복사한 글"
        let form = form(picked, isDamaged ? imageData(.heic, width: 200) : nil)

        form.copyPhoto()
        try await finishCopying(form)

        #expect(!form.didCopy && form.isChoosing)
        #expect(form.errorMessage == (isDamaged ? ExportText.copyDamaged : ExportText.copyUnavailable))
        #expect(pasteboard.string == "앞서 복사한 글" && !pasteboard.hasImages)
        #expect(leftovers.isEmpty)
    }

    @Test("시트를 연 뒤 휴지통으로 갔을 때, 복사하지 않고 알려야 한다")
    func goneAfterOpening() async throws {
        let data = imageData(.heic)
        let form = form(photo(data), data, latest: [])
        form.copyPhoto()
        try await finishCopying(form)
        #expect(!form.didCopy && form.errorMessage == ExportText.notFound && pasteboard.numberOfItems == 0)
    }

    @Test("편집을 그리지 못할 때, 원본으로 바꿔 넣지 않고 알려야 한다")
    func notDrawn() async throws {
        let broken = Data("그림이 아닌 파일".utf8)
        let form = form(photo(broken, edit: Self.turned), broken)
        form.copyPhoto()
        try await finishCopying(form)
        #expect(!form.didCopy && form.errorMessage == ExportText.copyNotMade && pasteboard.numberOfItems == 0)
    }

    @Test("원본을 받는 동안 취소하거나 시트를 닫을 때, 받기가 끝나도 클립보드에 넣지 않아야 한다", arguments: [false, true])
    func cancelWhileDownloading(_ closesSheet: Bool) async throws {
        let data = imageData(.heic)
        let gate = Gate()
        let form = form(photo(data), data, gate: gate)

        form.copyPhoto()
        #expect({ if case .copying = form.phase { true } else { false } }())
        #expect(!form.isChoosing, "받는 동안 설정은 잠긴다")
        await gate.waitForCalls(1)
        if closesSheet { form.close() } else { form.cancel() }
        #expect(form.isChoosing)
        await gate.open(1)
        try await Task.sleep(for: .milliseconds(300))

        #expect(!form.didCopy && form.errorMessage == nil && pasteboard.numberOfItems == 0)
    }

    @Test("복사하는 동안 사진이 바뀌어도, 시트를 연 순간의 사진을 복사해야 한다")
    func copiesOpenedPhoto() async throws {
        // 연 뒤에 편집만 바뀐 같은 사진. 다른 사진(id)은 고르지 않는다.
        let data = imageData(.heic)
        let other = photo(imageData(.heic, width: 300), id: "SECRETID-b")
        var edited = photo(data)
        edited.editJson = Self.turned
        let form = form(photo(data), data, latest: [edited, other])
        form.copyPhoto()
        try await finishCopying(form)
        let copy = try #require(pasteboard.data(forPasteboardType: UTType.jpeg.identifier))
        #expect(try ReadImage(copy).size == [320, 240], "지금 편집으로 그린 같은 사진")
    }

    // MARK: 시트

    @Test("한 장의 시트에는 '사진 복사' 줄이 있고, 동영상이나 여러 장이면 없어야 한다")
    func sheetRow() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let stills = library.photos.filter { !$0.isVideoFile && !$0.isRaw && $0.bundleId == nil }
        let still = try #require(stills.first)
        let videos = library.photos.filter(\.isVideoFile)
        let video = try #require(videos.first)

        let single = try HostedScreen(ExportSheet(form: ExportForm(photos: [still], repository: repository, workspace: workspace)))
        try await single.find("사진 복사")

        for photos in [[video], [still, video]] {
            let screen = try HostedScreen(ExportSheet(form: ExportForm(photos: photos, repository: repository, workspace: workspace)))
            try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.contains("압축") == true } }
            #expect(!screen.exists("사진 복사"))
        }
    }
}
