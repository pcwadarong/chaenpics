import Foundation
import Observation

/// 지금 설정을 프리셋으로 저장하는 순서. 같은 이름이 있으면 바꿀지 먼저 묻는다.
@MainActor @Observable
final class ExportPresetForm {
    var name = "" {
        didSet {
            guard name != oldValue else { return }
            errorMessage = nil
            isReplacing = false
        }
    }
    /// 이름을 적고 있다.
    private(set) var isNaming = false
    private(set) var isSaving = false
    /// 같은 이름이 있다고 알렸다. 한 번 더 누르면 바꾼다.
    private(set) var isReplacing = false
    private(set) var errorMessage: String?

    func startNaming() { isNaming = true }

    /// 처음 상태로 돌린다. 같은 이름이라고 알린 상태가 남으면 다음에 적은 이름을 묻지 않고 바꾼다.
    func cancel() {
        guard !isSaving else { return }
        isNaming = false
        name = ""
        isReplacing = false
        errorMessage = nil
    }

    var canSave: Bool { !isSaving && !Folder.normalizedName(name).isEmpty }

    /// 누른 순간에 잠근다. 저장할 수 없는 때면 nil, 저장했으면 그 프리셋을 준다.
    func startSaving(
        _ settings: ExportSettings, with store: @escaping (ExportPreset, _ replacing: Bool) async throws -> ExportPreset
    ) -> Task<ExportPreset?, Never>? {
        guard canSave else { return nil }
        let preset = ExportPreset(name: name, settings: settings)
        isSaving = true
        errorMessage = nil
        return Task {
            defer { isSaving = false }
            do {
                let saved = try await store(preset, isReplacing)
                name = ""
                isNaming = false
                return saved
            } catch PhotoRepositoryError.presetNameTaken {
                isReplacing = true
                errorMessage = "같은 이름의 프리셋이 있어요. 지금 설정으로 바꿀까요?"
            } catch {
                errorMessage = "프리셋을 저장하지 못했어요. 다시 시도해 주세요"
            }
            return nil
        }
    }
}
