import Observation

/// 새 폴더 시트의 입력과 저장 상태.
@MainActor @Observable
final class NewFolderForm {
    var name = "" {
        didSet { errorMessage = nil }
    }
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    var canSave: Bool {
        !isSaving && !Folder.normalizedName(name).isEmpty
    }

    /// 만들었으면 true. 저장 중에 다시 부르면 아무것도 하지 않고 nil을 준다.
    /// 누른 순간에 잠그고 나서 `Task`를 만든다. `Task` 안에서 잠그면 그 전에 눌린 다른 버튼이 만들 위치를 바꾼다.
    func startSaving(with create: @escaping (_ name: String) async throws -> Void) -> Task<Bool, Never>? {
        guard canSave else { return nil }
        isSaving = true
        errorMessage = nil
        let name = name
        return Task { await save(name, with: create) }
    }

    private func save(_ name: String, with create: (_ name: String) async throws -> Void) async -> Bool {
        defer { isSaving = false }
        do {
            try await create(name)
            return true
        } catch PhotoRepositoryError.folderNameTaken {
            errorMessage = "이미 있는 폴더예요"
        } catch {
            errorMessage = "폴더를 만들지 못했어요. 다시 시도해 주세요"
        }
        return false
    }
}
