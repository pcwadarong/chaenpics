import SwiftUI

/// 시트의 틀. 제목과 닫기 버튼을 두고, 모양(손잡이, 모서리, 높이 단계, 쓸어 닫기)은 iOS 시트를 그대로 쓴다.
struct SheetScaffold<Content: View>: View {
    /// 처음 열리는 높이. 반 높이 시트도 끌어 올리거나 내용을 위로 밀면 전체 높이가 된다.
    enum Height {
        case half, full
        /// 내용만큼. 내용이 짧은 첫 단계에 쓴다. 다음 단계가 `full`이면 같은 시트가 그 높이로 커진다.
        case fit

        func detents(fitting content: CGFloat) -> Set<PresentationDetent> {
            switch self {
            case .half: [.medium, .large]
            case .full: [.large]
            case .fit: [.height(content)]
            }
        }

        func initial(fitting content: CGFloat) -> PresentationDetent {
            switch self {
            case .half: .medium
            case .full: .large
            case .fit: .height(content)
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

    /// 내용 위의 손잡이 자리. 이만큼 더해야 내용만큼인 시트에서 아래가 잘리지 않는다.
    private static var fitAllowance: CGFloat { 12 }

    @State private var detent: PresentationDetent?
    /// 내용의 높이(`fit`). 재기 전에는 시트가 너무 작게 열리지 않을 만큼 둔다.
    @State private var contentHeight: CGFloat = 280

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
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 + Self.fitAllowance }
        }
        .scrollBounceBehavior(.basedOnSize)
        // 반 높이는 iOS 26에서 화면 가장자리에서 떠 있는 시트가 된다. 소유자가 이 모양을 골랐다.
        .presentationDetents(
            height.detents(fitting: contentHeight),
            // 내용만큼인 시트는 높이가 한 단계라 고른 단계를 들고 있지 않는다. 내용이 바뀌면 그 높이를 따른다.
            selection: Binding { height == .fit ? height.initial(fitting: contentHeight) : detent ?? height.initial(fitting: contentHeight) } set: { detent = $0 }
        )
        .presentationDragIndicator(.visible)
        // 쓸어 내리기는 닫기 버튼과 같은 때 막는다. 저장 중이면 닫지 못하고, 쓰던 글이 있으면 닫기 버튼으로 물어본다.
        .interactiveDismissDisabled(isCloseDisabled || askBeforeClosing != nil)
        // 시트 안의 흰 박스와 아래 막대가 paper 위에 놓이게 그려져 있어 시스템 바탕(iOS 26의 유리) 대신 paper를 쓴다.
        .presentationBackground(Theme.Colors.paper)
    }
}
