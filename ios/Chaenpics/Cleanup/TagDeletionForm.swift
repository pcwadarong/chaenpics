import Foundation
import Observation

/// 확인한 임시 태그를 지우는 순서. 열자마자 개수를 보여주고, 확인을 눌러야 지운다.
@MainActor @Observable
final class TagDeletionForm: Identifiable {
    /// 사용자가 본 태그와 붙어 있던 사진. 저장소가 지금 값과 다르면 하나도 지우지 않는다.
    let uses: [TagUse]
    /// 응답을 받지 못해 지워졌는지 모른다.
    private(set) var isUncertain = false
    private let editor: PhotoEditor
    private let changeId = PhotoChange.newId()
    private let saving = ConfirmedSave(
        failureMessage: "태그를 지우지 못했어요. 다시 시도해 주세요",
        purgingMessage: "완전히 지우는 중인 사진이 있어 태그를 지울 수 없어요"
    )

    init(uses: [TagUse], editor: PhotoEditor) {
        self.uses = uses
        self.editor = editor
        saving.confirm()
    }

    var isSaving: Bool { saving.isSaving }
    var isReady: Bool { saving.isReady }
    var isConfirming: Bool { saving.isConfirming }
    var errorMessage: String? { saving.errorMessage }

    /// 지웠으면 true.
    func save() async -> Bool {
        guard isConfirming else { return false }
        return await saving.save(store) { error in
            switch error {
            case PhotoRepositoryError.tagsChanged:
                "그 사이에 태그가 바뀌었거나 다른 사진에 붙어서 아무것도 지우지 않았어요. 닫고 다시 확인해 주세요"
            case PhotoRepositoryError.tagNotFound:
                "그 사이에 없어진 태그가 있어서 아무것도 지우지 않았어요. 닫고 다시 확인해 주세요"
            default: nil
            }
        }
    }

    private func store() async throws {
        isUncertain = true
        do {
            try await editor.deleteTags(uses, changeId: changeId)
            isUncertain = false
        } catch let error as PhotoRepositoryError {
            // 저장소가 거절했으면 지우지 않은 것이다.
            isUncertain = false
            throw error
        }
    }
}

/// 시트에 보이는 글.
extension TagDeletionForm {
    var title: String { "임시 태그 지우기" }

    var detail: String {
        let photoCount = Set(uses.flatMap(\.photoIds)).count
        let target = uses.count == 1 ? "\(uses[0].tag.name) 태그를" : "임시 태그 \(uses.count.countText)개를"
        let photos = photoCount == 0
            ? "아직 붙은 사진이 없어요"
            : "사진은 그대로 두고, 붙어 있던 사진 \(photoCount.photoCountText)에서 태그만 떼요"
        return "\(target) 지워요. \(photos)"
    }

    var confirmTitle: String {
        uses.count == 1 ? "\(uses[0].tag.name) 지우기" : "태그 \(uses.count.countText)개 지우기"
    }
}

/// 알림과 되돌리기 시트에 보이는 글.
extension TagDeletion {
    var summary: String {
        uses.count == 1 ? "\(uses[0].tag.name) 태그를 지웠어요" : "임시 태그 \(uses.count.countText)개를 지웠어요"
    }

    var undoTitle: String { "태그 지우기 되돌리기" }

    var undoDetail: String {
        let tags = uses.count == 1 ? "\(uses[0].tag.name) 태그를" : "지운 태그 \(uses.count.countText)개를"
        return photoIds.isEmpty
            ? "\(tags) 다시 만들어요"
            : "\(tags) 다시 만들고 사진 \(photoIds.count.photoCountText)에 다시 붙여요"
    }

    /// 되돌리지 못하게 막는 사진은 그사이에 완전히 지운 사진뿐이다.
    static let laterChange = "완전히 지운"
}
