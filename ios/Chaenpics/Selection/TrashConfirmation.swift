import SwiftUI

extension View {
    /// 선택 막대의 삭제 버튼에 붙이는 작은 확인 창. iOS 26에서는 버튼에서 나온 말풍선으로 뜬다.
    /// 장 수와 남는 사진이 없다는 경고는 시트와 같은 글(`BatchTarget.detail`)에 들어 있어 이 창이 장 수 확인이다.
    /// 대상은 창을 연 순간의 것으로 정해 두고, 바깥을 누르면 아무것도 하지 않고 닫힌다.
    func trashConfirmation(_ target: Binding<BatchTarget?>, confirm: @escaping (BatchTarget) -> Void) -> some View {
        confirmationDialog(
            "삭제", isPresented: Binding(get: { target.wrappedValue != nil }, set: { if !$0 { target.wrappedValue = nil } }),
            titleVisibility: .hidden, presenting: target.wrappedValue
        ) { target in
            Button(target.trashTitle, role: .destructive) { confirm(target) }
        } message: { target in
            Text(target.detail)
        }
    }
}

extension BatchTarget {
    /// 사진 화면의 확인 창과 같은 말("사진 1장 삭제").
    var trashTitle: String { "사진 \(changingPhotos.count.photoCountText) 삭제" }
}
