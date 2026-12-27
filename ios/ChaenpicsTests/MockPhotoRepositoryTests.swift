import Testing
import UIKit
@testable import Chaenpics

struct MockPhotoRepositoryTests {
    private let repository: any PhotoRepository

    init() throws {
        repository = MockPhotoRepository(library: try .load())
    }

    @Test("폴더 목록을 읽었을 때, 기획의 폴더가 부모 관계까지 그대로 나와야 한다")
    func readsFolderTree() async throws {
        let folders = try await repository.folders()
        let byId = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })

        let paths = try folders.map { folder in
            var names = [folder.name]
            var parentId = folder.parentId
            var visited: Set = [folder.id]
            while let id = parentId {
                try #require(visited.insert(id).inserted, "\(folder.id)의 부모가 순환한다")
                let parent = try #require(byId[id])
                names.insert(parent.name, at: 0)
                parentId = parent.parentId
            }
            return names.joined(separator: " / ")
        }

        #expect(paths.sorted() == [
            "받은 편지함",
            "아카이브",
            "블로그 대기",
            "여행",
            "여행 / 2026.10 제주",
            "여행 / 2026.10 제주 / 1일차",
            "여행 / 2026.10 제주 / 2일차",
            "간직",
        ].sorted())
    }

    @Test("폴더별 사진을 읽었을 때, 그 폴더에 바로 든 사진만 나와야 한다", arguments: [
        ("folder-inbox", 10),
        ("folder-archive", 8),
        ("folder-blog", 9),
        ("folder-jeju", 4),
        ("folder-jeju-day1", 12),
        ("folder-jeju-day2", 11),
        ("folder-keep", 6),
    ])
    func readsPhotosInFolder(folderId: String, count: Int) async throws {
        let photos = try await repository.photos(in: folderId)

        #expect(photos.count == count)
        #expect(photos.allSatisfy { $0.folderId == folderId })
    }

    @Test("하위 폴더에만 사진이 있는 폴더를 읽었을 때, 에러가 아니라 빈 목록이 나와야 한다")
    func readsFolderWithoutDirectPhotos() async throws {
        #expect(try await repository.photos(in: "folder-travel").isEmpty)
    }

    @Test("사진이 휴지통에 있을 때, 폴더별 사진에서는 빠지고 나머지 사진은 그대로 나와야 한다")
    func trashedPhotoIsExcludedFromFolder() async throws {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.folderId == "folder-keep" })
        let trashedId = library.photos[index].id
        library.photos[index].deletedAt = .now

        let photos = try await MockPhotoRepository(library: library).photos(in: "folder-keep")

        #expect(photos.count == 5)
        #expect(!photos.contains { $0.id == trashedId })
    }

    @Test("모든 폴더의 사진을 모았을 때, 60장이 빠지거나 겹치지 않고 한 장씩 나와야 한다")
    func everyPhotoIsInExactlyOneFolder() async throws {
        var ids: [Photo.ID] = []
        for folder in try await repository.folders() {
            ids += try await repository.photos(in: folder.id).map(\.id)
        }

        #expect(ids.count == 60)
        #expect(Set(ids).count == 60)
    }

    @Test("사진 한 장을 읽었을 때, 요청한 사진의 정보가 나와야 한다")
    func readsSinglePhoto() async throws {
        let photo = try await repository.photo(id: "photo-40")

        #expect(photo.id == "photo-40")
        #expect(photo.folderId == "folder-jeju-day1")
        #expect(photo.kind == .filmScan)
        #expect(photo.filmStock == "Portra 400")
        #expect(photo.rollNo == "07")
        #expect(photo.fileName == "roll07_14.jpg")
        #expect(photo.placeName == "애월")
        #expect(photo.favorite)
    }

    @Test("폴더를 만들었을 때, 같은 부모의 마지막 순서로 목록에 들어가고 사진은 없어야 한다")
    func createsFolder() async throws {
        let top = try await repository.createFolder(name: "전시", parentId: nil)
        let nested = try await repository.createFolder(name: "3일차", parentId: "folder-jeju")
        let folders = try await repository.folders()

        #expect(folders.count == 10)
        #expect(folders.contains(top))
        #expect(folders.contains(nested))
        #expect(top.parentId == nil)
        #expect(top.sortOrder == 5)
        #expect(nested.parentId == "folder-jeju")
        #expect(nested.sortOrder == 2)
        #expect(try await repository.photos(in: top.id).isEmpty)
    }

    @Test("같은 위치에 같은 이름이 있을 때, 공백이나 한글 조합 방식이 달라도 만들지 않아야 한다", arguments: [
        "여행", "  여행\n", "여행".decomposedStringWithCanonicalMapping,
    ])
    func duplicateNameThrows(name: String) async throws {
        await #expect(throws: PhotoRepositoryError.folderNameTaken) {
            try await repository.createFolder(name: name, parentId: nil)
        }
        #expect(try await repository.folders().count == 8)
    }

    @Test("이름이 비었거나 공백뿐일 때, 저장소도 폴더를 만들지 않아야 한다", arguments: ["", " \n "])
    func emptyNameThrows(name: String) async throws {
        await #expect(throws: PhotoRepositoryError.folderNameEmpty) {
            try await repository.createFolder(name: name, parentId: nil)
        }
        #expect(try await repository.folders().count == 8)
    }

    @Test("다른 폴더 안일 때, 같은 이름으로 만들 수 있고 이름은 공백 없는 완성형으로 저장되어야 한다")
    func sameNameInAnotherFolder() async throws {
        let name = " 1일차 ".decomposedStringWithCanonicalMapping
        let folder = try await repository.createFolder(name: name, parentId: "folder-travel")

        #expect(Array(folder.name.unicodeScalars) == Array("1일차".unicodeScalars))
    }

    @Test("없는 폴더 안에 만들려고 했을 때, 만들지 않고 어떤 폴더가 없는지 에러로 알려야 한다")
    func creatingInMissingFolderThrows() async throws {
        await #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) {
            try await repository.createFolder(name: "전시", parentId: "folder-none")
        }
        #expect(try await repository.folders().count == 8)
    }

    @Test("전체 사진을 읽었을 때, 휴지통에 있는 사진은 빠져야 한다")
    func allPhotosExcludeTrash() async throws {
        var library = try MockLibrary.load()
        library.photos[0].deletedAt = .now

        let photos = try await MockPhotoRepository(library: library).allPhotos()

        #expect(photos.count == 59)
        #expect(!photos.contains { $0.id == library.photos[0].id })
    }

    @Test("받은 편지함을 물었을 때, 목록에 있는 받은 편지함 폴더여야 한다")
    func inboxExists() async throws {
        let inboxId = try await repository.inboxFolderId()

        #expect(try await repository.folders().first { $0.id == inboxId }?.name == "받은 편지함")
    }

    @Test("없는 폴더를 읽었을 때, 빈 목록 대신 어떤 폴더가 없는지 에러로 알려야 한다")
    func missingFolderThrows() async {
        await #expect(throws: PhotoRepositoryError.folderNotFound("folder-none")) {
            try await repository.photos(in: "folder-none")
        }
    }

    @Test("없는 사진을 읽었을 때, 정보와 썸네일 모두 어떤 사진이 없는지 에러로 알려야 한다")
    func missingPhotoThrows() async {
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-none")) {
            try await repository.photo(id: "photo-none")
        }
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-none")) {
            try await repository.thumbnail(for: "photo-none", size: .small)
        }
    }

    /// 편집한 사진은 돌리고 자른 것이 보이게 왼쪽 위 4분의 1을 어둡게 그려서 단색이 아니다(`PhotoEditRenderTests`).
    /// 색 보정을 보는 무늬 사진(`colorChartId`)과 글자 고르기를 보는 글자 사진(`MockText`)도 단색이 아니다.
    @Test("썸네일을 읽었을 때, 60장 모두 원본 비율이고 편집하지 않은 사진은 단색 이미지여야 한다")
    func thumbnailsAreSolidColor() async throws {
        for photo in try MockLibrary.load().photos {
            let image = try #require(try await repository.thumbnail(for: photo.id, size: .small).cgImage)
            let ratio = Double(image.width) / Double(image.height)

            #expect(max(image.width, image.height) == 512)
            // 짧은 변을 픽셀로 반올림한 만큼만 어긋날 수 있다.
            #expect(abs(ratio / (Double(photo.width) / Double(photo.height)) - 1) < 0.01)
            let isPlain = photo.editJson == nil && photo.id != MockPhotoRepository.colorChartId && MockText.lines[photo.id] == nil
            #expect(try isSolid(image) == isPlain, "\(photo.id)")
        }
    }

    @Test("큰 썸네일을 읽었을 때, 긴 변은 1600px이어야 한다")
    func largeThumbnailSize() async throws {
        let image = try #require(try await repository.thumbnail(for: "photo-01", size: .large).cgImage)

        #expect(image.width == 1600)
        #expect(image.height == 1200)
    }

    @Test("지우는 중인 사진이 섞였을 때, 나머지 사진도 바꾸거나 되돌리지 않고 그 사진을 알려야 한다")
    func purgingPhotoStopsEditAndUndo() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let edits = ["photo-01": PhotoEdits(favorite: true), "photo-02": PhotoEdits(favorite: true)]
        let change = try await repository.editPhotos(edits, confirmedCount: 2)
        await repository.startPurging(["photo-02"])
        let before = try await repository.allPhotos()

        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-02"])) {
            try await repository.editPhotos(edits.mapValues { _ in PhotoEdits(favorite: false) }, confirmedCount: 2)
        }
        // 서버는 되돌릴 때 장 수보다 지우는 중인지를 먼저 본다.
        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-02"])) {
            try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        }
        #expect(try await repository.allPhotos() == before)
    }

    private func isSolid(_ image: CGImage) throws -> Bool {
        var pixels = [UInt32](repeating: 0, count: image.width * image.height)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels[0] != 0 && pixels.allSatisfy { $0 == pixels[0] }
    }

    @Test("두 장 이상을 바꿀 때, 확인한 장 수가 다르면 아무것도 바꾸지 않고 실제 장 수를 알려야 한다", arguments: [nil, 1, 3])
    func multipleEditsNeedConfirmation(confirmedCount: Int?) async throws {
        let before = try await repository.allPhotos()
        let edits = ["photo-01": PhotoEdits(favorite: true), "photo-02": PhotoEdits(favorite: true)]

        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 2)) {
            try await repository.editPhotos(edits, confirmedCount: confirmedCount)
        }
        #expect(try await repository.allPhotos() == before)
        #expect(try await repository.editPhotos(edits, confirmedCount: 2).photos.count == 2)
    }

    @Test("없는 사진이 섞였을 때, 나머지 사진도 바꾸지 않아야 한다")
    func missingPhotoStopsEdit() async throws {
        let before = try await repository.allPhotos()

        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-none")) {
            try await repository.editPhotos(
                ["photo-01": PhotoEdits(favorite: true), "photo-none": PhotoEdits(favorite: true)], confirmedCount: 2
            )
        }
        #expect(try await repository.allPhotos() == before)
    }

    @Test("여러 장을 바꾼 것을 되돌렸을 때, 바꾸기 전의 서로 다른 값으로 한 번에 돌아가고 두 번은 되돌릴 수 없어야 한다")
    func undoRestoresEveryPhoto() async throws {
        let before = try await repository.allPhotos()
        // photo-40은 이미 바꾼 날짜가 있고 photo-01은 없다.
        let edits = ["photo-01": PhotoEdits(takenAtOverride: .set(.now)), "photo-40": PhotoEdits(takenAtOverride: .clear)]
        let change = try await repository.editPhotos(edits, confirmedCount: 2)
        #expect(try await repository.allPhotos() != before)
        // 다른 값만 바꾼 것은 되돌리기를 막지 않고, 되돌려도 남는다.
        _ = try await repository.editPhotos(["photo-01": PhotoEdits(favorite: true)], confirmedCount: nil)

        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 2)) {
            try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        }
        _ = try await repository.undoChange(id: try #require(change.id), confirmedCount: 2)
        var expected = before
        expected[0].favorite = true
        #expect(try await repository.allPhotos() == expected)
        await #expect(throws: PhotoRepositoryError.alreadyUndone) {
            try await repository.undoChange(id: try #require(change.id), confirmedCount: 2)
        }
    }

    @Test("긴 장소 이름을 쓰거나 지운 뒤 되돌렸을 때, 바꾸기 전 이름으로 돌아가고 짧은 이름은 그대로여야 한다")
    func undoRestoresPlaceDetail() async throws {
        let before = try await repository.allPhotos()
        // photo-29는 긴 이름이 있고, photo-02는 위치만 있고 이름이 없다.
        let edits = ["photo-29": PhotoEdits(placeDetail: .clear), "photo-02": PhotoEdits(placeDetail: .set("소공동 · 서울"))]
        let change = try await repository.editPhotos(edits, confirmedCount: 2)
        let changed = Dictionary(uniqueKeysWithValues: change.photos.map { ($0.id, $0) })
        #expect(changed["photo-29"]?.placeDetail == nil && changed["photo-29"]?.placeName == "애월")
        #expect(changed["photo-02"]?.placeDetail == "소공동 · 서울" && changed["photo-02"]?.placeName == nil)

        _ = try await repository.undoChange(id: try #require(change.id), confirmedCount: 2)
        #expect(try await repository.allPhotos() == before)
    }

    @Test("짧은 장소 이름을 채운 뒤 되돌렸을 때, 빈 이름으로 돌아가야 한다")
    func undoRestoresPlaceName() async throws {
        let before = try await repository.allPhotos()
        let change = try await repository.editPhotos(
            ["photo-02": PhotoEdits(placeDetail: .set("태평로1가 · 서울"), placeName: .set("태평로1가"))], confirmedCount: nil
        )
        #expect(change.photos.first?.placeName == "태평로1가")

        _ = try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        #expect(try await repository.allPhotos() == before)
    }

    @Test("되돌리려는 사진 중 같은 값을 나중에 또 바꾼 사진이 있을 때, 아무것도 되돌리지 않고 그 사진을 알려야 한다")
    func undoStopsWhenChangedLater() async throws {
        let edits = ["photo-01": PhotoEdits(favorite: true), "photo-02": PhotoEdits(favorite: true)]
        let change = try await repository.editPhotos(edits, confirmedCount: 2)
        _ = try await repository.editPhotos(["photo-02": PhotoEdits(favorite: false)], confirmedCount: nil)

        // 장 수 확인보다 먼저 알린다.
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-02"])) {
            try await repository.undoChange(id: try #require(change.id), confirmedCount: nil)
        }
        #expect(try await repository.photo(id: "photo-01").favorite)
        await #expect(throws: PhotoRepositoryError.changeNotFound("change-none")) {
            try await repository.undoChange(id: "change-none", confirmedCount: nil)
        }
    }
}

