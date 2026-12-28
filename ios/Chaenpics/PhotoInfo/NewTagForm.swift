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

    /// 만들었거나 서버에 이미 있던 그 이름의 태그. 저장 중에 다시 부르면 아무것도 하지 않는다.
    func save(with create: (_ name: String, _ kind: Tag.Kind) async throws -> Tag) async -> Tag? {
        guard canSave(in: []) else { return nil }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            return try await create(name, kind)
        } catch PhotoRepositoryError.tagNameTaken(let tag) {
            // 앞의 시도가 만들고 응답만 잃었거나, 시트를 연 뒤 다른 곳에서 만든 태그다. 보던 목록에 없어서
            // 이름 아래 칩으로 고르게 할 수 없는 시트(여러 장)가 있어, 두 시트 모두 그 태그를 고른다.
            return tag
        } catch PhotoRepositoryError.tagNameTooLong {
            errorMessage = "태그 이름은 100자까지 쓸 수 있어요"
        } catch {
            errorMessage = "태그를 만들지 못했어요. 다시 시도해 주세요"
        }
        return nil
    }
}
