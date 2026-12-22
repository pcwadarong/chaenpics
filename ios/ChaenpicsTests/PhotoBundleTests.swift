import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// RAW와 JPEG 묶음(같은 `bundleId`)이 그리드, 고르기, 사진 화면, 내보내기에서 어떻게 보이고 다뤄지는지.
/// 목데이터는 고치지 않고, 받은 편지함의 photo-06에 RAW 한 장을 붙여 쓴다.
@MainActor
struct PhotoBundleTests {
    private static let bundleId = "bundle-06"

    /// photo-06(HEIC)에 같은 묶음의 RAW를 더한 목데이터.
    private static func bundledLibrary() throws -> MockLibrary {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-06" })
        library.photos[index].bundleId = bundleId
        library.photos.insert(raw(of: library.photos[index]), at: index + 1)
        return library
    }

    private static func raw(of jpeg: Photo, id: String = "photo-06-raw") -> Photo {
        let sha256 = String(repeating: "ab", count: 32)
        return Photo(
            id: id, folderId: jpeg.folderId, sha256: sha256, r2Key: "originals/\(sha256).dng", thumbSmKey: jpeg.thumbSmKey,
            thumbLgKey: jpeg.thumbLgKey, mime: "image/x-adobe-dng", bytes: 25_000_000, width: jpeg.width, height: jpeg.height,
            durationMs: nil, kind: .photo, liveVideoKey: nil, bundleId: jpeg.bundleId, favorite: false, filmStock: nil, rollNo: nil,
            takenAtOriginal: jpeg.takenAtOriginal, takenAtOverride: nil, tzOffset: jpeg.tzOffset, lat: jpeg.lat, lng: jpeg.lng,
            locationOverride: nil, placeName: jpeg.placeName, source: .photoLibrary, sourceAssetId: jpeg.sourceAssetId,
            fileName: "IMG_4042.DNG", importedAt: jpeg.importedAt, exifJson: nil, deletedAt: nil
        )
    }

    // MARK: 그리드

    @Test("같은 묶음 번호의 사진은 JPEG가 표지인 한 칸이 되고, RAW가 먼저 와도 처음 나온 자리에 놓여야 한다")
    func cellsFoldBundle() throws {
        var jpeg = Photo.exported("jpeg", data: Data([1]))
        jpeg.bundleId = "b"
        let raw = Self.raw(of: jpeg, id: "raw")
        let other = Photo.exported("other", data: Data([2]))

        let cells = PhotoGridCell.cells([raw, other, jpeg])

        #expect(cells.map(\.id) == ["jpeg", "other"])
        #expect(cells[0].photos.map(\.id) == ["jpeg", "raw"], "칸을 고르면 둘 다 대상이다")
        #expect(cells[0].badgeText == "RAW")
        #expect(cells[1].badgeText == nil)
    }

    @Test("묶음에서 하나만 남으면 혼자 보이고, 남은 것이 RAW면 RAW 표시를 달아야 한다")
    func loneMembers() {
        var jpeg = Photo.exported("jpeg", data: Data([1]))
        jpeg.bundleId = "b"
        let raw = Self.raw(of: jpeg, id: "raw")

        #expect(PhotoGridCell.cells([jpeg]).map(\.badgeText) == [nil])
        #expect(PhotoGridCell.cells([raw]).map(\.badgeText) == ["RAW"])
    }

    @Test("폴더 그리드에서 묶음은 한 칸이고, 위에 적는 장 수와 고른 장 수는 사진 장수로 세야 한다")
    func folderGridCountsPhotos() throws {
        let library = try Self.bundledLibrary()
        let detail = try FolderDetail(
            folderId: "folder-inbox", folders: library.folders, photos: library.photos, tags: library.tags,
            photoTags: library.photoTags, similarGroups: library.similarGroups, similarMembers: library.similarMembers,
            inboxId: "folder-inbox"
        )
        let grid = detail.grid(filter: .init(), expandedStackIds: [])
        #expect(grid.photoCount == 11)
        #expect(grid.cells.count == 10)
        #expect(!grid.photoIds.contains("photo-06-raw"), "사진 화면도 표지만 넘긴다")

        var selection = PhotoSelection()
        let cell = try #require(grid.cells.first { $0.id == "photo-06" })
        selection.toggle(cell)
        let selected = selection.selected(in: grid.cells)
        #expect(selected.photos.map(\.id) == ["photo-06", "photo-06-raw"])
        #expect(selected.summary.hasPrefix("2장 선택"))
        #expect(BatchTarget(action: .trash, photos: selected.photos).changingPhotos.count == 2)
    }

