import SwiftUI

/// 시트의 틀. 제목과 닫기 버튼을 두고, 모양(손잡이, 모서리, 높이 단계, 쓸어 닫기)은 iOS 시트를 그대로 쓴다.
struct SheetScaffold<Content: View>: View {
    /// 처음 열리는 높이. 반 높이 시트도 끌어 올리거나 내용을 위로 밀면 전체 높이가 된다.
    enum Height {
        case half, full

        var detents: Set<PresentationDetent> {
            switch self {
            case .half: [.medium, .large]
            case .full: [.large]
            }
        }

        var initial: PresentationDetent {
            switch self {
            case .half: .medium
            case .full: .large
            }
        }
    }

    let title: String
    /// 제목 아래 한 줄로 붙는 작은 글.
    var subtitle: String?
    var isCloseDisabled = false
    /// 쓰던 글이 있어 바로 닫으면 안 될 때 정한다. 쓸어내려 닫지 못하고, 닫기 버튼은 시트를 닫는 대신 이것을 부른다.
    var askBeforeClosing: (() -> Void)?
    /// 시트 안에서 넘어온 단계면 앞 단계로 돌아가는 길. 제목 위에 뒤로 버튼을 두고, ×는 그대로 시트 전체를 닫는다.
    var back: BackButton.Stop?
    var height = Height.full
    @ViewBuilder let content: Content

    @State private var detent: PresentationDetent?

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
        // 반 높이는 iOS 26에서 화면 가장자리에서 떠 있는 시트가 된다. 소유자가 이 모양을 골랐다.
        .presentationDetents(height.detents, selection: Binding { detent ?? height.initial } set: { detent = $0 })
        .presentationDragIndicator(.visible)
        // 쓸어 내리기는 닫기 버튼과 같은 때 막는다. 저장 중이면 닫지 못하고, 쓰던 글이 있으면 닫기 버튼으로 물어본다.
        .interactiveDismissDisabled(isCloseDisabled || askBeforeClosing != nil)
        // 시트 안의 흰 박스와 아래 막대가 paper 위에 놓이게 그려져 있어 시스템 바탕(iOS 26의 유리) 대신 paper를 쓴다.
        .presentationBackground(Theme.Colors.paper)
    }
}
