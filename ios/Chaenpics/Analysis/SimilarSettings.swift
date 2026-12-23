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
        /// 실제 사진 30쌍(기준값 실험실, #17 T1)으로 확인했다. 0.15~0.50 칸에서 답한 쌍이 모두 "같다"였고, 0.50 아래에서 잘못 묶인 쌍은 없었다.
        /// 세 값 모두 그 안이라 그대로 둔다. "다르다"를 한 번도 못 봐서 어디까지 올려도 되는지 경계는 아직 모른다.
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
