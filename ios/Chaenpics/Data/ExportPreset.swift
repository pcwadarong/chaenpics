/// `docs/PLAN.md` 데이터 모델의 `export_presets` 한 줄. 이름으로 구별해서 같은 이름은 하나만 있다.
struct ExportPreset: Identifiable, Hashable, Sendable {
    let name: String
    let settings: ExportSettings

    var id: String { name }
}
