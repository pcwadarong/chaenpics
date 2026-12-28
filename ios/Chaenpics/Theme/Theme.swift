import SwiftUI

/// `docs/DESIGN.md`의 토큰. 화면에서는 색, 선, 간격, 글꼴을 직접 적지 않고 여기 값만 쓴다.
enum Theme {
    enum Colors {
        static let ink = Color(hex: 0x1A1A1A)
        static let paper = Color(hex: 0xF5F5F3)
        static let white = Color(hex: 0xFFFFFF)
        static let pencil = Color(hex: 0x555555)
        static let line = Color(hex: 0xDCDCD8)
        /// 카드, 박스, 입력창의 연한 테두리. 진하기는 이 값 하나로 앱 전체가 바뀐다.
        static let softEdge = ink.opacity(0.14)
        /// 카드 안 줄 사이의 구분선. 카드 테두리(`softEdge`)보다 옅어 묶음의 끝과 안쪽 줄이 갈린다.
        static let divider = ink.opacity(0.09)
        /// 점선 "+ 추가"와 시트·알림 막대의 가로선. 점선의 점이 보일 만큼은 진해야 해서 `softEdge`보다 진하다.
        static let rule = ink.opacity(0.35)
        /// 메인 색. 민트라는 이름 대신 역할로 불러야 핑크나 레몬으로 바꿔도 이름이 맞는다.
        static let accent = Color(hex: 0x85CED1)
        /// 삭제에만 쓴다.
        static let red = Color(hex: 0xC93A15)
    }

    enum Shape {
        static let outline: CGFloat = 1.5
        static let divider: CGFloat = 1
        /// 연한 테두리(`Colors.softEdge`)의 두께.
        static let softEdge: CGFloat = 1
        /// 이름을 묻는 얼굴 칸에서 얼굴 자리를 감싸는 민트 테두리.
        static let faceOutline: CGFloat = 2
    }

    enum Spacing {
        static let photoGrid: CGFloat = 2
        static let screenMargin: CGFloat = 20
        static let minTouchTarget: CGFloat = 44
    }

    /// 번들 글꼴의 PostScript 이름. 파일 이름과 다르고, 틀리면 에러 없이 시스템 글꼴로 나온다.
    enum FontName {
        /// 배포 파일이 Bold를 굵기가 아니라 `NeujotB`라는 별도 글꼴의 Regular로 담고 있다.
        static let title = "NeujotB-Regular"
        static let meta = "Orbit-Regular"
    }

    /// 메타 글꼴(Orbit)의 크기. 가장 작은 글자는 애플 HIG의 Caption 2와 같은 11pt다.
    enum MetaSize: CGFloat {
        /// 사진 칸 배지, 지도 핀의 장 수, 줄 옆의 장 수.
        case small = 11
        case regular = 12
        case large = 13
        /// 날짜별 보기의 기간, 시트의 장 수와 롤 번호.
        case xLarge = 15
        /// 사진 정보의 찍은 날.
        case xxLarge = 18
    }

    enum Fonts {
        /// 본문 15pt. 시스템 스타일이라 기기의 글자 크기 설정을 따라간다.
        static let body = Font.subheadline
        /// 버튼과 작은 본문 13pt.
        static let label = Font.footnote
        /// 설명 글과 작은 버튼 13pt. 본문과 버튼은 13pt부터라 `label`과 크기가 같고, 쓰임만 나눠 둔다.
        static let caption = Font.footnote
        /// 시트 제목 20pt.
        static let sheetTitle = Font.title3.weight(.bold)
        /// 작은 카드의 제목 15pt. 카드 설명(13pt)과 2pt는 벌어져야 제목으로 읽힌다.
        static let cardTitle = Font.subheadline.weight(.bold)
        /// 사진 정보의 제목 17pt.
        static let infoTitle = Font.body.weight(.bold)
        /// 버튼 안의 별 16pt.
        static let symbol = Font.callout
        /// 중간 위젯의 폴더 이름 16pt.
        static let widgetTitle = Font.callout.weight(.bold)

        /// 날짜, 장 수, 용량, EXIF, 필름 정보.
        static func meta(_ size: MetaSize = .regular) -> Font {
            .custom(FontName.meta, size: size.rawValue, relativeTo: .caption)
        }

