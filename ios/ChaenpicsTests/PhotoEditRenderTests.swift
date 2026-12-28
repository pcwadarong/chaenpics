import Foundation
import Testing
import UIKit
@testable import Chaenpics

/// api, web 시험과 같이 읽는 고정값 파일(docs/fixtures/photo-edit-v1.json).
private struct Fixtures: Decodable {
    struct Normalized: Decodable {
        let name: String
        let input: JSONValue
        let output: String?
    }

    struct Invalid: Decodable {
        let name: String
        let input: JSONValue
    }

    struct Geometry: Decodable {
        let name: String
        let size: [Double]
        let edit: JSONValue
        let scale: Double
        let turned: [Double]
        let corners: [[Double]]
    }

    let normalize: [Normalized]
    let invalid: [Invalid]
    let geometry: [Geometry]

    static func load() throws -> Fixtures {
        let bundle = Bundle(for: BundleToken.self)
        let url = try #require(bundle.url(forResource: "photo-edit-v1", withExtension: "json"))
        return try JSONDecoder().decode(Fixtures.self, from: Data(contentsOf: url))
    }
}

private final class BundleToken {}

/// 고정값의 `input`, `edit`를 글자로 되돌리려고 JSON을 그대로 들고 있는다.
private struct JSONValue: Decodable {
    let text: String

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer().decode(AnyJSON.self)
        text = String(decoding: try JSONSerialization.data(withJSONObject: value.object, options: [.fragmentsAllowed]), as: UTF8.self)
    }
}

private struct AnyJSON: Decodable {
    let object: Any

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            object = NSNull()
        } else if let bool = try? container.decode(Bool.self) {
            object = bool
        } else if let number = try? container.decode(Double.self) {
            object = number
        } else if let text = try? container.decode(String.self) {
            object = text
        } else if let array = try? container.decode([AnyJSON].self) {
            object = array.map(\.object)
        } else {
            object = try container.decode([String: AnyJSON].self).mapValues(\.object)
        }
    }
}

private func edit(_ json: String) throws -> PhotoEdit {
    guard case .edited(let edit) = PhotoEdit.read(json) else {
        Issue.record("풀리지 않음: \(json)")
        throw CancellationError()
    }
    return edit
}

@Suite(.timeLimit(.minutes(1)))
struct PhotoEditReadingTests {
    /// 끝난 기준: 기하 고정값. 원본 크기와 편집에서 s, W2×H2, 네 꼭짓점이 0.5픽셀 안에서 같다.
    @Test(arguments: try Fixtures.load().geometry.map { ($0.name, $0) })
    fileprivate func geometryMatchesFixture(_ name: String, _ fixture: Fixtures.Geometry) throws {
        let edit = try edit(fixture.edit.text)
        let size = CGSize(width: fixture.size[0], height: fixture.size[1])
        let turned = edit.turnedSize(of: size)

        #expect(turned == CGSize(width: fixture.turned[0], height: fixture.turned[1]), "\(name)")
        #expect(abs(edit.angleScale(in: turned) - fixture.scale) < 0.00001, "\(name)")
        let corners = edit.corners(in: size)
        #expect(corners.count == 4)
        for (corner, expected) in zip(corners, fixture.corners) {
            #expect(abs(corner.x - expected[0]) <= 0.5 && abs(corner.y - expected[1]) <= 0.5, "\(name): \(corner) ≠ \(expected)")
        }
    }

    /// 서버가 정규화해 주는 글자는 모두 앱이 푼다. 그래야 서버가 받은 편집이 앱에서 원본으로 보이지 않는다.
    @Test func readsEveryNormalizedOutput() throws {
        for fixture in try Fixtures.load().normalize {
            guard let output = fixture.output else { continue }
            guard case .edited = PhotoEdit.read(output) else {
                Issue.record("\(fixture.name): \(output)")
                continue
            }
        }
        #expect(PhotoEdit.read(nil) == .original)
    }

    /// 서버가 거절하는 값과 모르는 버전은 그 사진만 원본으로 보인다.
    @Test func rejectsWhatTheServerRejects() throws {
        // 범위 안의 값이 서버의 반올림으로 0이 되는 경우라, 서버가 저장하지 않을 뿐 그대로 받은 앱은 그릴 수 있다.
        let roundedToZero = "crop 너비가 반올림으로 0"
        for fixture in try Fixtures.load().invalid where fixture.name != roundedToZero {
            #expect(PhotoEdit.read(fixture.input.text) == .unreadable, "\(fixture.name): \(fixture.input.text)")
        }
        for broken in ["", "{", "null", "\"v\"", #"{"v":"1"}"#, #"{"v":1.5}"#, #"{"v":1,"flip":1}"#, #"{"v":1,"crop":{"x":0,"y":0,"w":1}}"#] {
            #expect(PhotoEdit.read(broken) == .unreadable, "\(broken)")
        }
    }

