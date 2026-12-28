import SwiftUI

/// 들어간 화면을 어떻게 빠져나가는지. 밀어 넣은 화면은 시스템 뒤로 버튼, 덮어 연 화면은 오른쪽 위 닫기다.
enum ScreenExit {
    case back, close
}

/// 제목을 어디에 두는지. 큰 제목은 내용 맨 위 왼쪽에 두고, 스크롤해서 가려지면 막대 가운데에 작게 나온다(사진 앱 보관함).
enum SubScreenTitle {
    case inline, large
}

/// 탭의 첫 화면에서 들어간 화면의 틀. 머리는 iOS 내비게이션 막대 한 줄이다. 가운데 제목, 오른쪽 아이콘 버튼(`actions`),
/// 왼쪽에는 시스템 뒤로 버튼이 놓인다. 장 수(`meta`)는 막대 아래 내용 맨 위에 두고, 큰 제목이면 제목 옆에 붙인다.
struct SubScreen<Actions: View, Content: View>: View {
    let title: String
    var exit = ScreenExit.back
    var meta: String?
    var titleStyle = SubScreenTitle.inline
    /// 막대 오른쪽에 놓을 버튼. `HeaderIcon`을 라벨로 쓴다.
    @ViewBuilder let actions: Actions
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    /// 큰 제목이 스크롤해서 가려졌는지. 가려졌을 때만 막대에 제목을 보인다.
    @State private var isLargeTitleHidden = false
    @State private var largeTitleHeight: CGFloat = 0

    var body: some View {
        // 덮어 연 화면은 밀어 넣은 스택이 없어 막대를 그릴 곳을 만든다.
        if exit == .close {
            NavigationStack { screen.screenTint() }
                .barTint()
        } else {
            screen
        }
    }

    private var screen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                switch titleStyle {
                case .large:
                    largeTitle
                        .padding(.horizontal, Theme.Spacing.screenMargin)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { largeTitleHeight = $0 }
                    content
                        .padding(.top, 10)
                case .inline:
                    if let meta {
                        metaRow(meta)
                            .padding(.horizontal, Theme.Spacing.screenMargin)
                    }
                    content
                        .padding(.top, meta == nil ? 4 : 14)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.Spacing.screenMargin)
        }
        .refreshesLibrary()
        .background(Theme.Colors.paper)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .modifier(LargeTitleScroll(isEnabled: titleStyle == .large, titleHeight: largeTitleHeight, isHidden: $isLargeTitleHidden))
        .toolbar {
            if titleStyle == .large {
                // 제목은 뒤로 버튼과 길게 눌러 고르는 목록에 쓰이도록 남기고, 막대에는 큰 제목이 가려졌을 때만 보인다.
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.Colors.ink)
                        .lineLimit(1)
                        .opacity(isLargeTitleHidden ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: isLargeTitleHidden)
                        .accessibilityHidden(!isLargeTitleHidden)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Group {
                    actions
                    if exit == .close {
                        Button { dismiss() } label: { CloseIcon() }
                    }
                }
                .barTint()
            }
        }
    }

    private func metaRow(_ meta: String) -> some View {
        Text(meta)
            .centeredMetaFont()
            .foregroundStyle(Theme.Colors.pencil)
            .padding(.top, 6)
    }

    /// 제목과 장 수를 한 줄에 둔다. 제목이 길면 제목이 줄고 장 수는 그대로 보인다.
    private var largeTitle: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.Colors.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
            if let meta {
                Text(meta)
                    .font(Theme.Fonts.meta(.small))
                    .foregroundStyle(Theme.Colors.pencil)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }
}

/// 큰 제목이 막대 밑으로 다 들어갔는지 본다. iOS 17은 스크롤 자리를 읽을 수 없어 막대 제목을 늘 숨긴다.
private struct LargeTitleScroll: ViewModifier {
    let isEnabled: Bool
    let titleHeight: CGFloat
    @Binding var isHidden: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *), isEnabled {
            content.onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > titleHeight
            } action: { _, hidden in
                isHidden = hidden
            }
        } else {
            content
        }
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
