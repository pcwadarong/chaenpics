import SwiftUI

/// 폴더 홈에서 들어간 화면의 틀. 위에 돌아가는 경로와 제목, 장 수를 둔다.
struct SubScreen<Content: View>: View {
    let title: String
    var meta: String?
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    Button {
                        dismiss()
                    } label: {
                        Text("folders /")
                            .font(Theme.Fonts.meta())
                            .foregroundStyle(Theme.Colors.ink)
                            .frame(minWidth: Theme.Spacing.minTouchTarget, minHeight: Theme.Spacing.minTouchTarget)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("폴더로 돌아가기")
                    Text(title)
                        .titleStyle(.screen)
                        .accessibilityAddTraits(.isHeader)
                    if let meta {
                        Text(meta)
                            .font(Theme.Fonts.meta())
                            .foregroundStyle(Theme.Colors.pencil)
                            .padding(.top, 6)
                    }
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

    var body: some View {
        SubScreen(title: title) {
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
