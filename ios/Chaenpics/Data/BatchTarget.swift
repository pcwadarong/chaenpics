import Foundation

/// 고른 사진에 한꺼번에 하는 일과 그 대상. 확인한 순간의 값이라, 저장하기 직전의 값과 맞춰 보는 데도 쓴다.
struct BatchTarget: Hashable, Sendable {
    enum Action: Hashable, Sendable {
        case favorite(Bool)
        case move(to: Folder)
        case trash
        case restore
    }

    let action: Action
    /// 고른 사진 전부. 접은 묶음은 안의 사진이 모두 들어 있다.
    let photos: [Photo]

    /// 실제로 바뀌는 사진. 이미 그 상태인 사진까지 보내면 기록에 남아, 그 사진을 나중에 바꿨을 때 전체를 되돌리지 못한다.
    var changingPhotos: [Photo] {
        switch action {
        case .favorite(let isOn): photos.filter { $0.favorite != isOn }
        case .move(let folder): photos.filter { $0.folderId != folder.id }
        case .trash, .restore: photos
        }
    }

    var changingIds: Set<Photo.ID> { Set(changingPhotos.map(\.id)) }

    /// 모두 이미 켜져 있을 때만 끈다.
    static func favorites(of photos: [Photo]) -> BatchTarget {
        BatchTarget(action: .favorite(!photos.allSatisfy(\.favorite)), photos: photos)
    }

    /// 다시 읽은 대상이 확인한 것과 같은지. 그 사이에 다른 폴더로 옮겨진 사진까지 옮기면, 되돌려도 사용자가 본 폴더로 가지 않는다.
    func isSame(as confirmed: BatchTarget) -> Bool {
        guard photos.count == confirmed.photos.count, changingIds == confirmed.changingIds else { return false }
        guard case .move = action else { return true }
        return photos.folderIdsByPhoto == confirmed.photos.folderIdsByPhoto
    }

    /// 방금 읽은 사진으로 다시 만든 대상. 사라진 사진은 빠지고, 고르지 않은 사진은 들어오지 않는다.
    func refreshed(from allPhotos: [Photo]) -> BatchTarget {
        let photoIds = Set(photos.map(\.id))
        return BatchTarget(action: action, photos: allPhotos.filter { photoIds.contains($0.id) })
    }
}

private extension [Photo] {
    var folderIdsByPhoto: [Photo.ID: Folder.ID] { Dictionary(uniqueKeysWithValues: map { ($0.id, $0.folderId) }) }
}

/// 확인한 사진이 그 사이에 휴지통에 들어가거나 나왔거나, 즐겨찾기나 폴더가 달라졌다. 아무것도 바꾸지 않았다.
struct BatchTargetChangedError: Error {
    let target: BatchTarget
}

/// 고른 사진을 한꺼번에 바꾼 기록 하나. `id`로 한 번에 되돌린다.
struct BatchChange: Identifiable, Hashable, Sendable {
    let id: PhotoChange.ID
    let action: BatchTarget.Action
    /// 실제로 바뀐 장 수.
    let count: Int
    /// 되돌리지 못하게 막은 사진을 알릴 때 쓴다. 휴지통으로 간 사진은 화면의 목록에 없다.
    let fileNames: [Photo.ID: String]
}

/// 알림과 되돌리기 시트에 보이는 글.
extension BatchChange {
    private var target: String { "사진 \(count.photoCountText)을" }

    var summary: String {
        switch action {
        case .favorite(true): "\(target) 즐겨찾기에 넣었어요"
        case .favorite(false): "\(target) 즐겨찾기에서 뺐어요"
        case .move(let folder): "\(target) \(folder.name) 폴더로 옮겼어요"
        case .trash: "\(target) 휴지통으로 보냈어요"
        case .restore: "\(target) 복구했어요"
        }
    }

    var undoTitle: String {
        switch action {
        case .favorite: "즐겨찾기 되돌리기"
        case .move: "옮기기 되돌리기"
        case .trash: "휴지통에서 꺼내기"
        case .restore: "복구 되돌리기"
        }
    }

    var undoDetail: String {
        let target = count == 1 ? target : "\(target) 모두"
        return switch action {
        case .favorite(true): "\(target) 즐겨찾기에서 다시 빼요"
        case .favorite(false): "\(target) 즐겨찾기에 다시 넣어요"
        case .move, .trash: "\(target) 원래 있던 폴더로 되돌려요"
        case .restore: "\(target) 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요"
        }
    }

    var laterChange: String {
        switch action {
        case .favorite: "즐겨찾기를 또 바꾼"
        case .move: "다른 폴더로 또 옮긴"
        case .trash: "휴지통에서 꺼냈거나, 다시 버렸거나, 완전히 지운"
        case .restore: "다시 휴지통으로 보낸"
        }
    }
}
