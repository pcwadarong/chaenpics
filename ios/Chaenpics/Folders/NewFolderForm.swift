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

    /// 만들었으면 true. 저장 중에 다시 부르면 아무것도 하지 않는다.
    func save(with create: (_ name: String) async throws -> Void) async -> Bool {
        guard canSave else { return false }
        isSaving = true
        errorMessage = nil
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
