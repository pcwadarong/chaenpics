import SwiftUI

/// 위치가 있는 사진 전체를 지도로 본다. 폴더 홈의 "지도" 칸에서 연다.
struct PhotoMapScreen: View {
    /// 지도에서 연 사진의 뒤로 버튼에 쓰는 이름.
    static let origin = "지도"

    let repository: any PhotoRepository
    let open: (FolderRoute) -> Void

    @State private var loader: Loader<[Photo]>
    @State private var shownPins: ShownPins<Version>?

    /// 지도의 사진이 바뀌는 때. 다시 읽으면 다른 기기에서 바꾼 사진이 들어올 수 있다.
    struct Version: Equatable, Sendable {
        let loadedCount: Int
        let editCount: Int
    }

    init(repository: any PhotoRepository, editor: PhotoEditor, open: @escaping (FolderRoute) -> Void) {
        self.repository = repository
        self.open = open
        // 폴더 홈이 이미 받아 둔 목록을 읽는다. 이 화면 때문에 서버에 새로 묻지 않는다.
        _loader = State(initialValue: Loader(editor: editor) { try await repository.allPhotos() })
    }

    var body: some View {
        LoadableView(loader: loader, failureMessage: "사진을 불러오지 못했어요") { photos in
            if photos.contains(where: { $0.location != nil && $0.deletedAt == nil }) {
                VStack(spacing: 0) {
                    // 사진이 멀리 흩어지면 처음에 한 곳만 담는다. 검색 지도처럼 보이는 범위의 장 수를 적어 밖에도 있다는 것을 알린다.
                    rangeRow
                    PhotoMap(
                        photos: photos, version: version, framing: true,
                        repository: repository, isLocked: false, shown: $shownPins
                    ) { pin in
                        open(.photo(in: pin, from: Self.origin))
                    }
                }
            } else {
                MessageText("위치가 있는 사진이 없어요")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Colors.paper)
        .navigationTitle("지도")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 검색의 장 수 줄과 같은 모양이다. 지도 위에 띄우지 않아 뒤로 버튼, 탭 막대, 법적 정보를 가리지 않는다.
    private var rangeRow: some View {
        let text = PhotoPins.rangeText(shownPins?.pins.photoIds.count ?? 0)
        return Text("→ \(text)")
            .centeredMetaFont()
            .foregroundStyle(Theme.Colors.pencil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 8)
            .opacity(shownPins == nil ? 0 : 1)
            .accessibilityLabel("사진 \(text)")
            .accessibilityHidden(shownPins == nil)
    }

    private var version: Version {
        Version(loadedCount: loader.loadedCount, editCount: loader.appliedEditCount)
    }
}
