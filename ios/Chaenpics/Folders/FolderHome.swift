import Foundation

/// 폴더 홈에 보여줄 값. 저장소에서 읽은 목록으로 한 번에 계산한다.
struct FolderHome: Sendable, PhotoEditable {
    private var folders: [Folder]
    private var photos: [Photo]

    /// 받은 편지함은 아직 폴더에 넣지 않은 사진이 있는 곳이라 폴더 수에 넣지 않는다.
    let folderCount: Int
    let photoCount: Int
    let totalBytes: Int
    let inbox: Folder
    let inboxPhotoCount: Int
    /// 지도에 올라가는 사진 수. 위치(바꾼 위치가 먼저)가 있는 사진이다.
    let locatedCount: Int
    let favoriteCount: Int
    /// 맨 위 "여행" 폴더. 없으면 홈에 여행 칸을 두지 않는다.
    let travel: Folder?
    /// 여행 폴더 바로 아래 폴더 수.
    let tripCount: Int
    /// 받은 편지함을 뺀 맨 위 폴더.
    let cards: [FolderCard]

    init(folders: [Folder], photos: [Photo], inboxId: Folder.ID) throws {
        guard let inbox = folders.first(where: { $0.id == inboxId }) else {
            throw PhotoRepositoryError.folderNotFound(inboxId)
        }
        self.init(folders: folders, photos: photos, inbox: inbox)
    }

    private init(folders: [Folder], photos: [Photo], inbox: Folder) {
        let tree = FolderTree(folders: folders, photos: photos)

        self.folders = folders
        self.photos = photos
        self.inbox = inbox
        folderCount = folders.count - 1
        photoCount = photos.count
        totalBytes = photos.reduce(0) { $0 + $1.bytes }
        inboxPhotoCount = photos.count { $0.folderId == inbox.id }
        locatedCount = photos.count { $0.location != nil && $0.deletedAt == nil }
        favoriteCount = photos.count(where: \.favorite)
        travel = tree.topFolder(named: "여행")
        tripCount = travel.map { tree.children(of: $0.id).count } ?? 0
        cards = tree.children(of: nil)
            .filter { $0.id != inbox.id }
            .map(tree.card)
    }

    /// 방금 만들어 아직 사진이 없는 폴더를 넣는다. 하위 폴더는 카드의 폴더 수에 바로 더해진다.
    mutating func addFolder(_ folder: Folder) {
        // 만들기 응답보다 먼저 끝난 읽기에 이미 들어 있을 수 있다.
        guard !folders.contains(where: { $0.id == folder.id }) else { return }
        self = FolderHome(folders: folders + [folder], photos: photos, inbox: inbox)
    }

    /// 이름이 바뀐 폴더로 바꿔 끼운다. 받은 편지함은 이름을 바꾸지 않는다.
    mutating func renameFolder(_ renamed: Folder) {
        guard let index = folders.firstIndex(where: { $0.id == renamed.id }) else { return }
        folders[index] = renamed
        self = FolderHome(folders: folders, photos: photos, inbox: inbox)
    }

    mutating func apply(_ savedEdits: [SavedEdit]) {
        photos.apply(savedEdits)
        self = FolderHome(folders: folders, photos: photos, inbox: inbox)
    }
}

/// 폴더 하나. 장 수와 대표 사진에는 하위 폴더의 사진도 들어간다.
struct FolderCard: Identifiable, Hashable, Sendable {
    static let coverCount = 3

    let folder: Folder
    let subfolderCount: Int
    /// 하위 폴더까지 합쳐 가장 최근에 바뀐 시각.
    let updatedAt: Date
    private(set) var photoCount: Int
    /// 최대 3장. 폴더에 정해 둔 대표 사진이 먼저, 나머지는 최근에 찍은 순서다.
    let coverPhotoIds: [Photo.ID]
    /// 대표 사진 중 편집한 사진의 `editJson`. 표지에도 편집한 모습을 보인다.
    let coverEdits: [Photo.ID: String]

    var id: Folder.ID { folder.id }

    /// 뒤에서 보내는 동안 숨긴 사진(`BatchSender`)을 장 수에서 뺀다. 폴더 안 화면의 제목 옆 수와 맞춘다.
    func hiding(_ count: Int) -> FolderCard {
        var card = self
        card.photoCount -= count
        return card
    }

    init(folder: Folder, subfolderCount: Int, updatedAt: Date, photos: [Photo]) {
        self.folder = folder
        self.subfolderCount = subfolderCount
        self.updatedAt = updatedAt
        photoCount = photos.count
        let covers = photos
            .sorted { left, right in
                let leftIsCover = left.id == folder.coverPhotoId
                let rightIsCover = right.id == folder.coverPhotoId
                if leftIsCover != rightIsCover { return leftIsCover }
                // 같은 시각이면 열 때마다 대표 사진이 바뀌지 않게 id로 순서를 정한다.
                return (left.takenAt, left.id) > (right.takenAt, right.id)
            }
            .prefix(Self.coverCount)
        coverPhotoIds = covers.map(\.id)
        coverEdits = Dictionary(covers.compactMap { photo in photo.editJson.map { (photo.id, $0) } }) { first, _ in first }
    }
}

extension FolderHome: FolderRenamable {
    var renamableFolders: [Folder] { folders }
}