    /// 앱이 보내는 글자는 서버가 정규화한 글자와 바이트까지 같다. 다르면 다음 저장의 `if_edit_json`이 맞지 않아 409가 난다.
    @Test func normalizesLikeTheServer() throws {
        for fixture in try Fixtures.load().normalize {
            guard case .edited(let edit) = PhotoEdit.read(fixture.input.text) else {
                // 서버가 받지 않는 입력(범위 밖)은 invalid 쪽에서 본다. v만 있는 것은 원본이다.
                if fixture.output == nil, PhotoEdit.read(fixture.input.text) == .original { continue }
                Issue.record("\(fixture.name): 풀리지 않음 \(fixture.input.text)")
                continue
            }
            #expect(edit.normalizedJSON == fixture.output, "\(fixture.name)")
        }
    }

    @Test func colorOrTrimAloneDrawsNothing() throws {
        #expect(try !edit(#"{"v":1,"color":{"saturation":-20}}"#).changesGeometry)
        #expect(try !edit(#"{"v":1,"trim":{"start_ms":0,"end_ms":1000}}"#).changesGeometry)
        #expect(try edit(#"{"v":1,"angle":0.1}"#).changesGeometry)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PhotoEditListTests {
    private static let unknownVersion = #"{"v":2,"turns":1,"sparkle":3}"#
    private static let broken = #"{"v":1,"turns":"#
    private static let turned = #"{"v":1,"turns":1}"#

    /// 끝난 기준: `v:2`와 깨진 값이 섞인 목록이 디코딩되고 그 사진만 원본이다.
    /// 서버를 끈 채 다시 켜 캐시에서 읽어도 같고, 받은 글자는 바꾸지 않고 그대로 들고 있다.
    @Test func mixedVersionsDecodeAndOnlyThosePhotosShowOriginal() async throws {
        var seed = try SeedServer()
        seed.library.photos[0].editJson = Self.unknownVersion
        seed.library.photos[1].editJson = Self.broken
        seed.library.photos[2].editJson = Self.turned
        let power = ServerSwitch()
        let host = FakeServer.start(power.wrap { [seed] in seed.reply($0, revision: "r1") })
        let cache = LibraryCache(directory: URL.temporaryDirectory.appending(path: "EditList-\(UUID().uuidString)", directoryHint: .isDirectory))

        let photos = try await makeRepository(host: host, cache: cache).allPhotos()
        power.isDown = true
        let restarted = try await makeRepository(host: host, cache: LibraryCache(directory: cache.directory)).allPhotos()

        for list in [photos, restarted] {
            #expect(list.count == seed.library.photos.count)
            let byId = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
            let first = try #require(byId[seed.library.photos[0].id])
            let second = try #require(byId[seed.library.photos[1].id])
            let third = try #require(byId[seed.library.photos[2].id])
            #expect([first.editJson, second.editJson, third.editJson] == [Self.unknownVersion, Self.broken, Self.turned])
            #expect([first.edit, second.edit] == [.unreadable, .unreadable])
            #expect(!first.drawsEdit && !second.drawsEdit && third.drawsEdit)
        }
    }

    /// 모르는 편집인 사진은 원본 썸네일을 그대로 보인다.
    @Test func unreadableEditShowsOriginalThumbnail() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let original = try await repository.thumbnail(for: "photo-01", size: .small)
        for text in [Self.unknownVersion, Self.broken, nil] {
            let shown = try await repository.editedThumbnail(for: "photo-01", editJson: text, size: .small)
            #expect(shown.size == original.size)
        }
        let turned = try await repository.editedThumbnail(for: "photo-01", editJson: Self.turned, size: .small)
        #expect(turned.size == CGSize(width: original.size.height, height: original.size.width))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct PhotoEditRenderTests {
    /// 목데이터의 편집한 사진(photo-07)은 왼쪽 위 4분의 1이 어둡다. 90도 돌려 오른쪽 4분의 3과 위 4분의 3을 자르면,
    /// 어두운 곳이 화면 시계 방향으로 돌아 오른쪽 위로 간다. 부호가 틀려 반대로 돌면 왼쪽 아래로 가서 걸린다.
    @Test func turnsClockwiseAndCrops() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let photo = try #require(try await repository.allPhotos().first { $0.id == "photo-07" })
        #expect(photo.drawsEdit)
        let original = try await repository.thumbnail(for: photo.id, size: .small)
        let shown = try await repository.editedThumbnail(for: photo.id, editJson: photo.editJson, size: .small)

        // 512×384 → 돌려 384×512 → 가로 0.75, 세로 0.75를 자른다.
        #expect(original.size == CGSize(width: 512, height: 384))
        #expect(shown.size == CGSize(width: 288, height: 384))
        let dark = try brightness(of: shown, at: CGPoint(x: 250, y: 40))
        let light = try brightness(of: shown, at: CGPoint(x: 30, y: 40))
        let lightBelow = try brightness(of: shown, at: CGPoint(x: 250, y: 350))
        #expect(dark < light - 0.1 && dark < lightBelow - 0.1)
    }

