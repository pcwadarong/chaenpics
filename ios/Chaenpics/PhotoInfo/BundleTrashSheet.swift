import SwiftUI

/// 사진 화면에서 묶음(RAW와 JPEG)을 지울 때 고르는 것.
struct BundleTrashChoice: Identifiable {
    /// 휴지통 밖에 있는 묶음의 사진 전부. 표지가 먼저다.
    let members: [Photo]
    /// 지금 보고 있는 사진. "이것만 지우기"의 대상이다.
    let shown: Photo

    var id: Photo.ID { shown.id }
}

/// 묶음 전체를 지울지, 보고 있는 것만 지울지 고른 뒤 장 수를 확인받는다.
/// 서버에서는 한 장씩 휴지통에 가서, 하나만 지우면 다른 하나는 혼자 남아 보이고 되살리면 다시 묶인다.
struct BundleTrashSheet: View {
    let choice: BundleTrashChoice
    let editor: PhotoEditor
    /// 휴지통으로 보낸 뒤 부른다.
    let trashed: (BatchTarget) -> Void
    /// 저장됐는지 모르는 채로 닫으면 부른다. 휴지통에 간 사진이 화면에 남아 있을 수 있다.
    let reload: () -> Void

    @State private var form: BatchForm?

    var body: some View {
        if let form {
            BatchSheet(form: form) { trashed(form.target) }
                .onDisappear { if form.isUncertain { reload() } }
        } else {
            SheetScaffold(title: "묶음 지우기", height: .half) {
                Text("RAW와 JPEG를 함께 찍은 사진이에요. 하나만 지우면 다른 하나는 혼자 남아요")
                    .font(Theme.Fonts.body)
                    .foregroundStyle(Theme.Colors.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    form = BatchForm(target: BatchTarget(action: .trash, photos: choice.members), editor: editor)
                } label: {
                    Text("묶음 전체 지우기 · \(choice.members.count.photoCountText)").frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, prominence: .destructive))
                Button {
                    form = BatchForm(target: BatchTarget(action: .trash, photos: [choice.shown]), editor: editor)
                } label: {
                    Text("이것만 지우기 · \(choice.shown.formatTitle)").frame(maxWidth: .infinity)
                }
                .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget))
            }
        }
    }
}
