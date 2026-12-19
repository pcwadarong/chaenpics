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

    @Test("썸네일을 읽었을 때, 60장 모두 원본 비율의 단색 이미지여야 한다")
    func thumbnailsAreSolidColor() async throws {
        for photo in try MockLibrary.load().photos {
            let image = try #require(try await repository.thumbnail(for: photo.id, size: .small).cgImage)
            let ratio = Double(image.width) / Double(image.height)

            #expect(max(image.width, image.height) == 512)
            // 짧은 변을 픽셀로 반올림한 만큼만 어긋날 수 있다.
            #expect(abs(ratio / (Double(photo.width) / Double(photo.height)) - 1) < 0.01)
            #expect(try isSolid(image), "\(photo.id)")
        }
    }

    @Test("큰 썸네일을 읽었을 때, 긴 변은 1600px이어야 한다")
    func largeThumbnailSize() async throws {
        let image = try #require(try await repository.thumbnail(for: "photo-01", size: .large).cgImage)

        #expect(image.width == 1600)
        #expect(image.height == 1200)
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
}
