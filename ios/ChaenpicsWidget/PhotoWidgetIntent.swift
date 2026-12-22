import AppIntents
import WidgetKit

/// 위젯을 길게 눌러 여는 "위젯 편집". 바뀌는 간격은 1시간으로 정해져 있어 고르지 않는다.
struct PhotoWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "위젯 편집"
    static let description = IntentDescription("즐겨찾기, 폴더, 태그·인물 중에서 사진을 1시간마다 바꿔 보여줘요")

    @Parameter(title: "보여줄 곳", default: .favorites)
    var kind: SourceKind

    @Parameter(title: "폴더")
    var folder: WidgetFolderEntity?

    @Parameter(title: "태그·인물")
    var tag: WidgetTagEntity?

    @Parameter(title: "\"n년 전 오늘\" 먼저 보여주기", default: true)
    var onThisDayFirst: Bool

    static var parameterSummary: some ParameterSummary {
        Switch(\.$kind) {
            Case(.folder) {
                Summary { \.$kind; \.$folder; \.$onThisDayFirst }
            }
            Case(.tag) {
                Summary { \.$kind; \.$tag; \.$onThisDayFirst }
            }
            DefaultCase {
                Summary { \.$kind; \.$onThisDayFirst }
            }
        }
    }

    var selection: WidgetSelection {
        switch kind {
        case .favorites: WidgetSelection(kind: .favorites, onThisDayFirst: onThisDayFirst)
        case .folder: WidgetSelection(kind: .folder, id: folder?.id, onThisDayFirst: onThisDayFirst)
        case .tag: WidgetSelection(kind: .tag, id: tag?.id, onThisDayFirst: onThisDayFirst)
        }
    }

    enum SourceKind: String, AppEnum {
        case favorites, folder, tag

        static let typeDisplayRepresentation: TypeDisplayRepresentation = "보여줄 곳"
        static let caseDisplayRepresentations: [SourceKind: DisplayRepresentation] = [
            .favorites: "즐겨찾기",
            .folder: "폴더",
            .tag: "태그·인물",
        ]
    }
}

/// 고를 수 있는 폴더와 태그는 앱이 써 둔 목록에 있는 것뿐이다. 숨긴 인물의 태그는 목록이 없어 고를 수 없다.
private func feedsOnDisk() -> WidgetFeeds? {
    try? WidgetStore.shared()?.readFeeds()
}

struct WidgetFolderEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "폴더"
    static let defaultQuery = FolderQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    struct FolderQuery: EntityQuery {
        func suggestedEntities() async throws -> [WidgetFolderEntity] {
            (feedsOnDisk()?.feeds ?? []).compactMap { feed in
                guard case .folder(let id) = feed.source else { return nil }
                return WidgetFolderEntity(id: id, name: feed.title)
            }
        }

        /// 지운 폴더도 고른 값은 남겨 두고 "보여줄 사진이 없어요"를 보인다. 빼면 "폴더를 골라 주세요"로 바뀐다.
        func entities(for identifiers: [String]) async throws -> [WidgetFolderEntity] {
            let names = Dictionary(uniqueKeysWithValues: try await suggestedEntities().map { ($0.id, $0.name) })
            return identifiers.map { WidgetFolderEntity(id: $0, name: names[$0] ?? "없는 폴더") }
        }
    }
}

struct WidgetTagEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "태그·인물"
    static let defaultQuery = TagQuery()

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    struct TagQuery: EntityQuery {
        func suggestedEntities() async throws -> [WidgetTagEntity] {
            (feedsOnDisk()?.feeds ?? []).compactMap { feed in
                guard case .tag(let id) = feed.source else { return nil }
                return WidgetTagEntity(id: id, name: feed.title)
            }
        }

        /// 고른 뒤에 인물을 숨기면 목록에서 빠진다. 고른 값은 남겨 두고 "보여줄 사진이 없어요"를 보인다.
        func entities(for identifiers: [String]) async throws -> [WidgetTagEntity] {
            let names = Dictionary(uniqueKeysWithValues: try await suggestedEntities().map { ($0.id, $0.name) })
            return identifiers.map { WidgetTagEntity(id: $0, name: names[$0] ?? "고를 수 없는 태그") }
        }
    }
}
