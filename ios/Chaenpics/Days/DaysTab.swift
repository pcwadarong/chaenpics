import SwiftUI

enum DaysRoute: Hashable {
    /// `from`은 들어온 화면의 이름이다. 사진 화면의 뒤로 버튼에 나온다.
    case photo(Photo.ID, in: [Photo.ID], from: String)
    /// 사진 정보의 태그에서 여는 연결 보기.
    case tag(Tag.ID)
}

/// 하단 탭의 날짜별. 보던 보기, 날짜, 스크롤 자리는 탭을 오가도 남는다(`TabView`가 화면을 들고 있다).
struct DaysTab: View {
    let repository: any PhotoRepository
    let editor: PhotoEditor
    /// 다른 탭에서 보러 온 사진. 오면 들어간 화면을 닫고 첫 화면에서 그 사진을 보여 준다.
    var reveal: DaysReveal?

    @State private var path: [DaysRoute] = []
    /// 여기서 연 사진 화면이 얼굴에 이름을 붙이고, 아래 알림이 되돌린다. 얼굴을 누르기 전에는 읽지 않는다.
    @State private var people: PeopleModel
    @Environment(\.isSelectingPhotos) private var isSelectingPhotos

    init(repository: any PhotoRepository, editor: PhotoEditor, reveal: DaysReveal? = nil) {
        self.repository = repository
        self.editor = editor
        self.reveal = reveal
        _people = State(initialValue: PeopleModel(repository: repository, editor: editor))
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationStack(path: $path) {
                DaysScreen(placement: .tab, reveal: reveal, repository: repository, editor: editor) { path.append(.photo($0, in: $1, from: DaysScreen.origin)) }
                    .screenTint()
                    // 막대는 숨겨도 제목은 남긴다. 들어간 화면의 뒤로 버튼과 길게 눌러 고르는 목록에 이 이름이 나온다.
                    .navigationTitle(DaysScreen.origin)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(for: DaysRoute.self) { route in
                        destination(for: route).screenTint()
                    }
            }
            .barTint()
            // 사진 칸과 사진 화면이 같은 이름표를 써서, 사진 화면이 칸에서 커져 나오고 보던 사진의 칸으로 돌아간다.
            .photoZoomNamespace()
            // 화면 위에 떠서 뒤의 사진이 보이고 눌린다. 탭 막대, 선택 바, 사진 화면의 아래 막대 위에 놓인다.
            .floatingNotices {
                SaveNotices(editor: editor)
                BatchUndoNotice(editor: editor, isHidden: isSelectingPhotos.wrappedValue)
                // 여기서 연 사진 화면에서도 비슷한 사진 묶음을 바꾼다.
                SimilarNotices(editor: editor, isSelecting: isSelectingPhotos.wrappedValue)
                PersonChangeNotices(editor: editor, model: people)
            }
        }
        .environment(\.openConnections) { path.append(.tag($0)) }
        .environment(\.peopleModel, people)
        .onChange(of: reveal) { path = [] }
    }

    @ViewBuilder
    private func destination(for route: DaysRoute) -> some View {
        switch route {
        case .photo(let id, let photoIds, let origin):
            PhotoScreen(photoId: id, photoIds: photoIds, origin: origin, repository: repository, editor: editor)
        case .tag(let id):
            ConnectionsScreen(
                tagId: id, model: PeopleModel(repository: repository, editor: editor), repository: repository,
                open: { path.append(.photo($0, in: $1, from: $2)) }
            )
        }
    }
}
