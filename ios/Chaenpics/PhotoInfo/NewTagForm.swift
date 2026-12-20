import Observation

/// 새 태그의 이름, 종류와 저장 상태.
@MainActor @Observable
final class NewTagForm {
    var name = "" {
        didSet { errorMessage = nil }
    }
    var kind = Tag.Kind.topic
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    /// 같은 이름의 태그가 있으면 만들지 않는다. 비슷한 태그는 보여주기만 하고 막지 않는다.
    func canSave(in tags: [Tag]) -> Bool {
        !isSaving && !Folder.normalizedName(name).isEmpty && tags.taken(name: name) == nil
    }

    /// 만들었으면 그 태그. 저장 중에 다시 부르면 아무것도 하지 않는다.
    func save(with create: (_ name: String, _ kind: Tag.Kind) async throws -> Tag) async -> Tag? {
        guard canSave(in: []) else { return nil }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            return try await create(name, kind)
        } catch PhotoRepositoryError.tagNameTaken {
            // 있는 태그가 목록에 들어와, 고를 수 있게 이름 아래에 나온다.
        } catch PhotoRepositoryError.tagNameTooLong {
            errorMessage = "태그 이름은 100자까지 쓸 수 있어요"
        } catch {
            errorMessage = "태그를 만들지 못했어요. 다시 시도해 주세요"
        }
        return nil
    }
}
