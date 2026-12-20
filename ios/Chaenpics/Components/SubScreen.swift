import SwiftUI

/// 탭의 첫 화면에서 들어간 화면의 틀. 위에 돌아가는 경로와 제목, 장 수를 둔다.
struct SubScreen<Actions: View, Content: View>: View {
    let title: String
    var tab = AppTab.folders
    /// 폴더 홈과 이 화면 사이의 폴더 이름. 누르면 그 폴더로 돌아간다.
    var parents: [String] = []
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
                        ViewThatFits(in: .horizontal) {
                            breadcrumbs
                            // 깊이 들어가 한 줄에 다 안 들어가면 가까운 폴더부터 보여주고 밀어서 나머지를 본다.
                            ScrollView(.horizontal) { breadcrumbs }
                                .defaultScrollAnchor(.trailing)
                                .scrollIndicators(.hidden)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        actions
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

    private var breadcrumbs: some View {
        HStack(spacing: 0) {
            ForEach(Array(([tab.title] + parents).enumerated()), id: \.offset) { depth, name in
                Button {
                    returnToDepth(depth)
                } label: {
                    Text("\(name) / ")
                        .centeredMetaFont()
                        .foregroundStyle(Theme.Colors.ink)
                        .lineLimit(1)
                        .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget, alignment: .leading)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(depth == 0 ? "\(tab.label)로 돌아가기" : "\(name) 폴더로 돌아가기")
            }
        }
        .fixedSize()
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
    /// 들어온 화면을 이만큼만 남기고 돌아간다. 0이면 탭의 첫 화면이다.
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

/// 아직 만들지 않은 화면.
struct UpcomingScreen: View {
    let title: String
    var parents: [String] = []

    var body: some View {
        SubScreen(title: title, parents: parents) {
            MessageText("아직 준비 중인 화면이에요")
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
