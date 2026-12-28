import SwiftUI

/// 사진 정보의 폴더 줄에서 여는 옮기기. 사진 화면은 폴더 나무를 읽지 않아 열 때 읽고, 다 읽으면 다른 화면과 같은 옮기기 시트가 된다.
/// 폴더 나무와 새 폴더 만들기는 검색 화면이 쓰는 것을 그대로 쓴다.
struct PhotoMoveSheet: View {
    /// 보고 있는 칸의 사진. RAW와 함께 찍은 사진은 묶음 전체다.
    let photos: [Photo]
    let editor: PhotoEditor
    /// 옮겼거나 옮겼는지 모르는 채로 닫았을 때 사진 화면이 다시 읽는다.
    /// 사진 화면은 연 때의 폴더 목록만 알아, 시트에서 새로 만든 폴더는 다시 읽어야 폴더 줄에 이름이 나온다.
    let reload: () -> Void

    @State private var destinations: SearchModel
    @State private var form: MoveForm?

    init(photos: [Photo], repository: any PhotoRepository, editor: PhotoEditor, reload: @escaping () -> Void) {
        self.photos = photos
        self.editor = editor
        self.reload = reload
        _destinations = State(initialValue: SearchModel(repository: repository, editor: editor))
    }

    var body: some View {
        if let form {
            MoveSheet(form: form, moved: reload)
                .onDisappear { if form.isUncertain { reload() } }
        } else {
            // 옮기기 시트와 같은 높이와 제목으로 두어, 다 읽었을 때 시트가 움직이지 않는다.
            SheetScaffold(title: "\(photos.count.photoCountText) 옮기기") {
                LoadableContent(loader: destinations.loader, failureMessage: "폴더를 불러오지 못했어요") { _ in EmptyView() }
            }
            .loads(destinations.loader)
            .onChange(of: destinations.tree != nil, initial: true) {
                guard form == nil, destinations.tree != nil else { return }
                form = MoveForm(
                    photos: photos, model: destinations, editor: editor, homes: HomeLocationStore.live.homeCoordinates
                )
            }
        }
    }
}
