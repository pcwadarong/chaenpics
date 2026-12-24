import Foundation

/// 사진 화면에서 묶음(RAW와 JPEG)을 지울 때 고르는 것. 고른 뒤에는 다른 삭제처럼 장 수를 확인받는다(`BatchSheet`).
/// 서버에서는 한 장씩 휴지통에 가서, 하나만 지우면 다른 하나는 혼자 남아 보이고 되살리면 다시 묶인다.
struct BundleTrashChoice: Identifiable {
    /// 휴지통 밖에 있는 묶음의 사진 전부. 표지가 먼저다.
    let members: [Photo]
    /// 지금 보고 있는 사진. "이것만 지우기"의 대상이다.
    let shown: Photo

    var id: Photo.ID { shown.id }

    enum Option: CaseIterable {
        case all, shownOnly
    }

    static let title = "묶음 지우기"
    static let message = "RAW와 JPEG를 함께 찍은 사진이에요. 하나만 지우면 다른 하나는 혼자 남아요"

    func title(_ option: Option) -> String {
        switch option {
        case .all: "묶음 전체 지우기 · \(members.count.photoCountText)"
        case .shownOnly: "이것만 지우기 · \(shown.formatTitle)"
        }
    }

    func target(_ option: Option) -> BatchTarget {
        BatchTarget(action: .trash, photos: option == .all ? members : [shown])
    }
}
