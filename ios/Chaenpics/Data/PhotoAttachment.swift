import Foundation

/// 메모나 링크가 딸린 곳. 링크는 사진에만 딸린다.
enum AttachmentOwner: Hashable, Sendable {
    case photo(Photo.ID)
    /// "2026-10-02" 형식의 날짜. 시간대가 없는 글이라 기기 시간대가 바뀌어도 다른 날이 되지 않는다.
    case day(String)
}

/// 사진이나 하루에 딸린 메모나 링크 하나. 둘은 더하고 고치고 없애고 되돌리는 규칙이 같다.
protocol PhotoAttachment: Identifiable, Hashable, Sendable where ID == String {
    /// 사용자가 쓰는 값.
    associatedtype Content: Hashable & Sendable

    var owner: AttachmentOwner { get }
    /// 이 내용을 보내서 생긴 것인지.
    func isMade(from content: Content) -> Bool
}

/// 고치려던 메모나 링크를 시트를 연 뒤 다른 곳에서 고쳤다. 아무것도 보내지 않았다.
struct AttachmentChangedElsewhere: Error, Equatable {}

/// 다시 보내려던 메모나 링크를 다른 곳에서 지웠다. 아무것도 보내지 않았고 쓴 글은 남겼다.
struct AttachmentRemovedElsewhere: Error, Equatable {}

/// 위치 없는 사진에 넣으려던 장소인데, 다시 보내기 전에 다른 곳에서 위치가 생긴 사진이 있다. 보내지 않고 파일은 `heldBack`으로 남긴다.
struct LocationAddedElsewhere: Error, Equatable {}

/// 위치 없는 사진에 넣으려던 장소인데, 다시 보내기 전에 서버에서 없어진 사진이 있다. 보내지 않고 파일은 `heldBack`으로 남긴다.
struct PhotoGoneElsewhere: Error, Equatable {}

enum AttachmentEdit<Item: PhotoAttachment>: Hashable, Sendable {
    case add(AttachmentOwner, Item.Content)
    case update(Item.ID, Item.Content)
    case remove(Item.ID)
}

/// 메모나 링크 하나를 바꾼 결과.
struct AttachmentChange<Item: PhotoAttachment>: Sendable {
    /// 되돌릴 때 쓴다. 이미 그 상태여서 바뀐 것이 없으면 nil이다.
    let id: PhotoChange.ID?
    /// 바꾼 뒤에 같은 사진이나 하루에 딸린 것 전부.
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
    let owner: AttachmentOwner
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