        /// 가장 작은 글자. 애플 HIG의 Caption 2와 같다.
        static let minimumSize: CGFloat = 11

        /// 사진 칸의 즐겨찾기 ★. 20pt 네모 안에 둔다.
        static let badgeSymbol: CGFloat = 12
    }

    enum TitleStyle {
        /// 탭 제목. 영문 소문자 한 단어.
        case tab

        var size: CGFloat {
            switch self {
            case .tab: 68
            }
        }

        /// 글자 크기에 대한 비율. 느좋체는 글자 폭과 사이가 원래 좁다.
        /// 영문을 -2%보다 더 좁히면 SwiftUI가 마지막 글자의 오른쪽 끝을 자르고,
        /// 한글은 글자 옆 여백이 거의 없어 조금만 좁혀도 같은 일이 생긴다.
        var tracking: CGFloat {
            switch self {
            case .tab: -0.01
            }
        }
    }
}

extension View {
    func titleStyle(_ style: Theme.TitleStyle) -> some View {
        modifier(TitleModifier(style: style))
    }
}

extension View {
    /// 자리가 모자라면 글자를 줄이되 `minimumSize` 아래로는 줄이지 않는다.
    /// `size`와 `style`은 이 글자의 기본 크기와 따라가는 시스템 스타일이다. 글자 크기 설정으로 커진 만큼은 줄일 수 있다.
    func shrinksToMinimum(from size: CGFloat, relativeTo style: Font.TextStyle) -> some View {
        modifier(ShrinkToMinimumModifier(size: size, style: style))
    }

    func shrinksToMinimum(from size: Theme.MetaSize) -> some View {
        shrinksToMinimum(from: size.rawValue, relativeTo: .caption)
    }

    /// 시스템 스타일 글자(`Theme.Fonts`의 body, label, caption 등).
    func shrinksToMinimum(from style: Font.TextStyle) -> some View {
        shrinksToMinimum(from: style.defaultSize, relativeTo: style)
    }

    /// 메타 글꼴을 버튼이나 다른 글자 옆에서 세로 가운데에 맞춘다.
    func centeredMetaFont(_ size: Theme.MetaSize = .regular) -> some View {
        modifier(CenteredMetaModifier(size: size))
    }
}

private extension Font.TextStyle {
    /// 기본 글자 크기 설정(Large)에서의 크기.
    var defaultSize: CGFloat {
        switch self {
        case .largeTitle: 34
        case .title: 28
        case .title2: 22
        case .title3: 20
        case .headline, .body: 17
        case .callout: 16
        case .subheadline: 15
        case .footnote: 13
        case .caption: 12
        case .caption2: 11
        @unknown default: 17
        }
    }
}

private struct ShrinkToMinimumModifier: ViewModifier {
    let size: CGFloat
    @ScaledMetric private var scale: CGFloat

    init(size: CGFloat, style: Font.TextStyle) {
        self.size = size
        _scale = ScaledMetric(wrappedValue: 1, relativeTo: style)
    }

    func body(content: Content) -> some View {
        content.minimumScaleFactor(min(1, Theme.Fonts.minimumSize / (size * scale)))
    }
}

private struct CenteredMetaModifier: ViewModifier {
    let size: Theme.MetaSize
    @ScaledMetric(relativeTo: .caption) private var scale = 1

    /// Orbit은 글자 위 여백이 아래보다 넓어, 한글의 가운데가 줄의 가운데보다 글자 크기의 11.5%만큼 낮다.
    private static let drop = 0.115

    func body(content: Content) -> some View {
        content
            .font(Theme.Fonts.meta(size))
            .offset(y: -size.rawValue * scale * Self.drop)
    }
}

private struct TitleModifier: ViewModifier {
    let style: Theme.TitleStyle
    /// 글꼴과 자간에 같은 배율을 곱해야 글자 크기 설정을 키워도 자간 비율이 그대로다.
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1

    func body(content: Content) -> some View {
        let size = style.size * scale

        content
            .font(.custom(Theme.FontName.title, fixedSize: size))
            .tracking(size * style.tracking)
            .foregroundStyle(Theme.Colors.ink)
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double(hex >> 16 & 0xFF) / 255,
            green: Double(hex >> 8 & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
