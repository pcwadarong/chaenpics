import SwiftUI

enum AppTab: CaseIterable {
    case folders, days, cleanup, people, settings

    var label: String {
        switch self {
        case .folders: "폴더"
        case .days: "날짜별"
        case .cleanup: "정리"
        case .people: "인물"
        case .settings: "설정"
        }
    }

    /// 탭 막대의 SF Symbol. 고른 탭은 같은 이름의 채운 모양(`.fill`)으로 바뀐다. 정리의 반짝이와 날짜별의 달력은 채운 모양이 따로 없어 그대로다.
    var icon: String {
        switch self {
        case .folders: "folder"
        case .days: "calendar"
        case .cleanup: "sparkles.2"
        case .people: "person.2"
        case .settings: "gearshape"
        }
    }

    var title: String {
        switch self {
        case .folders: "folders"
        case .days: "days"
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
    /// 어느 탭에서든 실제로 고른 사진이나 정리 항목이 있는지. 위젯으로 사진을 열 때만 본다(`PhotoLinkOpener`).
    @State private var hasPickedPhotos = false
    /// 한 탭에서 저장한 것이 다른 탭에도 바로 보이게 탭이 같이 쓴다.
    @State private var editor: PhotoEditor
    /// 인물 탭과, 다른 탭에서 연 사진 화면과 연결 보기가 같이 쓰는 인물 값. 하나라 어느 탭에서 이름을 붙이거나 숨겨도 다른 탭에 바로 보이고,
    /// 이름 붙이기에 딸린 "아니에요" 기록(`declinedByChange`)이 어느 탭의 알림으로 되돌려도 함께 거둬진다.
    /// 만들기만 하고 읽지 않는다. 인물 탭을 열거나 사진 정보에서 얼굴을 누를 때 처음 읽어서, 앱을 켤 때 얼굴 벡터를 읽지 않는다.
    /// 로그아웃하면 이 화면과 함께 버려진다.
    @State private var people: PeopleModel
    /// 서버 저장소일 때만 있다. 서버에 닿지 못함, 보내지 못한 변경, 새로 읽어야 함을 탭 막대 위에 알린다.
    @State private var server: ServerStatusModel?
    /// 위젯을 누르면 받는 사진 주소. 앱이 꺼져 있다가 열려도, 이미 열려 있어도 여기로 온다.
    @State private var photoLinks: PhotoLinkOpener
    /// 탭 막대와 그 위 알림을 합친 높이. 안전 영역 안쪽만 잰다. 막대가 홈 표시줄 영역에 걸친 만큼은 빠진다.
    @State private var bottomBarHeight: CGFloat = 0
    /// 홈 표시줄 영역 높이. 떠 있는 탭 막대를 얼마나 띄울지 정한다.
    @State private var homeIndicator: CGFloat = 0
    /// 맨 아래 알림이 떠 있는 탭.
    @State private var tabsWithNotice: Set<AppTab> = []
    /// 떠 있는 사진 화면마다 아래 막대까지의 안전 영역 아래 여백. 비어 있지 않으면 사진 앱처럼 탭 막대를 숨긴다.
    /// 화면이 나타나고 사라지는 순서가 엇갈려도 맞게 화면마다 따로 센다.
    @State private var photoScreens: [UUID: CGFloat] = [:]
    /// "새 사진으로 저장"을 올리고 결과를 알린다. 올릴 곳이 없는 빌드에서는 nil이다.
    @State private var copies: EditCopies?
    /// 내보내기 시트에서 사진을 복사했다는 잠깐 알림. 다시 복사하면 새 값이라 처음부터 센다.
    @State private var photoCopied: UUID?
    /// 다른 탭에서 "날짜별에서 보기"를 누른 사진. 날짜별 탭이 그날로 가서 보여 준다. 탭을 옮겨도 다른 탭의 화면은 그대로 남는다.
    @State private var daysReveal: DaysReveal?
    @Environment(\.sessionEnding) private var sessionEnding
    /// 위젯을 누른 주소를 앱이 받아 둔 곳(`ChaenpicsApp`). 이 화면만 띄운 시험에는 없다.
    @Environment(PhotoLinkInbox.self) private var linkInbox: PhotoLinkInbox?

    init(repository: any PhotoRepository) {
        self.repository = repository
        let editor = PhotoEditor(repository: repository)
        _editor = State(initialValue: editor)
        _people = State(initialValue: PeopleModel(repository: repository, editor: editor))
        let server = (repository as? any ServerConnection).map { ServerStatusModel(connection: $0) }
        _server = State(initialValue: server)
        // 새 사진이 기록되면 목록을 다시 받아 떠 있는 화면이 모두 다시 읽게 한다.
        _copies = State(initialValue: EditCopies.live(repository: repository) {
            Task {
                _ = try? await (repository as? HTTPPhotoRepository)?.library.refresh()
                server?.didResend()
            }
        })
        _photoLinks = State(initialValue: PhotoLinkOpener(repository: repository))
    }

    var body: some View {
        // 기본 탭 막대는 숨기고 떠 있는 AppTabBar를 쓴다. iOS 26의 기본 막대도 유리 알약이지만 그 높이는 안전 영역으로 들어가
        // 위의 알림, 고르는 중 막대, 스크롤 끝 여백을 잰 높이(`tabBarHeight`)로 맞추는 이 구조와 맞지 않고, 17~25에서는 화면 아래에 붙는다.
        // TabView 자체는 남겨야 탭을 오가도 각 탭의 스크롤과 화면 이동 상태가 유지된다.
        VStack(spacing: 0) {
            TabView(selection: $selection) {
                ForEach(AppTab.allCases, id: \.self) { tab in
                    screen(for: tab)
                        // 화면은 탭 막대 뒤까지 그려져 비쳐 보이고, 스크롤 끝의 마지막 칸은 탭 막대 위에서 멈춘다.
                        // 안전 영역(safeAreaPadding, safeAreaInset)으로 주면 탭 안의 NavigationStack 너머 스크롤에
                        // 여백이 전달되지 않아 스크롤이 멈추고 마지막 칸이 잘린다. 화면 아래 알림은 `clearsTabBar`가 올리고,
                        // 그동안은 화면이 탭 막대 위에서 끝나 끝 여백을 뺀다.
                        .contentMargins(.bottom, tabsWithNotice.contains(tab) ? 0 : bottomBarHeight, for: .scrollContent)
                        .environment(\.tabBarHeight, bottomBarHeight)
                        .environment(\.showInDays, showInDays(from: tab))
                        .environment(\.peopleModel, people)
                        .environment(\.noticeBottomInset, bottomBarHeight + photoBarLift)
                        .onPreferenceChange(TabBarClearanceKey.self) { isShowing in
                            if isShowing { tabsWithNotice.insert(tab) } else { tabsWithNotice.remove(tab) }
                        }
                        .toolbar(.hidden, for: .tabBar)
                        .tag(tab)
                }
            }
            .overlay(alignment: .bottom) {
                // 고르는 동안에는 이 자리에 고른 장 수와 할 일이 놓인다.
                VStack(spacing: 0) {
                    if !isSelectingPhotos {
                        photoLinkNotice
                        photoCopiedNotice
                        if let copies { EditCopyNotices(copies: copies) }
                        if let server { ServerNotices(model: server) }
                        if photoScreens.isEmpty { AppTabBar(selection: $selection, homeIndicator: homeIndicator) }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                // 사진 화면의 아래 막대를 가리지 않게 그 위에 띄운다. 잰 높이에는 넣지 않아 화면의 끝 여백이 두 번 생기지 않는다.
                .padding(.bottom, photoBarLift)
            }
            // 위젯으로 연 사진의 알림은 고르는 중에도 보인다. 탭 막대 자리에 얹으면 화면의 선택 바를 가려 아래에 쌓는다.
            if isSelectingPhotos {
                photoLinkNotice
                photoCopiedNotice
            }
        }
        // 앱이 꺼져 있었거나 로그인 화면에서 누른 주소는 이 화면이 생기기 전에 와서 처음에도 본다.
        .onChange(of: linkInbox?.received, initial: true) {
            if let url = linkInbox?.take() { photoLinks.open(url) }
        }
        .onChange(of: hasPickedPhotos, initial: true) { photoLinks.hasPickedPhotos = hasPickedPhotos }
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
            guard photoLinks.notice != nil, (try? await Task.sleep(for: NoticeLifetime.success)) != nil else { return }
            photoLinks.closeNotice()
        }
        .environment(\.serverReloads, server?.reloads ?? 0)
        .syncsLibrary(server)
        .environment(\.isSelectingPhotos, $isSelectingPhotos)
        .environment(\.hasPickedPhotos, $hasPickedPhotos)
        .environment(copies)
        .environment(\.photoScreenPresence) { id, bottomInset in photoScreens[id] = bottomInset }
        .exportsPhotos(from: repository) { photoCopied = UUID() }
        .background(Theme.Colors.paper)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { homeIndicator = $0 }
        // 키보드가 올라올 때 탭 막대가 그 위로 따라 올라오지 않게 한다.
        .ignoresSafeArea(.keyboard)
        // 로그아웃하거나 로그인이 끊기면 이 화면과 편집기를 버린다. 뒤에서 보내던 줄이 옛 편집기로 이어 보내지 않게 멈추고,
        // 받아 둔 목록을 메모리에서 버린다. 다시 로그인하면 새 화면과 편집기가 처음부터 읽는다.
        .onAppear {
            sessionEnding?.onEnd(of: editor) { [editor, server] in
                editor.batchSender.stop()
                if let server { Task { await server.connection.endSession() } }
            }
        }
    }

    /// 날짜별 탭 안에서는 버튼을 두지 않는다. 이미 그 탭이다.
    private func showInDays(from tab: AppTab) -> ((Photo.ID) -> Void)? {
        guard tab != .days else { return nil }
        return { photoId in
            daysReveal = DaysReveal(photoId: photoId)
            selection = .days
        }
    }

    /// 사진 화면이 떠 있으면 그 아래 막대의 높이. 탭 막대 묶음과 떠 있는 알림을 그 위에 놓는다.
    private var photoBarLift: CGFloat { max((photoScreens.values.max() ?? 0) - homeIndicator, 0) }

    @ViewBuilder
    private var photoLinkNotice: some View {
        if let notice = photoLinks.notice, !notice.showsOverSheets {
            SaveNotice(message: notice.message, buttonTitle: "확인") { photoLinks.closeNotice() }
        }
    }

    @ViewBuilder
    private var photoCopiedNotice: some View {
        if let id = photoCopied {
            let close = { if photoCopied == id { photoCopied = nil } }
            TimedNotice(id: id, message: ExportText.copied, buttonTitle: "확인", action: close, dismiss: close)
        }
    }

    @ViewBuilder
    private func screen(for tab: AppTab) -> some View {
        switch tab {
        case .folders: FolderHomeScreen(repository: repository, editor: editor, photoLinks: photoLinks)
        // 탭을 처음 열 때 화면이 나타나며 읽는다(`LoadableView`). 앱을 열 때 폴더 탭과 같이 읽지 않는다.
        case .days: DaysTab(repository: repository, editor: editor, reveal: daysReveal)
        case .people: PeopleScreen(repository: repository, editor: editor, model: people)
        case .cleanup: CleanupScreen(repository: repository, editor: editor)
        case .settings: SettingsScreen(notifier: .live, homes: .live)
        }
    }
}

extension EnvironmentValues {
    /// 사진을 고르는 화면이 바꾼다. 하단 탭과 되돌리기 알림이 고르는 동안 자리를 비킨다.
    @Entry var isSelectingPhotos: Binding<Bool> = .constant(false)
    /// 고르는 화면이 실제로 고른 것이 생기고 없어질 때 바꾼다. 하단 탭과 상관없고 위젯으로 사진을 열지 막을 때만 쓴다.
    @Entry var hasPickedPhotos: Binding<Bool> = .constant(false)
    /// 사진 화면이 나타나면 아래 막대까지의 안전 영역 아래 여백을, 사라지면 nil을 알린다. 그동안 탭 막대를 숨긴다.
    @Entry var photoScreenPresence: (UUID, CGFloat?) -> Void = { _, _ in }
}
