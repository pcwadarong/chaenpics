import SwiftUI

extension View {
    /// 선택 막대의 삭제 버튼에 붙이는 작은 확인 창. iOS 26에서는 버튼에서 나온 말풍선으로 뜬다.
    /// 장 수와 남는 사진이 없다는 경고가 글(`trashMessage`)에 들어 있어 이 창이 장 수 확인이다.
    /// 대상은 창을 연 순간의 것으로 정해 두고, 바깥을 누르면 아무것도 하지 않고 닫힌다.
    func trashConfirmation(_ target: Binding<BatchTarget?>, confirm: @escaping (BatchTarget) -> Void) -> some View {
        confirmationDialog(
            "삭제", isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            titleVisibility: .hidden, presenting: target.wrappedValue
        ) { target in
            Button(target.trashTitle, role: .destructive) { confirm(target) }
        } message: { target in
            Text(target.trashMessage)
        }
    }
}

extension BatchTarget {
    /// 사진 화면의 확인 창과 같은 말("사진 1장 삭제").
    var trashTitle: String { "사진 \(changingPhotos.count.photoCountText) 삭제" }

    /// 확인 창의 글. iOS가 창의 글 높이를 정해 두어 시트의 글(`detail`)은 잘린다.
    /// 장 수와 남는 사진이 없는 묶음만 남기고, 남길 사진이 모두 남으면 한 장을 지울 때와 같은 글이다.
    var trashMessage: String {
        let lead = "사진 \(changingPhotos.count.photoCountText)을 휴지통으로 보내요."
        let whole = keptGroups.filter { $0.keptPhotoId == nil }.count + emptiedCopyGroupCount
        if whole == 0 { return "\(lead) 30일 동안 되돌릴 수 있어요." }
        if keptGroups.count + copyGroupCount == 1 { return "\(lead) 이 묶음에는 남는 사진이 없어요." }
        return "\(lead) 묶음 \(whole.countText)개에는 남는 사진이 없어요."
    }
}
