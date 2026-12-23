import Foundation

/// 설정 탭에서 고르는 비슷한 사진의 기준. 이 폰에만 둔다(계산하는 폰의 값이라 서버에 보낼 이유가 없다).
enum SimilarSettings {
    enum Level: String, CaseIterable, Sendable {
        /// 거의 같은 사진만 묶는다.
        case strict
        case normal
        /// 구도가 조금 달라도 묶는다.
        case loose

        var title: String {
            switch self {
            case .strict: "엄격하게"
            case .normal: "보통"
            case .loose: "느슨하게"
            }
        }

        /// 특징값 거리(`FeaturePrintAnalyzer.distance`)의 기준값.
        /// 임시 값이다. 맥의 Vision(개정 2)으로 합성 그림 12장을 재 보니 조금 옮기거나 밝기를 바꾼 그림은 0.03~0.28(가운데 0.10),
        /// 다른 그림끼리는 0.40부터였다. 그 사이에 세 값을 두었다. 실제 사진으로 재는 기준값 실험실(#17 T1)에서 다시 정한다.
        var threshold: Double {
            switch self {
            case .strict: 0.2
            case .normal: 0.3
            case .loose: 0.38
            }
        }
    }

    /// `@AppStorage`도 같은 키를 쓴다.
    static let levelKey = "similar.level"
    static let levelDefault = Level.normal

    static func level(in defaults: UserDefaults = .standard) -> Level {
        defaults.string(forKey: levelKey).flatMap(Level.init(rawValue:)) ?? levelDefault
    }

    static func rule(in defaults: UserDefaults = .standard) -> SimilarRule {
        SimilarRule(threshold: level(in: defaults).threshold)
    }
}
