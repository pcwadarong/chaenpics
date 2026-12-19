import SwiftUI

/// `docs/DESIGN.md`의 토큰. 화면에서는 색, 선, 간격, 글꼴을 직접 적지 않고 여기 값만 쓴다.
enum Theme {
    enum Colors {
        static let ink = Color(hex: 0x1A1A1A)
        static let paper = Color(hex: 0xF5F5F3)
        static let white = Color(hex: 0xFFFFFF)
        static let pencil = Color(hex: 0x555555)
        static let line = Color(hex: 0xDCDCD8)
        /// 메인 색. 민트라는 이름 대신 역할로 불러야 핑크나 레몬으로 바꿔도 이름이 맞는다.
        static let accent = Color(hex: 0x85CED1)
        /// 삭제에만 쓴다.
        static let red = Color(hex: 0xC93A15)
        static let dim = ink.opacity(0.55)
    }

    enum Shape {
        static let cornerRadius: CGFloat = 0
        static let outline: CGFloat = 1.5
        static let divider: CGFloat = 1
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

    enum Fonts {
        /// 본문 15pt. 시스템 스타일이라 기기의 글자 크기 설정을 따라간다.
        static let body = Font.subheadline
        /// 버튼과 작은 본문 13pt.
        static let label = Font.footnote
        /// 시트 제목 20pt.
        static let sheetTitle = Font.title3.bold()

        /// 날짜, 장 수, 용량, EXIF, 필름 정보. 10~13pt 안에서 쓴다.
        static func meta(_ size: CGFloat = 12) -> Font {
            .custom(FontName.meta, size: size, relativeTo: .caption)
        }
    }

    enum TitleStyle {
        /// 탭 제목. 영문 소문자 한 단어.
        case tab
        /// 화면과 폴더 제목. 한글.
        case screen

        var size: CGFloat {
            switch self {
            case .tab: 68
            case .screen: 32
            }
        }

        /// 글자 크기에 대한 비율. 느좋체는 글자 폭과 사이가 원래 좁다.
        /// 영문을 -2%보다 더 좁히면 SwiftUI가 마지막 글자의 오른쪽 끝을 자르고,
        /// 한글은 글자 옆 여백이 거의 없어 조금만 좁혀도 같은 일이 생긴다.
        var tracking: CGFloat {
            switch self {
            case .tab: -0.01
            case .screen: 0
            }
        }
    }
}

extension View {
    func titleStyle(_ style: Theme.TitleStyle) -> some View {
        modifier(TitleModifier(style: style))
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
