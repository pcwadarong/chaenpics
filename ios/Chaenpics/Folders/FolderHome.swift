import Foundation

/// 폴더 홈에 보여줄 값. 저장소에서 읽은 목록으로 한 번에 계산한다.
struct FolderHome: Sendable {
    /// 받은 편지함은 아직 폴더에 넣지 않은 사진이 있는 곳이라 폴더 수에 넣지 않는다.
    private(set) var folderCount: Int
    let photoCount: Int
    let totalBytes: Int
    let inbox: Folder
    let inboxPhotoCount: Int
    let memoPhotoCount: Int
    let favoriteCount: Int
    /// 받은 편지함을 뺀 맨 위 폴더.
    private(set) var cards: [FolderCard]

    init(folders: [Folder], photos: [Photo], memos: [Memo], inboxId: Folder.ID) throws {
        guard let inbox = folders.first(where: { $0.id == inboxId }) else {
            throw PhotoRepositoryError.folderNotFound(inboxId)
        }
        let childrenByParent = Dictionary(grouping: folders, by: \.parentId)
        let photosByFolder = Dictionary(grouping: photos, by: \.folderId)

        func descendants(of folder: Folder) -> [Folder] {
            (childrenByParent[folder.id] ?? []).flatMap { [$0] + descendants(of: $0) }
        }

        self.inbox = inbox
        folderCount = folders.count - 1
        photoCount = photos.count
        totalBytes = photos.reduce(0) { $0 + $1.bytes }
        inboxPhotoCount = photosByFolder[inboxId]?.count ?? 0
        memoPhotoCount = Set(photos.map(\.id)).intersection(memos.photoIds).count
        favoriteCount = photos.count(where: \.favorite)
        cards = (childrenByParent[nil] ?? [])
            .filter { $0.id != inboxId }
            .map { folder in
                let subfolders = descendants(of: folder)
                return FolderCard(
                    folder: folder,
                    subfolderCount: subfolders.count,
                    updatedAt: ([folder] + subfolders).map(\.updatedAt).max() ?? folder.updatedAt,
                    photos: ([folder] + subfolders).flatMap { photosByFolder[$0.id] ?? [] }
                )
            }
    }

    /// 방금 만들어 아직 사진이 없는 맨 위 폴더를 넣는다.
    mutating func addTopLevelFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !cards.contains(where: { $0.id == folder.id }) else { return }
        folderCount += 1
        cards.append(FolderCard(folder: folder, subfolderCount: 0, updatedAt: folder.updatedAt, photos: []))
    }
}

/// 맨 위 폴더 하나. 장 수와 대표 사진에는 하위 폴더의 사진도 들어간다.
struct FolderCard: Identifiable, Hashable, Sendable {
    static let coverCount = 3

    let folder: Folder
    let subfolderCount: Int
    /// 하위 폴더까지 합쳐 가장 최근에 바뀐 시각.
    let updatedAt: Date
    let photoCount: Int
    /// 최대 3장. 폴더에 정해 둔 대표 사진이 먼저, 나머지는 최근에 찍은 순서다.
    let coverPhotoIds: [Photo.ID]

    var id: Folder.ID { folder.id }

    init(folder: Folder, subfolderCount: Int, updatedAt: Date, photos: [Photo]) {
        self.folder = folder
        self.subfolderCount = subfolderCount
        self.updatedAt = updatedAt
        photoCount = photos.count
        coverPhotoIds = photos
            .sorted { left, right in
                let leftIsCover = left.id == folder.coverPhotoId
                let rightIsCover = right.id == folder.coverPhotoId
                if leftIsCover != rightIsCover { return leftIsCover }
                // 같은 시각이면 열 때마다 대표 사진이 바뀌지 않게 id로 순서를 정한다.
                return (left.takenAt, left.id) > (right.takenAt, right.id)
            }
            .prefix(Self.coverCount)
            .map(\.id)
    }
}

extension [Memo] {
    var photoIds: Set<Photo.ID> {
        Set(filter { $0.targetKind == .photo }.map(\.targetId))
    }
}
