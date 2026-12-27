import Foundation

/// 사진 화면의 삭제 버튼에 붙는 작은 확인 창. 누른 순간 보이던 사진으로 대상을 정해 두고, 확인 창에서 장 수를 보여준 뒤
/// 버튼을 눌러야 휴지통으로 보낸다(AGENTS.md 0번 6항). 묶음(RAW와 JPEG)은 무엇을 지울지 고르는 것과 장 수 확인을 한 창에서 한다.
/// 서버에서는 한 장씩 휴지통에 가서, 하나만 지우면 다른 하나는 혼자 남아 보이고 되살리면 다시 묶인다.
struct PhotoTrashRequest: Identifiable, Equatable {
    /// 확인 창을 연 순간의 장. 지운 뒤 다음 사진을 고르는 기준이다.
    let pageId: Photo.ID
    /// 휴지통 밖에 있는 묶음의 사진 전부. 표지가 먼저다. 묶음이 아니면 한 장이다.
    let members: [Photo]
    /// 지금 보고 있는 사진. 묶음에서 "이것만"의 대상이다.
    let shown: Photo

    var id: Photo.ID { pageId }

    enum Option: Hashable {
        case all, shownOnly
    }

    var isBundle: Bool { members.count > 1 }

    /// 응답을 받지 못했고, 다시 읽어도 사진이 남아 있다(다시 읽기에 실패했을 때도).
    static let uncertainMessage = "휴지통으로 보냈는지 확인하지 못했어요. 다시 시도해 주세요"
    static let failureMessage = "휴지통으로 보내지 못했어요. 다시 시도해 주세요"

    /// 창의 버튼. 묶음이면 전체와 보고 있는 것만 두 가지다.
    var options: [Option] { isBundle ? [.all, .shownOnly] : [.all] }

    /// 사진 앱처럼 짧은 한 문단. 장 수와 되돌릴 수 있는 기간을 적는다.
    var message: String {
        guard isBundle else {
            return "사진 \(members.count.photoCountText)을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요."
        }
        return "RAW와 함께 찍은 사진 \(members.count.photoCountText)이에요. 하나만 지우면 다른 하나는 남아요. 30일 동안 되돌릴 수 있어요."
    }

    func title(_ option: Option) -> String {
        switch option {
        case .all: "사진 \(members.count.photoCountText) 삭제"
        case .shownOnly: "\(shown.formatTitle) 1장만 삭제"
        }
    }

    func target(_ option: Option) -> BatchTarget {
        BatchTarget(action: .trash, photos: option == .all ? members : [shown])
    }
}

/// 사진 화면에서 장이 사라졌을 때 다음에 볼 장. 들어온 목록의 순서를 따른다.
enum PageAfterRemoval {
    /// `current`가 `before`에서 `after`로 바뀌며 사라졌다. 뒤에 남은 첫 장, 없으면 앞에 남은 마지막 장이다.
    /// 앞에 있던 장이 모두 빠지고 새로 돌아온 장만 있으면(앞의 삭제가 실패해 돌아옴) 그 첫 장, `after`가 비었을 때만 nil이다.
    /// `current`가 남아 있으면 그대로다.
    static func next<ID: Hashable>(from current: ID, before: [ID], after: [ID]) -> ID? {
        if after.contains(current) { return current }
        let remaining = Set(after)
        guard let index = before.firstIndex(of: current) else { return after.first }
        if let later = before[(index + 1)...].first(where: remaining.contains) { return later }
        return before[..<index].last(where: remaining.contains) ?? after.first
    }
}
