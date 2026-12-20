import UIKit

/// 서버 없이 화면을 만들 때 쓰는 저장소. 사진은 파일로 두지 않고 부를 때 단색으로 그린다.
/// 만든 폴더는 앱이 켜져 있는 동안만 남는다.
actor MockPhotoRepository: PhotoRepository {
    /// 느리거나 실패하는 서버를 흉내 낸다. 시뮬레이터에서 기다리는 화면과 실패 화면을 볼 때 쓴다.
    struct Trouble: Sendable {
        var delay = Duration.zero
        var failedReadCount = 0
    }

    private var library: MockLibrary
    private var trouble: Trouble

    init(library: MockLibrary, trouble: Trouble = Trouble()) {
        self.library = library
        self.trouble = trouble
    }

    func folders() async throws -> [Folder] {
        library.folders
    }

    func inboxFolderId() async throws -> Folder.ID {
        "folder-inbox"
    }

    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        if let parentId, !library.folders.contains(where: { $0.id == parentId }) {
            throw PhotoRepositoryError.folderNotFound(parentId)
        }
        try await Task.sleep(for: trouble.delay)
        let siblings = library.folders.filter { $0.parentId == parentId }
        let name = Folder.normalizedName(name)
        if name.isEmpty { throw PhotoRepositoryError.folderNameEmpty }
        if siblings.contains(where: { Folder.normalizedName($0.name) == name }) {
            throw PhotoRepositoryError.folderNameTaken
        }
        let folder = Folder(
            id: "folder-\(UUID().uuidString.lowercased())",
            parentId: parentId,
            name: name,
            sortOrder: (siblings.map(\.sortOrder).max() ?? -1) + 1,
            coverPhotoId: nil,
            offlinePinned: false,
            updatedAt: .now
        )
        library.folders.append(folder)
        return folder
    }

    func allPhotos() async throws -> [Photo] {
        try await Task.sleep(for: trouble.delay)
        if trouble.failedReadCount > 0 {
            trouble.failedReadCount -= 1
            throw URLError(.notConnectedToInternet)
        }
        return library.photos.filter { $0.deletedAt == nil }
    }

    func photos(in folderId: Folder.ID) async throws -> [Photo] {
        guard library.folders.contains(where: { $0.id == folderId }) else {
            throw PhotoRepositoryError.folderNotFound(folderId)
        }
        return library.photos.filter { $0.folderId == folderId && $0.deletedAt == nil }
    }

    func photo(id: Photo.ID) async throws -> Photo {
        library.photos[try index(of: id)]
    }

    func memos() async throws -> [Memo] {
        library.memos
    }

    func tags() async throws -> [Tag] {
        library.tags
    }

    func photoTags() async throws -> [PhotoTag] {
        library.photoTags
    }

    func similarGroups() async throws -> [SimilarGroup] {
        library.similarGroups
    }

    func similarMembers() async throws -> [SimilarMember] {
        library.similarMembers
    }

    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        let index = try index(of: photoId)
        let photo = library.photos[index]
        let scale = Double(size.maxEdge) / Double(max(photo.width, photo.height))
        let pixelSize = CGSize(
            width: (Double(photo.width) * scale).rounded(),
            height: (Double(photo.height) * scale).rounded()
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: pixelSize, format: format).image { context in
            Self.palette[index % Self.palette.count].setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))
        }
    }

    private func index(of id: Photo.ID) throws -> Int {
        guard let index = library.photos.firstIndex(where: { $0.id == id }) else {
            throw PhotoRepositoryError.photoNotFound(id)
        }
        return index
    }

    /// 시안의 사진 칸 색. 실제 사진이 들어갈 곳이라 `Theme`의 화면 색과 섞지 않는다.
    private static let palette: [UIColor] = [
        0x5DB8BC, 0xE8D9C4, 0xA7C4B5, 0xD8B48C, 0x6E9FA3, 0xE9D9A8,
        0xC9E7E8, 0xC8A58A, 0xB9C7A4, 0xF0D2B4, 0x8FB7BA,
    ].map { (hex: UInt32) in
        UIColor(
            red: CGFloat(hex >> 16 & 0xFF) / 255,
            green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
