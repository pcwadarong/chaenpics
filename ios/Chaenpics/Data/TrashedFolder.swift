import Foundation

/// 휴지통의 폴더 칸(api/README "안의 것까지 휴지통으로와 복구"). 한 번의 "안의 것까지 휴지통으로"가 버린 폴더 묶음이고,
/// `id`는 그 묶음의 맨 위 폴더다. 칸에 든 사진은 휴지통 사진의 `trashFolderId`가 이 `id`인 것이다.
struct TrashedFolder: Identifiable, Hashable, Sendable, Decodable {
    let id: Folder.ID
    let name: String
    /// 버릴 때의 위 폴더. 복구할 때 이 폴더가 없으면 다른 자리로 간다.
    let parentId: Folder.ID?
    /// 맨 위 폴더를 버린 시각. 사진처럼 이때부터 30일을 센다.
    let deletedAt: Date
    /// 버린 변경의 id. 칸마다 다르다.
    let changeId: PhotoChange.ID
    /// 자기를 넣은 묶음의 폴더 수.
    let folderCount: Int
    /// 칸에 남은 휴지통 사진 수.
    let photoCount: Int

    /// 복구할 때 확인받는 수(AGENTS.md 0번 6항). 서버가 쓰는 순간에 다시 세어 다르면 아무것도 바꾸지 않는다.
    var counts: FolderCounts { FolderCounts(photoCount: photoCount, folderCount: folderCount) }

    /// 사진이 남지 않았고 버린 지 30일이 지났다. 서버는 목록에서 빼지만, 받은 뒤 시간이 지나도 `/sync`가 알리지 않아 앱도 거른다.
    func isExpired(at now: Date) -> Bool {
        photoCount == 0 && now.timeIntervalSince(deletedAt) >= TrashedPhoto.keepDays * 24 * 60 * 60
    }
}

/// 폴더 칸을 복구한 결과. 같은 `changeId`로 다시 보낸 답도 같은 모양이다.
struct TrashedFolderRestore: Hashable, Sendable {
    let id: PhotoChange.ID
    let folderId: Folder.ID
    /// 꺼낸 사진 수. 되돌릴 때 이 수를 확인받는다.
    let photoCount: Int
    let folderCount: Int
    /// 맨 위 폴더가 들어간 자리. nil이면 맨 위다. 원래 위 폴더가 지워졌으면 버릴 때와 다르다.
    let parentId: Folder.ID?
    /// 들어간 이름. 그 자리에 같은 이름이 있었으면 서버가 번호를 붙인다("1일차 (2)").
    let name: String
    /// 그 칸이 처음 버린 사진 중 이미 완전히 지운 수.
    let purgedCount: Int
    /// 앞서 되돌린 요청을 다시 보낸 답이다. 폴더는 다시 휴지통에 있다.
    var isUndone = false
}
