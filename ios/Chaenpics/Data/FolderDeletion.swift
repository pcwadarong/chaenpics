import Foundation

/// 폴더를 지우는 두 가지(api/README "폴더만 지우기", "안의 것까지 휴지통으로와 복구"). 소유자가 지울 때마다 고른다.
enum FolderDeleteMode: Hashable, Sendable {
    /// 바로 든 사진과 바로 아래 폴더를 한 칸 위로 올리고 폴더만 없앤다. 위가 없으면 사진은 받은 편지함, 폴더는 맨 위로 간다.
    case remove
    /// 폴더와 그 아래 폴더 전부, 그 안의 사진 전부를 휴지통으로 보낸다.
    case trash
}

/// 사용자가 확인한 수. 서버가 쓰는 순간에 다시 세어 다르면 아무것도 바꾸지 않는다(AGENTS.md 0번 6항).
/// 폴더만 지우기는 바로 든 사진과 바로 아래 폴더, 휴지통으로는 하위 폴더까지의 사진과 자기를 넣은 폴더 수다.
struct FolderCounts: Hashable, Sendable {
    let photoCount: Int
    let folderCount: Int

    static let empty = FolderCounts(photoCount: 0, folderCount: 0)
}

/// 서버에 들어간 폴더 지우기. 되돌리기 알림이 쓴다.
struct FolderDeletion: Identifiable, Hashable, Sendable {
    let id: PhotoChange.ID
    let folderId: Folder.ID
    let mode: FolderDeleteMode
    /// 옮기거나 휴지통에 넣은 사진 수. 되돌릴 때 이 수를 확인받는다.
    let photoCount: Int
    var isUndone = false
}

/// 지울 폴더를 고른 순간의 모양. 고르기 시트에 보일 수와 갈 곳을 받아 둔 목록에서 센다.
struct FolderDeletePlan: Identifiable, Hashable, Sendable {
    let folder: Folder
    /// 사진과 하위 폴더가 올라갈 위 폴더. 맨 위 폴더면 nil이다.
    let parent: Folder?
    /// 폴더만 지우기의 수: 바로 든 사진과 바로 아래 폴더.
    let removing: FolderCounts
    /// 휴지통으로의 수: 하위 폴더까지 사진 전부와 자기를 넣은 폴더 전부.
    let trashing: FolderCounts
    /// 되돌리기가 막혔을 때 알릴 사진 이름. 하위 폴더까지 모두 담는다.
    let fileNames: [Photo.ID: String]
    /// 휴지통으로 보내면 없어지는 폴더. 자기와 하위 폴더 전부다.
    let trashedFolderIds: Set<Folder.ID>

    var id: Folder.ID { folder.id }

    /// 사진도 하위 폴더도 없다. 묻지 않고 바로 지운다(소유자 결정). 빈 하위 폴더만 있어도 빈 폴더가 아니다.
    var isEmpty: Bool { removing == .empty }

    func counts(for mode: FolderDeleteMode) -> FolderCounts {
        mode == .remove ? removing : trashing
    }

    init(folder: Folder, folders: [Folder], photos: [Photo]) {
        let tree = FolderTree(folders: folders, photos: photos)
        let subtree = tree.allPhotos(in: folder)
        self.folder = folder
        parent = folder.parentId.flatMap(tree.folder)
        removing = FolderCounts(
            photoCount: photos.count { $0.folderId == folder.id },
            folderCount: tree.children(of: folder.id).count
        )
        trashing = FolderCounts(photoCount: subtree.count, folderCount: tree.descendants(of: folder).count + 1)
        fileNames = Dictionary(subtree.map { ($0.id, $0.fileName) }) { first, _ in first }
        trashedFolderIds = Set(([folder] + tree.descendants(of: folder)).map(\.id))
    }
}
