import Observation

/// 폴더 이름 시트의 입력과 저장 상태. 새 폴더 만들기와 이름 바꾸기가 같이 쓴다.
@MainActor @Observable
final class NewFolderForm {
    /// 이름 칸과 버튼의 글, 실패했을 때의 안내.
    struct Wording {
        let field: String
        let action: String
        let spokenAction: String
        let busyAction: String
        let failure: String

        static let create = Wording(
            field: "새 폴더 이름", action: "+ 만들기", spokenAction: "만들기", busyAction: "만드는 중",
            failure: "폴더를 만들지 못했어요. 다시 시도해 주세요"
        )
        static let rename = Wording(
            field: "폴더 이름", action: "바꾸기", spokenAction: "바꾸기", busyAction: "바꾸는 중",
            failure: "이름을 바꾸지 못했어요. 다시 시도해 주세요"
        )
    }

    let wording: Wording
    var name: String {
        didSet { errorMessage = nil }
    }
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    init(wording: Wording = .create, name: String = "") {
        self.wording = wording
        self.name = name
    }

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
            errorMessage = wording.failure
        }
        return false
    }
}
