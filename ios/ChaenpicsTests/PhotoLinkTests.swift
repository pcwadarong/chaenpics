import Foundation
import Testing
@testable import Chaenpics

/// 위젯이 만드는 사진 주소(`PhotoDeepLink`)와, 앱이 그 주소로 열 사진을 정하는 것(`PhotoLinkOpener`).
@MainActor
struct PhotoLinkTests {
    // MARK: 주소

    @Test("사진 id로 만든 주소를 읽으면 같은 id가 나와야 한다", arguments: [
        "photo-01", "6f1c2a4e-0b7d-4f3e-9a51-2c8e7d1b3f60", "A_b-9",
    ])
    func roundTrip(id: String) throws {
        let url = try #require(PhotoDeepLink.url(photoId: id))
        #expect(url.absoluteString == "chaenpics://photo/\(id)")
        #expect(PhotoDeepLink.photoId(from: url) == id)
    }

    @Test("사진 주소 모양이 아니면 id를 읽지 않아야 한다", arguments: [
        "https://photo/photo-01",
        "chaenpics://folder/photo-01",
        "chaenpics://photo",
        "chaenpics://photo/",
        "chaenpics://photo/photo-01/",
        "chaenpics://photo/photo-01/raw",
        "chaenpics://photo?id=photo-01",
        "chaenpics://photo/photo-01?x=1",
        "chaenpics://photo/photo-01#top",
        "chaenpics://me@photo/photo-01",
        "chaenpics://photo:80/photo-01",
        "chaenpics://photo/..",
        "chaenpics://photo/photo%2F01",
        "chaenpics://photo/photo%2001",
        "chaenpics://photo/%EC%82%AC%EC%A7%84",
        "chaenpics://photo/" + String(repeating: "a", count: 65),
    ])
    func rejectsOtherShapes(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(PhotoDeepLink.photoId(from: url) == nil)
    }

    @Test("id 모양이 아니면 주소를 만들지 않아야 한다", arguments: ["", "a/b", "사진", "a b", String(repeating: "a", count: 65)])
    func refusesBadIds(_ id: String) {
        #expect(PhotoDeepLink.url(photoId: id) == nil)
    }

    // MARK: 열 사진

