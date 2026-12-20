import SwiftUI

/// 시트의 틀. 제목, 닫기 버튼, 위 테두리를 두고 화면 양옆과 아래에 여백 없이 붙인다.
struct SheetScaffold<Content: View>: View {
    let title: String
    var isCloseDisabled = false
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(title)
                        .font(Theme.Fonts.sheetTitle)
                        .foregroundStyle(Theme.Colors.ink)
                        // 좁은 폰에서 글자를 가장 크게 해도 제목은 한 줄로 둔다.
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Text("×").accessibilityLabel("닫기")
                    }
                    .buttonStyle(OutlineButtonStyle(height: Theme.Spacing.minTouchTarget, typeface: .body(Theme.Fonts.sheetTitle)))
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
        .interactiveDismissDisabled(isCloseDisabled)
        .presentationBackground(Theme.Colors.paper)
    }
}
