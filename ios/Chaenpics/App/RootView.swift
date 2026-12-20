import SwiftUI

enum AppTab: CaseIterable {
    case folders, cleanup, people

    var label: String {
        switch self {
        case .folders: "폴더"
        case .cleanup: "정리"
        case .people: "인물"
        }
    }

    var title: String {
        switch self {
        case .folders: "folders"
        case .cleanup: "cleanup"
        case .people: "people"
        }
    }
}

struct RootView: View {
    let repository: any PhotoRepository
    @State private var selection = AppTab.folders
    @State private var isSelectingPhotos = false
    /// 한 탭에서 저장한 것이 다른 탭에도 바로 보이게 탭이 같이 쓴다.
    @State private var editor: PhotoEditor

    init(repository: any PhotoRepository) {
        self.repository = repository
        _editor = State(initialValue: PhotoEditor(repository: repository))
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
            // 고르는 동안에는 이 자리에 고른 장 수와 할 일이 놓인다.
            if !isSelectingPhotos { AppTabBar(selection: $selection) }
        }
        .environment(\.isSelectingPhotos, $isSelectingPhotos)
        .background(Theme.Colors.paper)
        // 키보드가 올라올 때 탭 막대가 그 위로 따라 올라오지 않게 한다.
        .ignoresSafeArea(.keyboard)
    }

    @ViewBuilder
    private func screen(for tab: AppTab) -> some View {
        switch tab {
        case .folders: FolderHomeScreen(repository: repository, editor: editor)
        case .people: PeopleScreen(repository: repository, editor: editor)
        case .cleanup: EmptyTabScreen(tab: tab)
        }
    }
}

extension EnvironmentValues {
    /// 사진을 고르는 화면이 바꾼다. 하단 탭과 되돌리기 알림이 고르는 동안 자리를 비킨다.
    @Entry var isSelectingPhotos: Binding<Bool> = .constant(false)
}

private struct EmptyTabScreen: View {
    let tab: AppTab

    var body: some View {
        TabHeader(tab: tab)
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Theme.Colors.paper)
    }
}