    /// 반전은 오른쪽과 왼쪽을 바꾼다.
    @Test func flipMirrors() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let photo = try #require(try await repository.allPhotos().first { $0.id == "photo-07" })
        let shown = try await repository.editedThumbnail(for: photo.id, editJson: #"{"v":1,"flip":true}"#, size: .small)

        #expect(shown.size == CGSize(width: 512, height: 384))
        #expect(try brightness(of: shown, at: CGPoint(x: 450, y: 40)) < brightness(of: shown, at: CGPoint(x: 60, y: 40)) - 0.1)
    }

    private func brightness(of image: UIImage, at point: CGPoint) throws -> CGFloat {
        let cgImage = try #require(image.cgImage)
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // CGContext는 y가 위로 간다. 화면 좌표의 점이 (0, 0)에 오게 옮긴다.
        context.draw(cgImage, in: CGRect(
            x: -point.x, y: point.y - CGFloat(cgImage.height) + 1, width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)
        ))
        return CGFloat(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / (3 * 255)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct EditedThumbnailCacheTests {
    /// 8×4픽셀 썸네일. 화면 배율로 그리면 픽셀 수가 달라져 1배로 그린다.
    private static let jpeg: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4), format: format).jpegData(withCompressionQuality: 0.9) { context in
            UIColor.gray.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
    }()

    private static let turned = #"{"v":1,"turns":1}"#
    private static let cropped = #"{"v":1,"crop":{"x":0,"y":0,"w":0.5,"h":1}}"#

    private func thumbnailServer() -> String {
        FakeServer.start { request in
            request.url!.host()!.hasPrefix("r2.")
                ? .file(200, contentType: "image/jpeg", Self.jpeg)
                : .redirect(to: URL(string: "http://r2.\(request.url!.host()!)/bucket/thumb.jpg")!)
        }
    }

    private func files() -> PhotoFileCache {
        PhotoFileCache(directory: URL.temporaryDirectory.appending(path: "EditedFiles-\(UUID().uuidString)", directoryHint: .isDirectory))
    }

    /// 끝난 기준: 캐시 이름이 편집 글자의 해시로 바뀐다. 새 편집으로 그리면 같은 사진의 옛 그림을 지운다.
    @Test func fileNameFollowsEditHashAndReplacesOldFile() async throws {
        let host = thumbnailServer()
        let files = files()
        let repository = makeRepository(host: host, files: files)

        let first = try await repository.editedThumbnail(for: "photo-01", editJson: Self.turned, size: .small)
        let firstURL = files.url(ofEdited: "photo-01", sha256: testContentHash("photo-01"), editJson: Self.turned, .thumbSm)
        #expect(first.size == CGSize(width: 4, height: 8))
        #expect(FileManager.default.fileExists(atPath: firstURL.path(percentEncoded: false)))

        // 그려 둔 그림은 다시 받지도 그리지도 않는다.
        let reads = FakeServer.requests(host).count
        _ = try await repository.editedThumbnail(for: "photo-01", editJson: Self.turned, size: .small)
        #expect(FakeServer.requests(host).count == reads)

        let second = try await repository.editedThumbnail(for: "photo-01", editJson: Self.cropped, size: .small)
        let secondURL = files.url(ofEdited: "photo-01", sha256: testContentHash("photo-01"), editJson: Self.cropped, .thumbSm)
        #expect(second.size == CGSize(width: 4, height: 4))
        #expect(secondURL != firstURL)
        #expect(secondURL.lastPathComponent.hasPrefix(firstURL.lastPathComponent.split(separator: "-")[0] + "-"))
        #expect(FileManager.default.fileExists(atPath: secondURL.path(percentEncoded: false)))
        #expect(!FileManager.default.fileExists(atPath: firstURL.path(percentEncoded: false)))
    }