    @Test("있는 사진은 그 사진을 열어야 한다")
    func opensLivePhoto() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(await resolve("photo-01", in: repository) == .open("photo-01"))
    }

    @Test("없는 사진이나 id 모양이 틀린 주소는 찾을 수 없다고 알려야 한다")
    func missingPhoto() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(await resolve("photo-404", in: repository) == .notFound)
        let wrongShape = try #require(URL(string: "chaenpics://photo/..%2Fphoto-01"))
        #expect(await PhotoLinkOpener.resolve(wrongShape, in: repository) == .notFound)
        #expect(PhotoLinkOpener.Outcome.notFound.message == "사진을 찾을 수 없어요")
    }

    @Test("휴지통에 있는 사진은 열지 않고 휴지통에 있다고 알려야 한다")
    func trashedPhoto() async throws {
        var library = try MockLibrary.load()
        try trash("photo-01", in: &library)
        #expect(await resolve("photo-01", in: MockPhotoRepository(library: library)) == .trashed)
        #expect(PhotoLinkOpener.Outcome.trashed.message == "휴지통에 있는 사진이에요")
    }

    @Test("목록을 읽지 못하면 다시 누를 수 있게 불러오지 못했다고 알려야 한다")
    func readFailure() async throws {
        let repository = MockPhotoRepository(library: try .load(), trouble: .init(failedReadCount: 1))
        #expect(await resolve("photo-01", in: repository) == .failed)
        #expect(PhotoLinkOpener.Outcome.failed.message == "사진을 불러오지 못했어요")
        #expect(await resolve("photo-01", in: repository) == .open("photo-01"))
    }

    @Test("RAW+JPEG 묶음은 RAW를 눌러도 표지(JPEG)를 열어야 한다")
    func bundleOpensCover() async throws {
        let repository = MockPhotoRepository(library: try bundledLibrary())
        #expect(await resolve("photo-06-raw", in: repository) == .open("photo-06"))
        #expect(await resolve("photo-06", in: repository) == .open("photo-06"))
    }

    @Test("묶음의 표지만 휴지통에 있으면 남은 RAW를 열고, 모두 휴지통에 있으면 휴지통에 있다고 알려야 한다")
    func bundleWithTrashedCover() async throws {
        var library = try bundledLibrary()
        try trash("photo-06", in: &library)
        #expect(await resolve("photo-06", in: MockPhotoRepository(library: library)) == .open("photo-06-raw"))

        try trash("photo-06-raw", in: &library)
        #expect(await resolve("photo-06", in: MockPhotoRepository(library: library)) == .trashed)
    }

    // MARK: 알림

    @Test("같은 사진을 다시 눌러도 다시 열고, 열면 앞서 띄운 알림을 지워야 한다")
    func reopenSamePhoto() async throws {
        let opener = PhotoLinkOpener(repository: MockPhotoRepository(library: try .load())) { true }
        opener.show(.notFound)
        let firstNotice = try #require(opener.notice)
        #expect(firstNotice.message == "사진을 찾을 수 없어요")
        #expect(opener.opening == nil)
        opener.show(.notFound)
        #expect(opener.notice != firstNotice, "같은 문구여도 값이 달라야 사라지기까지 다시 센다")

        opener.show(.open("photo-01"))
        let first = try #require(opener.opening)
        #expect(opener.notice == nil)
        opener.show(.open("photo-01"))
        #expect(opener.opening?.photoId == "photo-01")
        #expect(opener.opening != first, "값이 같으면 화면이 바뀜을 보지 못해 다시 열지 않는다")
    }

    @Test("닫기를 막은 시트가 떠 있으면 사진을 열지 않고 마치고 다시 누르라고 알려야 한다")
    func blockedSheetKeepsScreen() async throws {
        var canDismiss = false
        let opener = PhotoLinkOpener(repository: MockPhotoRepository(library: try .load())) { canDismiss }
        opener.show(.open("photo-01"))
        #expect(opener.opening == nil)
        #expect(opener.notice?.message == "쓰던 것을 마치고 다시 눌러 주세요")
        #expect(opener.notice?.showsOverSheets == true, "탭 막대 위에 두면 막은 시트에 가린다")

        // 열 사진이 없는 알림은 시트를 닫지 않으니 그대로 알린다.
        opener.show(.trashed)
        #expect(opener.notice?.message == "휴지통에 있는 사진이에요")
        #expect(opener.notice?.showsOverSheets == false)

        canDismiss = true
        opener.show(.open("photo-01"))
        #expect(opener.opening?.photoId == "photo-01")
        #expect(opener.notice == nil)
    }

    // MARK: 도움

    private func resolve(_ id: String, in repository: MockPhotoRepository) async -> PhotoLinkOpener.Outcome {
        guard let url = PhotoDeepLink.url(photoId: id) else { return .notFound }
        return await PhotoLinkOpener.resolve(url, in: repository)
    }

    private func trash(_ id: String, in library: inout MockLibrary) throws {
        let index = try #require(library.photos.firstIndex { $0.id == id })
        library.photos[index].deletedAt = .now
    }

    /// 받은 편지함의 photo-06(HEIC)에 같은 묶음의 RAW를 붙인다. RAW를 앞에 두어 순서로 표지가 정해지지 않게 한다.
    private func bundledLibrary() throws -> MockLibrary {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-06" })
        library.photos[index].bundleId = "bundle-06"
        let jpeg = library.photos[index]
        let sha256 = String(repeating: "ab", count: 32)
        let raw = Photo(
            id: "photo-06-raw", folderId: jpeg.folderId, sha256: sha256, r2Key: "originals/\(sha256).dng",
            thumbSmKey: jpeg.thumbSmKey, thumbLgKey: jpeg.thumbLgKey, mime: "image/x-adobe-dng", bytes: 25_000_000,
            width: jpeg.width, height: jpeg.height, durationMs: nil, kind: .photo, liveVideoKey: nil, bundleId: jpeg.bundleId,
            favorite: false, filmStock: nil, rollNo: nil, takenAtOriginal: jpeg.takenAtOriginal, takenAtOverride: nil,
            tzOffset: jpeg.tzOffset, lat: jpeg.lat, lng: jpeg.lng, locationOverride: nil, placeName: jpeg.placeName,
            source: .photoLibrary, sourceAssetId: jpeg.sourceAssetId, fileName: "IMG_4042.DNG", importedAt: jpeg.importedAt,
            exifJson: nil, deletedAt: nil
        )
        library.photos.insert(raw, at: index)
        return library
    }
}