    // MARK: 사진 화면

    @Test("사진 화면에서 묶음은 한 장으로 넘기고 JPEG와 RAW를 바꿔 볼 수 있으며, 이것만 지우면 다른 하나는 남아야 한다", .timeLimit(.minutes(1)))
    func photoScreenTrashesOnlyShown() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository)
        ))

        try await screen.find("IMG_4042.HEIC · \(library.photos.first { $0.id == "photo-06" }!.bytes.byteText)")
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == "10장 중 6번째" } }
        try await screen.tap("RAW")
        try await screen.find("IMG_4042.DNG · \(25_000_000.byteText)")
        // RAW를 보고 있어도 별은 표지의 것이고, 누르면 묶음 전체에 붙는다.
        try await screen.tap("즐겨찾기")
        try await waitUntil {
            let favorites = (try? await repository.allPhotos().filter(\.favorite).map(\.id)) ?? []
            return favorites.contains("photo-06") && favorites.contains("photo-06-raw")
        }

        try await screen.tap("이 묶음 삭제")
        try await screen.find("묶음 전체 지우기 · 2장")
        try await screen.tap("이것만 지우기 · RAW")
        try await screen.tap("1장 휴지통으로 보내기")

        try await waitUntil { (try? await repository.trashedPhotos().map(\.photo.id)) == ["photo-06-raw"] }
        let remaining = try await repository.allPhotos().map(\.id)
        #expect(remaining.contains("photo-06"), "RAW만 지워도 JPEG는 남는다")
        #expect(!remaining.contains("photo-06-raw"))
    }

    // MARK: 내보내기

    private let workspace = URL.temporaryDirectory.appending(path: "export-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func bundle() -> (jpeg: Photo, raw: Photo, originals: TestOriginals) {
        let image = imageData(.jpeg), rawBytes = Data((0..<500).map { UInt8($0 % 251) })
        var jpeg = Photo.exported("jpeg", data: image)
        jpeg.bundleId = "b"
        var raw = Photo.exported("raw", data: rawBytes, fileExtension: "dng", mime: "image/x-adobe-dng", fileName: "jpeg.DNG")
        raw.bundleId = "b"
        return (jpeg, raw, TestOriginals(data: ["jpeg": image, "raw": rawBytes]))
    }

    @Test("원본 화질이면 JPEG와 RAW를 같은 이름의 두 파일로, 이름이 겹쳐도 같은 번호로 넣어야 한다")
    func originalExportsTwoFilesWithSameName() async throws {
        let (jpeg, raw, originals) = bundle()
        let single = Photo.exported("single", data: imageData(.jpeg, width: 100, height: 80))
        var data = originals.data
        data["single"] = try await TestOriginals(data: ["single": imageData(.jpeg, width: 100, height: 80)]).data["single"]
        let result = try await PhotoExporter(originals: TestOriginals(data: data), folders: [], workspace: workspace)
            .export([single, raw, jpeg], settings: ExportSettings(quality: .original, packaging: .each))

        // 같은 시각의 다른 사진이 먼저 "20261002_1437.jpg"를 가져가서, 묶음은 둘 다 _2가 붙어야 짝이 맞는다.
        #expect(result.files.map(\.lastPathComponent).sorted() == ["20261002_1437.jpg", "20261002_1437_2.dng", "20261002_1437_2.jpg"])
        #expect(result.failures.isEmpty)
        result.discard()
    }

    @Test("압축이면 JPEG만 넣고 RAW는 받지도 알리지도 않으며, 예상 용량에서도 빼야 한다")
    func compressedExportsJPEGOnly() async throws {
        let (jpeg, raw, originals) = bundle()
        let settings = ExportSettings(quality: .compressed(maxEdge: 1080), packaging: .each)
        let result = try await PhotoExporter(originals: originals, folders: [], workspace: workspace).export([jpeg, raw], settings: settings)

        #expect(result.exported.map(\.photoId) == ["jpeg"])
        #expect(result.failures.isEmpty)
        #expect(settings.exported([jpeg, raw]).map(\.id) == ["jpeg"])
        #expect(settings.exported([raw]).map(\.id) == ["raw"], "표지 없이 혼자 남은 RAW는 그대로 넣는다")
        result.discard()
    }
}
