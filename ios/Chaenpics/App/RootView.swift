import SwiftUI

enum AppTab: CaseIterable {
    case folders, cleanup, people, settings

    var label: String {
        switch self {
        case .folders: "폴더"
        case .cleanup: "정리"
        case .people: "인물"
        case .settings: "설정"
        }
    }

    var title: String {
        switch self {
        case .folders: "folders"
        case .cleanup: "cleanup"
        case .people: "people"
        case .settings: "settings"
        }
    }
}

struct RootView: View {
    let repository: any PhotoRepository
    @State private var selection = AppTab.folders
    @State private var isSelectingPhotos = false
    /// 한 탭에서 저장한 것이 다른 탭에도 바로 보이게 탭이 같이 쓴다.
    @State private var editor: PhotoEditor
    /// 서버 저장소일 때만 있다. 서버에 닿지 못함, 보내지 못한 변경, 새로 읽어야 함을 탭 막대 위에 알린다.
    @State private var server: ServerStatusModel?
    /// 위젯을 누르면 받는 사진 주소. 앱이 꺼져 있다가 열려도, 이미 열려 있어도 여기로 온다.
    @State private var photoLinks: PhotoLinkOpener

    init(repository: any PhotoRepository) {
        self.repository = repository
        _editor = State(initialValue: PhotoEditor(repository: repository))
        _server = State(initialValue: (repository as? any ServerConnection).map { ServerStatusModel(connection: $0) })
        _photoLinks = State(initialValue: PhotoLinkOpener(repository: repository))
    }

    var body: some View {
        VStack(spacing: 0) {
            // 기본 탭 막대는 iOS 26에서 둥근 유리 모양이라 숨기고 AppTabBar를 쓴다.
            // TabView 자체는 남겨야 탭을 오가도 각 탭의 스크롤과 화면 이동 상태가 유지된다.
            TabView(selection: $selection) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    screen(for: tab)
                        .toolbar(.hidden, for: .tabBar)
                        .tag(tab)
                }
            }
            // 고르는 중에도 보이게 탭 막대 묶음 밖에 둔다.
            if let notice = photoLinks.notice, !notice.showsOverSheets {
                SaveNotice(message: notice.message, buttonTitle: "확인") { photoLinks.closeNotice() }
            }
            // 고르는 동안에는 이 자리에 고른 장 수와 할 일이 놓인다.
            if !isSelectingPhotos {
                if let server { ServerNotices(model: server) }
                AppTabBar(selection: $selection)
            }
        }
        .onOpenURL { photoLinks.open($0) }
        // 폴더 탭이 그 사진을 열기 전에 다른 탭과 떠 있는 시트를 치운다.
        .onChange(of: photoLinks.opening) { _, opening in
            guard opening != nil else { return }
            PhotoLinkOpener.dismissPresentedScreens()
            selection = .folders
        }
        // 짧게 알리고 사라진다. 그 전에 다시 누르면 같은 문구여도 처음부터 다시 센다.
        .onChange(of: photoLinks.notice) { _, notice in
            if let notice, notice.showsOverSheets {
                OverSheetNotice.show(notice.message) { photoLinks.closeNotice() }
            } else {
                OverSheetNotice.hide()
            }
        }
        .task(id: photoLinks.notice) {
            guard photoLinks.notice != nil, (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            photoLinks.closeNotice()
        }
        .environment(\.serverReloads, server?.reloads ?? 0)
        .environment(\.isSelectingPhotos, $isSelectingPhotos)
        .exportsPhotos(from: repository)
        .background(Theme.Colors.paper)
        // 키보드가 올라올 때 탭 막대가 그 위로 따라 올라오지 않게 한다.
        .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func screen(for tab: AppTab) -> some View {
        switch tab {
        case .folders: FolderHomeScreen(repository: repository, editor: editor, photoLinks: photoLinks)
        case .people: PeopleScreen(repository: repository, editor: editor)
        case .cleanup: CleanupScreen(repository: repository, editor: editor)
        case .settings: SettingsScreen(notifier: .live, homes: .live)
        }
    }
}

extension EnvironmentValues {
    /// 사진을 고르는 화면이 바꾼다. 하단 탭과 되돌리기 알림이 고르는 동안 자리를 비킨다.
    @Entry var isSelectingPhotos: Binding<Bool> = .constant(false)
}
