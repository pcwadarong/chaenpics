import AVFoundation
import Foundation
import Testing
@testable import Chaenpics

/// 편집한 동영상을 내보내면 "새 동영상으로 저장"과 같은 길(`VideoEditCopyMaker.export`)로 편집한 모습을 넣는다(docs/PHOTO_EDIT.md 3절).
/// 원본 파일을 고르면 원본 바이트 그대로이고, 위치 빼기와 날짜 쓰기는 편집한 사본에도 같이 거친다.
@Suite(.timeLimit(.minutes(2)))
struct ExportEditedVideoTests {
    private let workspace = URL.temporaryDirectory.appending(path: "export-video-edit-\(UUID().uuidString)", directoryHint: .isDirectory)
    /// 10월 4일 23시 30분 20초(한국).
    private let changed = Date(timeIntervalSince1970: 1_791_124_220)
    private static let trimmed = #"{"trim":{"end_ms":1500,"start_ms":500},"v":1}"#
    private static let turned = #"{"turns":1,"v":1}"#

    /// 2초(30fps 60장)짜리 세로 동영상. 위치가 두 곳에 들어 있다. 보이는 크기는 240×320이다.
    private func source() async throws -> Data { try await videoData(.mov, frames: 60) }

    private func video(_ id: String, _ data: Data, edit: String?, override: Date? = nil) -> Photo {
        var photo = Photo.exported(
            id, data: data, fileExtension: "mov", mime: "video/quicktime", kind: .video, override: override,
            width: 240, height: 320, durationMs: 2_000
        )
        photo.editJson = edit
        return photo
    }

    private func export(_ photos: [Photo], _ data: [Photo.ID: Data], _ settings: ExportSettings) async throws -> ExportResult {
        try await PhotoExporter(originals: TestOriginals(data: data), folders: [], workspace: workspace).export(photos, settings: settings)
    }

    private var original: ExportSettings { ExportSettings(quality: .original, packaging: .each, naming: .original) }

    private func movie(_ url: URL) async throws -> (ms: Int, size: CGSize) {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let (natural, transform) = try await track.load(.naturalSize, .preferredTransform)
        let shown = CGRect(origin: .zero, size: natural).applying(transform).size
        return (VideoTrim.milliseconds(try await asset.load(.duration)), CGSize(width: abs(shown.width), height: abs(shown.height)))
    }

    @Test("원본 화질일 때, 줄인 동영상은 기본으로 줄인 길이의 MOV를 넣어야 한다")
    func trimmedByDefault() async throws {
        let data = try await source()
        let result = try await export([video("a", data, edit: Self.trimmed)], ["a": data], original)

        #expect(result.failures.isEmpty)
        #expect(result.exported.first?.notices == [])
        let file = try #require(result.files.first)
        #expect(file.lastPathComponent == "a.mov")
        let made = try await movie(file)
        #expect(abs(made.ms - 1_000) <= 250)
        #expect(made.size == CGSize(width: 240, height: 320))
        #expect(try Data(contentsOf: file) != data)
    }

    @Test("원본 화질에서 '원본 파일'을 고르면, 편집한 동영상도 받은 원본과 바이트가 같아야 한다")
    func originalFileKeepsBytes() async throws {
        let data = try await source()
        var settings = original
        settings.editedPhotos = .originalFile
        let result = try await export([video("a", data, edit: Self.trimmed)], ["a": data], settings)

        let file = try #require(result.files.first)
        #expect(try Data(contentsOf: file) == data)
        #expect(file.lastPathComponent == "a.mov")
    }

    @Test("위치 빼기를 켜면, 편집한 동영상에서도 위치가 빠지고 바꾼 날짜가 들어가야 한다")
    func editedKeepsInfoRules() async throws {
        let data = try await source()
        #expect(SecretPlace.isFound(in: data))
        var settings = original
        settings.removesLocation = true
        let result = try await export([video("a", data, edit: Self.turned, override: changed)], ["a": data], settings)

        #expect(result.failures.isEmpty)
        let file = try #require(result.files.first)
        let copy = try Data(contentsOf: file)
        #expect(!SecretPlace.isFound(in: copy))
        // 돌린 모습이다. 240×320을 90도 돌려 320×240이다.
        #expect(try await movie(file).size == CGSize(width: 320, height: 240))
        let dates = try await AVURLAsset(url: file).load(.metadata)
            .filter { $0.identifier == .quickTimeMetadataCreationDate }
        let text = try await dates.first?.load(.stringValue)
        #expect(text?.hasPrefix("2026-10-04T23:30:20") == true)
    }

    @Test("위치를 빼지 않으면, 편집한 동영상에 원본의 위치가 그대로 남아야 한다")
    func editedKeepsLocationWhenAsked() async throws {
        let data = try await source()
        let result = try await export([video("a", data, edit: Self.trimmed)], ["a": data], original)
        #expect(SecretPlace.isFound(in: try Data(contentsOf: #require(result.files.first))))
    }

    @Test("압축이면 편집한 모습을 줄여 MP4로 넣어야 한다")
    func compressedIsEdited() async throws {
        let data = try await source()
        var settings = ExportSettings(quality: .compressed(maxEdge: 1080), video: .p720, packaging: .each, naming: .original)
        settings.removesLocation = true
        let result = try await export([video("a", data, edit: Self.turned)], ["a": data], settings)

        #expect(result.failures.isEmpty)
        let file = try #require(result.files.first)
        // 아주 작은 시험 영상은 줄이면 오히려 커져, 편집한 MOV가 들어갈 수 있다. 어느 쪽이든 편집한 모습이다.
        #expect(["a.mp4", "a.mov"].contains(file.lastPathComponent))
        #expect(try await movie(file).size == CGSize(width: 320, height: 240))
        #expect(!SecretPlace.isFound(in: try Data(contentsOf: file)))
    }

    @Test("앱이 모르는 편집이면 원본 그대로 넣고 알려야 한다")
    func unknownEditVersion() async throws {
        let data = try await source()
        let result = try await export([video("a", data, edit: #"{"v":99}"#)], ["a": data], original)

        #expect(try Data(contentsOf: #require(result.files.first)) == data)
        #expect(result.exported.first?.notices == [.editNotReadable])
    }

    @Test("편집한 모습을 만들지 못하면, 원본으로 바꿔 넣지 않고 그 동영상만 빼야 한다")
    func failsWithoutFallingBack() async throws {
        // 동영상이라고 적었지만 열 수 없는 파일이다.
        let data = Data("동영상이 아님".utf8)
        let result = try await export([video("a", data, edit: Self.trimmed)], ["a": data], original)

        #expect(result.files.isEmpty)
        #expect(result.failures == [.init(photoId: "a", reason: .editNotApplied)])
    }

    @Test("편집한 동영상의 예시 이름은 MOV이고, 원본 파일을 고르면 원래 확장자여야 한다")
    func exampleNames() async throws {
        var photo = Photo.exported("a", fileExtension: "mp4", mime: "video/mp4", kind: .video, fileName: "IMG_1.MP4", durationMs: 2_000)
        photo.editJson = Self.trimmed
        var draft = ExportDraft(original)
        #expect(draft.exampleName(of: photo) == "IMG_1.mov")
        draft.editedPhotos = .originalFile
        #expect(draft.exampleName(of: photo) == "IMG_1.MP4")
        // 줄인 길이도 돌리기도 없는 편집(색만 있는 편집)은 동영상에 입힐 것이 없다.
        photo.editJson = #"{"color":{"brightness":40},"v":1}"#
        #expect(photo.exportedEdit == nil)
    }
}
