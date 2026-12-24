import SwiftUI

/// 들어간 화면을 어떻게 빠져나가는지. 밀어 넣은 화면은 시스템 뒤로 버튼, 덮어 연 화면은 오른쪽 위 닫기다.
enum ScreenExit {
    case back, close
}

/// 탭의 첫 화면에서 들어간 화면의 틀. 머리는 iOS 내비게이션 막대 한 줄이다. 가운데 제목, 오른쪽 아이콘 버튼(`actions`),
/// 왼쪽에는 시스템 뒤로 버튼이 놓인다. 장 수(`meta`)는 막대 아래 내용 맨 위에 둔다.
struct SubScreen<Actions: View, Content: View>: View {
    let title: String
    var exit = ScreenExit.back
    var meta: String?
    /// 장 수 옆에 붙는 상태. "기기에 보관 ON"
    var metaBadge: String?
    /// 막대 오른쪽에 놓을 버튼. `HeaderIcon`을 라벨로 쓴다.
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // 덮어 연 화면은 밀어 넣은 스택이 없어 막대를 그릴 곳을 만든다.
        if exit == .close {
            NavigationStack { screen }
        } else {
            screen
        }
    }

    private var screen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let meta {
                    metaRow(meta)
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                }
                content
                    .padding(.top, meta == nil ? 4 : 14)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .background(Theme.Colors.paper)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                // 막대의 버튼은 앱의 tint(mint)로 칠해진다. mint는 선택과 주요 버튼에만 쓰므로 ink로 둔다.
                Group {
                    actions
                    if exit == .close {
                        Button { dismiss() } label: { HeaderIcon("닫기", systemImage: "xmark") }
                    }
                }
                .tint(Theme.Colors.ink)
            }
        }
    }

    private func metaRow(_ meta: String) -> some View {
        AdaptiveStack(spacing: 10) {
            Text(meta)
                .centeredMetaFont()
                .foregroundStyle(Theme.Colors.pencil)
            if let metaBadge {
                Text(metaBadge)
                    .centeredMetaFont(.small)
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
    init(title: String, exit: ScreenExit = .back, meta: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, exit: exit, meta: meta, actions: { EmptyView() }, content: content)
    }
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
