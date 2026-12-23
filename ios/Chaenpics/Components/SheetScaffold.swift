import SwiftUI

/// 시트의 틀. 제목, 닫기 버튼, 위 테두리를 두고 화면 양옆과 아래에 여백 없이 붙인다.
struct SheetScaffold<Content: View>: View {
    let title: String
    /// 제목 아래 한 줄로 붙는 작은 글.
    var subtitle: String?
    var isCloseDisabled = false
    /// 쓰던 글이 있어 바로 닫으면 안 될 때 정한다. 쓸어내려 닫지 못하고, 닫기 버튼은 시트를 닫는 대신 이것을 부른다.
    var askBeforeClosing: (() -> Void)?
    /// 시트 안에서 넘어온 단계면 앞 단계로 돌아가는 길. 제목 위에 뒤로 버튼을 두고, ×는 그대로 시트 전체를 닫는다.
    var back: BackButton.Stop?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let back {
                    BackButton(destination: back.name, accessibilityLabel: "\(back.name)로 돌아가기", action: back.action)
                        .disabled(isCloseDisabled)
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(Theme.Fonts.sheetTitle)
                            .foregroundStyle(Theme.Colors.ink)
                            // 좁은 폰에서 글자를 가장 크게 해도 제목은 한 줄로 둔다.
                            .minimumScaleFactor(0.7)
                            .accessibilityAddTraits(.isHeader)
                        if let subtitle {
                            Text(subtitle)
                                .font(Theme.Fonts.meta())
                                .foregroundStyle(Theme.Colors.pencil)
                        }
                    }
                    .lineLimit(1)
                    Spacer()
                    CloseButton(action: askBeforeClosing)
                        .disabled(isCloseDisabled)
                }
                content
            }
            .padding(.horizontal, Theme.Spacing.screenMargin)
            .padding(.vertical, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .overlay(alignment: .top) {
            Theme.Colors.ink.frame(height: Theme.Shape.outline)
        }
        // 이보다 낮은 시트는 iOS 26이 화면 가장자리에서 띄워 그린다.
        .presentationDetents([.large])
        .presentationCornerRadius(Theme.Shape.cornerRadius)
        .interactiveDismissDisabled(isCloseDisabled || askBeforeClosing != nil)
        .presentationBackground(Theme.Colors.paper)
    }
}