    /// 목록에서 빠진 사진, 원래대로 한 사진, 편집이 바뀐 사진의 그림을 지우고 지금 편집의 그림만 남긴다.
    @Test func removesEditedFilesNotInList() throws {
        let files = files()
        let data = Data("jpeg".utf8)
        try files.saveEdited(data, of: "kept", sha256: "aa", editJson: Self.turned, .thumbSm)
        try files.saveEdited(data, of: "kept", sha256: "aa", editJson: Self.turned, .thumbLg)
        try files.saveEdited(data, of: "changed", sha256: "aa", editJson: Self.turned, .thumbSm)
        try files.saveEdited(data, of: "reverted", sha256: "aa", editJson: Self.turned, .thumbSm)
        try files.saveEdited(data, of: "gone", sha256: "aa", editJson: Self.turned, .thumbLg)
        var photos = try MockLibrary.load().photos.prefix(3).map { $0 }
        photos[0] = photo(photos[0], id: "kept", editJson: Self.turned)
        photos[1] = photo(photos[1], id: "changed", editJson: Self.cropped)
        photos[2] = photo(photos[2], id: "reverted", editJson: nil)

        files.removeEdited(keeping: photos)

        let exists = { (id: Photo.ID, file: PhotoFileCache.File) in
            FileManager.default.fileExists(atPath: files.url(ofEdited: id, sha256: "aa", editJson: Self.turned, file).path(percentEncoded: false))
        }
        #expect(exists("kept", .thumbSm) && exists("kept", .thumbLg))
        #expect(!exists("changed", .thumbSm) && !exists("reverted", .thumbSm) && !exists("gone", .thumbLg))
    }

    /// 끝난 기준: 분석 재료는 원본이다. 편집한 그림을 그려 둔 뒤에도 분석은 원본 썸네일 파일을 읽는다.
    @Test func analysisReadsOriginalThumbnail() async throws {
        let host = thumbnailServer()
        let files = files()
        let repository = makeRepository(host: host, files: files)
        _ = try await repository.editedThumbnail(for: "photo-01", editJson: Self.turned, size: .small)

        let image = try #require(try await SavedThumbnailSource(files: files) { testContentHash($0) }.image(for: "photo-01"))
        #expect((image.width, image.height) == (8, 4))

        // 목데이터 빌드의 분석도 원본(가로 사진)을 받는다.
        let mock = MockPhotoRepository(library: try .load())
        let mockImage = try #require(try await RepositoryThumbnailSource(repository: mock).image(for: "photo-07"))
        #expect((mockImage.width, mockImage.height) == (512, 384))
    }

    /// 편집이 없는 사진은 그리지 않고 원본 썸네일을 그대로 쓴다. 편집 폴더도 만들지 않는다.
    @Test func uneditedPhotoSkipsDrawing() async throws {
        let host = thumbnailServer()
        let files = files()
        let image = try await makeRepository(host: host, files: files).editedThumbnail(for: "photo-01", editJson: nil, size: .small)

        #expect(image.size == CGSize(width: 8, height: 4))
        let folder = files.url(ofEdited: "photo-01", sha256: testContentHash("photo-01"), editJson: Self.turned, .thumbSm).deletingLastPathComponent()
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    private func photo(_ photo: Photo, id: Photo.ID, editJson: String?) -> Photo {
        let data = try! APIClient.encoder.encode(photo)
        var object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        object["id"] = id
        object["sha256"] = "aa"
        object["edit_json"] = editJson
        return try! APIClient.decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: object))
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct LargeEditedThumbnailTests {
    /// 사진 정보를 늦게 읽어 편집을 알게 되면 편집한 그림으로 다시 읽는다. 새 그림이 올 때까지 앞의 그림을 그대로 보인다.
    @Test func rereadsWhenEditArrives() async throws {
        let reads = Reads()
        let gate = Gate()
        let thumbnails = LargeThumbnails { id, edit in
            await reads.append(edit)
            if edit != nil { _ = await gate.enter() }
            return UIGraphicsImageRenderer(size: CGSize(width: edit == nil ? 4 : 3, height: 3)).image { _ in }
        }
        thumbnails.show("photo-07", in: ["photo-07"])
        try await waitUntil { if case .loaded = thumbnails.images["photo-07"] { true } else { false } }

        thumbnails.show("photo-07", in: ["photo-07"]) { _ in "{\"v\":1,\"turns\":1}" }
        try await waitUntil { await reads.values.count == 2 }
        guard case .loaded(let before) = thumbnails.images["photo-07"] else { Issue.record("앞의 그림이 없어짐"); return }
        #expect(before.size.width == 4)

        await gate.open(1)
        try await waitUntil { if case .loaded(let image) = thumbnails.images["photo-07"] { image.size.width == 3 } else { false } }
        // 같은 편집으로 다시 보여도 다시 읽지 않는다.
        thumbnails.show("photo-07", in: ["photo-07"]) { _ in "{\"v\":1,\"turns\":1}" }
        #expect(await reads.values == [nil, "{\"v\":1,\"turns\":1}"])
    }

    private actor Reads {
        var values: [String?] = []
        func append(_ value: String?) { values.append(value) }
    }
}
