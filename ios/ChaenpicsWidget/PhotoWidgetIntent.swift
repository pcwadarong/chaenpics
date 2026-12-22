import AppIntents
import WidgetKit

/// 위젯을 길게 눌러 여는 "위젯 편집". 바뀌는 간격은 1시간으로 정해져 있어 고르지 않는다.
///
/// 값은 글자와 참거짓만 쓴다. `AppEnum`이나 `AppEntity`로 두면 시스템(linkd)이 팀 서명으로 앱을 알아본 뒤에야 저장한 값을
/// 되살릴 수 있어서, 팀 없이 서명한 빌드에서는 에러 없이 기본값인 즐겨찾기로 그린다.
/// 그래서 즐겨찾기, 폴더, 태그·인물을 나누는 칸을 따로 두지 않고 한 목록의 세 묶음으로 보여준다.
struct PhotoWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "위젯 편집"
    static let description = IntentDescription("즐겨찾기, 폴더, 태그·인물 중에서 사진을 1시간마다 바꿔 보여줘요")

    /// `WidgetSource.key`. 비어 있으면 즐겨찾기다.
    @Parameter(title: "보여줄 곳", optionsProvider: SourceOptions())
    var source: String?

    @Parameter(title: "\"n년 전 오늘\" 먼저 보여주기", default: true)
    var onThisDayFirst: Bool

    var selection: WidgetSelection {
        // 고르지 않았으면 즐겨찾기다. 모르는 글이면 고른 곳을 알 수 없어 빈 상태를 보인다.
        WidgetSelection(source: source.map(WidgetSource.init(key:)) ?? .favorites, onThisDayFirst: onThisDayFirst)
    }
}

/// 고를 수 있는 폴더와 태그는 앱이 써 둔 목록에 있는 것뿐이다. 숨긴 인물의 태그는 목록이 없어 고를 수 없다.
/// 고른 뒤에 인물을 숨기거나 폴더를 지우면 고른 값은 남고, 위젯은 "보여줄 사진이 없어요"를 보인다.
struct SourceOptions: DynamicOptionsProvider {
    func results() async throws -> IntentItemCollection<String> {
        let feeds = (try? WidgetStore.shared()?.readFeeds())?.feeds ?? []
        func items(_ matches: (WidgetSource) -> Bool) -> [IntentItem<String>] {
            feeds.filter { matches($0.source) }.map { IntentItem($0.source.key, title: "\($0.choiceTitle ?? $0.title)") }
        }
        return IntentItemCollection(sections: [
            IntentItemSection(items: [IntentItem(WidgetSource.favorites.key, title: "즐겨찾기")]),
            IntentItemSection("폴더", items: items { if case .folder = $0 { true } else { false } }),
            IntentItemSection("태그·인물", items: items { if case .tag = $0 { true } else { false } }),
        ])
    }

    func defaultResult() async -> String? { WidgetSource.favorites.key }
}
