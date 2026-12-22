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

    /// 읽지 못한 값을 저장하기 전에 옮겨 두는 키. 덮어쓰면 사용자가 만든 프리셋을 되찾을 수 없다.
    static let unreadableKey = "export.presets.unreadable"

    /// 읽지 못한 값은 빈 목록으로 본다. 막으면 새로 저장할 수도 없다. 원래 값은 저장할 때 `unreadableKey`로 옮긴다.
    var presets: [ExportPreset] { (try? read()) ?? [] }

    func save(_ preset: ExportPreset, replacing: Bool) throws -> ExportPreset {
        var presets: [ExportPreset]
        do {
            presets = try read()
        } catch {
            // 앞서 옮겨 둔 값이 있으면 그것을 남긴다. 그 뒤 저장한 값은 읽을 수 있었던 것이다.
            if defaults.data(forKey: Self.unreadableKey) == nil {
                defaults.set(defaults.data(forKey: Self.key), forKey: Self.unreadableKey)
            }
            presets = []
        }
        let saved = try presets.save(preset, replacing: replacing)
        defaults.set(try JSONEncoder().encode(presets), forKey: Self.key)
        return saved
    }

    private func read() throws -> [ExportPreset] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return try JSONDecoder().decode([ExportPreset].self, from: data)
    }

    static let live = ExportPresetStore(suiteName: nil)
}