/// 목 저장소의 휴지통이 서버의 `POST /photos/trash`와 같은 약속을 지키는지.
struct MockTrashTests {
    private let library: MockLibrary
    private let repository: MockPhotoRepository

    init() throws {
        library = try .load()
        repository = MockPhotoRepository(library: library)
    }

    @Test("장 수가 다르거나 없는 사진이나 지우는 중인 사진이 섞였을 때, 아무것도 휴지통으로 보내지 않아야 한다")
    func rejectsWholeRequest() async throws {
        await #expect(throws: PhotoRepositoryError.confirmationRequired(targetCount: 2)) {
            try await repository.trashPhotos(["photo-01", "photo-02"], confirmedCount: 1, changeId: "1")
        }
        await #expect(throws: PhotoRepositoryError.photoNotFound("photo-none")) {
            try await repository.trashPhotos(["photo-01", "photo-none"], confirmedCount: 2, changeId: "1")
        }
        await repository.startPurging(["photo-02"])
        await #expect(throws: PhotoRepositoryError.photoPurging(["photo-02"])) {
            try await repository.trashPhotos(["photo-01", "photo-02"], confirmedCount: 2, changeId: "1")
        }
        #expect(try await repository.allPhotos() == library.photos)
        // 거절된 id는 쓰지 않은 것이라 고쳐서 다시 보낼 수 있다.
        #expect(try await repository.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "1").changedCount == 1)
    }

    @Test("이미 휴지통에 있는 사진이 섞였을 때, 그 사진은 버린 시각을 지키고 되돌려도 휴지통에 남아야 한다")
    func skipsTrashedPhotos() async throws {
        _ = try await repository.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "1")
        let trashedAt = try await repository.photo(id: "photo-01").deletedAt
        let change = try await repository.trashPhotos(["photo-01", "photo-02"], confirmedCount: 2, changeId: "2")
        #expect(change.id == "2" && change.changedCount == 1)
        #expect(try await repository.photo(id: "photo-01").deletedAt == trashedAt)

        _ = try await repository.undoChange(id: "2", confirmedCount: 1)
        #expect(try await repository.photo(id: "photo-01").deletedAt == trashedAt)
        #expect(try await repository.photo(id: "photo-02").deletedAt == nil)
        #expect(try await repository.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "3").id == nil)
    }

    @Test("되돌린 요청이 같은 id로 다시 왔을 때, 또 버리지 않고 내용이 다르면 거절해야 한다")
    func replaysRequest() async throws {
        _ = try await repository.trashPhotos(["photo-01", "photo-02"], confirmedCount: 2, changeId: "1")
        _ = try await repository.undoChange(id: "1", confirmedCount: 2)
        let replayed = try await repository.trashPhotos(["photo-01", "photo-02"], confirmedCount: 2, changeId: "1")
        #expect(replayed.isUndone && replayed.photos.allSatisfy { $0.deletedAt == nil })
        #expect(try await repository.allPhotos() == library.photos)
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.trashPhotos(["photo-03"], confirmedCount: nil, changeId: "1")
        }
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.editPhotos(["photo-01": PhotoEdits(favorite: true)], confirmedCount: nil, changeId: "1")
        }
    }

    @Test("휴지통에 넣고 꺼냈을 때, 사진이 나가고 들어온 폴더의 수정 시각만 바뀌어야 한다")
    func touchesFolder() async throws {
        let before = library.folders
        _ = try await repository.trashPhotos(["photo-01"], confirmedCount: nil, changeId: "1")
        let after = try await repository.folders()
        #expect(zip(before, after).filter { $0.updatedAt != $1.updatedAt }.map(\.0.id) == ["folder-inbox"])
    }
}
