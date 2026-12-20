import Foundation

/// 사진에 딸린 메모나 링크 하나. 둘은 더하고 고치고 없애고 되돌리는 규칙이 같다.
protocol PhotoAttachment: Identifiable, Hashable, Sendable where ID == String {
    /// 사용자가 쓰는 값.
    associatedtype Content: Hashable & Sendable

    /// 딸린 사진. 날짜 메모는 nil이다.
    var attachedPhotoId: Photo.ID? { get }
    /// 이 내용을 보내서 생긴 것인지.
    func isMade(from content: Content) -> Bool
}

enum AttachmentEdit<Item: PhotoAttachment>: Hashable, Sendable {
    case add(Photo.ID, Item.Content)
    case update(Item.ID, Item.Content)
    case remove(Item.ID)
}

/// 메모나 링크 하나를 바꾼 결과.
struct AttachmentChange<Item: PhotoAttachment>: Sendable {
    /// 되돌릴 때 쓴다. 이미 그 상태여서 바뀐 것이 없으면 nil이다.
    let id: PhotoChange.ID?
    /// 바꾼 뒤에 이 사진에 딸린 것 전부.
    let items: [Item]
    /// 다시 보낸 요청이고, 처음 바꾼 뒤에 이미 되돌려졌다.
    var isUndone = false
}

/// 지웠고 아직 되돌리지 않은 메모나 링크. 앱을 다시 켜면 사라진다.
struct RemovedAttachment: Identifiable, Hashable, Sendable {
    enum Kind: Sendable {
        case memo, link

        var name: String {
            switch self {
            case .memo: "메모"
            case .link: "링크"
            }
        }
    }

    enum Undo: Sendable {
        case ready, sending, failed
        /// 완전히 지우는 중인 사진이라 다시 눌러도 되돌릴 수 없다.
        case purging
    }

    let id: PhotoChange.ID
    let photoId: Photo.ID
    let kind: Kind
    var undo = Undo.ready

    var message: String {
        switch undo {
        case .ready, .sending: "\(kind.name)를 지웠어요"
        case .failed: "\(kind.name)를 되돌리지 못했어요. 다시 시도해 주세요"
        case .purging: "완전히 지우는 중인 사진이라 \(kind.name)를 되돌릴 수 없어요"
        }
    }
}
