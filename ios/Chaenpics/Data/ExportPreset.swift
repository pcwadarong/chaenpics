import Foundation

/// `docs/PLAN.md` 데이터 모델의 `export_presets` 한 줄. 이름으로 구별해서 같은 이름은 하나만 있다.
struct ExportPreset: Identifiable, Hashable, Sendable, Codable {
    let name: String
    let settings: ExportSettings

    var id: String { name }
}

extension [ExportPreset] {
    /// 이름을 폴더 이름처럼 맞춰 넣는다. 같은 이름이 있으면 `replacing`일 때만 그 자리를 바꾼다.
    mutating func save(_ preset: ExportPreset, replacing: Bool) throws -> ExportPreset {
        let saved = ExportPreset(name: Folder.normalizedName(preset.name), settings: preset.settings)
        if saved.name.isEmpty { throw PhotoRepositoryError.presetNameEmpty }
        if let index = firstIndex(where: { $0.name == saved.name }) {
            guard replacing else { throw PhotoRepositoryError.presetNameTaken }
            self[index] = saved
        } else {
            append(saved)
        }
        return saved
    }
}

/// 서버에 붙은 앱의 프리셋. 서버 테이블 없이 이 폰에만 둔다(PLAN 데이터 모델의 `export_presets`).
/// 목록 캐시(`LibraryCache`)와 따로 두어, 다른 서버에 붙어 캐시를 지울 때 같이 지워지지 않는다.
struct ExportPresetStore: Sendable {
    /// nil이면 앱의 기본 설정 저장소다. `UserDefaults`는 `Sendable`이 아니라 이름만 들고 쓸 때 연다.
    let suiteName: String?
    static let key = "export.presets"

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    /// 읽지 못한 값은 빈 목록으로 본다. 사진이 아니라 다시 만들 수 있는 설정이고, 막으면 새로 저장할 수도 없다.
    var presets: [ExportPreset] {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([ExportPreset].self, from: $0) } ?? []
    }

    func save(_ preset: ExportPreset, replacing: Bool) throws -> ExportPreset {
        var presets = presets
        let saved = try presets.save(preset, replacing: replacing)
        defaults.set(try JSONEncoder().encode(presets), forKey: Self.key)
        return saved
    }

    static let live = ExportPresetStore(suiteName: nil)
}
