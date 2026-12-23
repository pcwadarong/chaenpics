import SwiftUI

/// 들어간 화면을 어떻게 빠져나가는지. 밀어 넣은 화면은 왼쪽 위 뒤로, 덮어 연 화면은 오른쪽 위 닫기다.
enum ScreenExit {
    case back, close
}

/// 탭의 첫 화면에서 들어간 화면의 틀. 위에 뒤로 버튼(덮어 열면 닫기 버튼)과 제목, 장 수를 둔다.
struct SubScreen<Actions: View, Content: View>: View {
    let title: String
    var tab = AppTab.folders
    /// 폴더 홈과 이 화면 사이의 폴더 이름. 뒤로 버튼은 맨 끝 폴더로 가고, 길게 누르면 더 앞으로 바로 간다.
    var parents: [String] = []
    var exit = ScreenExit.back
    var meta: String?
    /// 장 수 옆에 붙는 상태. "기기에 보관 ON"
    var metaBadge: String?
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    @Environment(\.returnToDepth) private var returnToDepth

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        if exit == .back { backButton }
                        Spacer(minLength: 0)
                        actions
                        if exit == .close { CloseButton() }
                    }
                    Text(title)
                        .titleStyle(.screen)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 5)
                    if let meta { metaRow(meta) }
                }
                .padding(.horizontal, Theme.Spacing.screenMargin)
                content
                    .padding(.top, 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .screenBackground()
    }

    /// 예전에는 "folders / 여행 / "처럼 지나온 경로를 글자로만 적었는데, 버튼으로 보이지 않아 뒤로 버튼 하나로 바꿨다.
    /// 깊이 들어간 폴더에서 한 번에 돌아가는 길은 iOS의 뒤로 버튼처럼 길게 눌러 고르게 남긴다.
    private var backButton: some View {
        let names = [tab.label] + parents
        return BackButton(
            destination: names[names.count - 1],
            accessibilityLabel: backLabel(depth: names.count - 1),
            earlier: names.enumerated().dropLast().reversed().map { depth, name in
                BackButton.Stop(name: name) { returnToDepth(depth) }
            }
        )
    }

    private func backLabel(depth: Int) -> String {
        depth == 0 ? "\(tab.label)로 돌아가기" : "\(parents[depth - 1]) 폴더로 돌아가기"
    }

    private func metaRow(_ meta: String) -> some View {
        AdaptiveStack(spacing: 10) {
            Text(meta)
                .centeredMetaFont()
                .foregroundStyle(Theme.Colors.pencil)
            if let metaBadge {
                Text(metaBadge)
                    .centeredMetaFont(11)
                    .foregroundStyle(Theme.Colors.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.Colors.ink)
            }
        }
        .padding(.top, 6)
    }
}

extension SubScreen where Actions == EmptyView {
    init(title: String, parents: [String] = [], meta: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, parents: parents, meta: meta, actions: { EmptyView() }, content: content)
    }
}

extension EnvironmentValues {
    /// 들어온 화면을 이만큼만 남기고 돌아간다. 0이면 탭의 첫 화면이다. 뒤로 버튼을 길게 눌러 고를 때 쓴다.
    /// 몇 번 뒤로 갈지가 아니라 남길 수로 정해, 잇달아 눌러도 더 돌아가지 않는다.
    @Entry var returnToDepth: (Int) -> Void = { _ in }
}

extension View {
    /// 종이 바탕. 내비게이션 막대를 숨긴 화면에서 스크롤한 내용이 시계와 겹치지 않게 상태 막대도 덮는다.
    func screenBackground() -> some View {
        background(Theme.Colors.paper)
            .overlay(alignment: .top) {
                Color.clear
                    .frame(height: 0)
                    .background(Theme.Colors.paper, ignoresSafeAreaEdges: .top)
            }
    }
}

struct MessageText: View {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var body: some View {
        Text(message)
            .font(Theme.Fonts.body)
            .foregroundStyle(Theme.Colors.pencil)
            .padding(.horizontal, Theme.Spacing.screenMargin)
    }
}
