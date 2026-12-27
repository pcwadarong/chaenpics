import CoreGraphics
import Observation

/// 편집 화면 하나에서 고치는 값과 저장. 사진은 들어올 때 받은 한 장이고, 그 id로만 저장한다.
/// 사진 화면의 장이 그사이 넘어가도 따라가지 않는다(docs/PHOTO_EDIT.md 5절 "편집 화면이 다른 사진에 저장").
@MainActor @Observable
final class PhotoEditSession {
    enum State: Equatable {
        case editing
        case saving
        /// 다른 곳에서 이 사진의 편집을 바꿨다. `current`는 서버의 지금 값이다.
        case conflict(current: String?)
        case failed(String)
    }

    /// 들어올 때의 사진. 저장은 늘 이 사진에 한다.
    let photo: Photo
    /// 들어올 때의 편집. 바꾼 것이 있는지 이 값과 견준다.
    let initial: PhotoEdit
    var edit: PhotoEdit
    var ratio = CropRatio.free
    private(set) var state = State.editing

    /// 서버에 보낼 본 값(`if_edit_json`). 409 뒤 "그래도 저장"을 고르면 서버의 지금 값으로 바뀐다.
    private var seen: String?
    /// 마지막으로 보낸 것. 답을 못 받아 다시 누르면 같은 변경 id로 보내 두 번 기록되지 않게 한다.
    private var sent: (json: String?, seen: String?, changeId: PhotoChange.ID)?
    private let editor: PhotoEditor

    /// 편집할 수 없는 사진이면 nil이다. 앱이 모르는 편집(새 버전 앱에서 고친 사진)을 덮으면 그 편집을 지우게 된다.
    init?(photo: Photo, editor: PhotoEditor) {
        let start: PhotoEdit
        switch photo.edit {
        case .original: start = PhotoEdit()
        case .edited(let edit): start = edit
        case .unreadable: return nil
        }
        self.photo = photo
        self.editor = editor
        initial = start
        edit = start
        seen = photo.editJson
    }

    /// 저장하면 바뀌는 것이 있는지. 0.04도처럼 저장하면 그대로인 값은 세지 않는다.
    var hasChanges: Bool { edit.normalizedJSON != initial.normalizedJSON }
    /// 지금 고친 값이 원본과 다른지. 같으면 "원래대로"를 숨긴다.
    var isEdited: Bool { edit.normalizedJSON != nil }
    var isSaving: Bool { state == .saving }

    /// 화면 안에서만 원본으로 돌린다. 완료를 눌러야 저장된다.
    func revert() {
        edit = PhotoEdit()
        ratio = .free
    }

    func turn() {
        edit.turnClockwise()
        ratio = ratio.turned
    }

    func flip() { edit.flipHorizontally() }

    func colorValue(_ item: PhotoColor.Item) -> Int { edit.color[item.rawValue] ?? 0 }

    /// 색 값을 바꾼다. 0이면 키를 빼서 "바꾼 것이 있는지"와 그리는 쪽이 0을 따로 보지 않게 한다.
    func setColor(_ item: PhotoColor.Item, _ value: Int) {
        edit.color[item.rawValue] = value == 0 ? nil : min(max(value, -100), 100)
    }

    /// 비율을 고르면 그 비율로 들어가는 가장 큰 틀로 바꾼다. `frame`은 돌린 뒤의 사진 크기다.
    func choose(_ ratio: CropRatio, frame: CGSize) {
        self.ratio = ratio
        guard let aspect = ratio.aspect(in: frame) else { return }
        edit.crop = edit.crop.fitting(aspect: aspect, in: frame)
    }

    func dismissMessage() { state = .editing }

    /// 저장했으면 true다. 바꾼 것이 없으면 보내지 않고 true다.
    func save() async -> Bool {
        guard hasChanges else { return true }
        return await send()
    }

    /// 409 뒤 사용자가 덮어쓰기를 골랐다. 서버의 지금 값(`current`)을 본 값으로, 새 변경 id로 보낸다.
    /// 앞의 id를 쓰면 서버가 다른 본문이라며 거절하고, 덮인 편집은 변경 기록에 남아 되돌릴 수 있다.
    /// 상태를 다시 읽지 않는다. 알림이 닫히며 상태가 먼저 편집 중으로 돌아가기 때문이다.
    func saveAnyway(over current: String?) async -> Bool {
        seen = current
        return await send()
    }

    private func send() async -> Bool {
        guard state != .saving else { return false }
        let json = edit.normalizedJSON
        let changeId = sent.flatMap { $0.json == json && $0.seen == seen ? $0.changeId : nil } ?? PhotoChange.newId()
        sent = (json, seen, changeId)
        state = .saving
        do {
            try await editor.saveEdit(json, of: photo, seen: seen, changeId: changeId)
            state = .editing
            return true
        } catch PhotoRepositoryError.editConflict(_, let current) {
            state = .conflict(current: current)
        } catch {
            state = .failed(Self.message(for: error))
        }
        return false
    }

    /// "새 사진으로 저장". 들어올 때의 사진 id로만 만들고, 이 사진의 편집(`edit_json`)은 바꾸지 않는다.
    /// 큐에 넣었으면 true다. 올라간 결과는 화면 아래 알림이 따로 알린다(`EditCopyNotices`).
    func saveAsNew(with copies: EditCopies) async -> Bool {
        guard state != .saving else { return false }
        state = .saving
        do {
            try await copies.save(edit, of: photo.id)
            state = .editing
            return true
        } catch {
            state = .failed(Self.copyMessage(for: error))
            return false
        }
    }

    static func copyMessage(for error: any Error) -> String {
        switch error {
        case EditCopyError.baseGone: "휴지통에 들어간 사진이라 새 사진으로 저장하지 않았어요"
        case EditCopyError.originalDamaged: "받은 원본이 사진 정보와 달라 새 사진으로 저장하지 않았어요"
        default: ConfirmedSave.reason(for: error) ?? "새 사진을 만들지 못했어요. 다시 시도해 주세요"
        }
    }

    static let serverTooOld = "서버를 새 버전으로 올려야 편집을 저장할 수 있어요. 고친 내용은 그대로 있어요"

    static func message(for error: any Error) -> String {
        if let reason = ConfirmedSave.reason(for: error) { return reason }
        return switch error {
        case PhotoRepositoryError.editNotSupported: serverTooOld
        case PhotoRepositoryError.photoPurging: "완전히 지우는 중인 사진이라 편집할 수 없어요"
        case PhotoRepositoryError.photoNotFound: "이미 완전히 지운 사진이라 저장하지 않았어요"
        default: "편집을 저장하지 못했어요. 다시 시도해 주세요"
        }
    }
}

/// 사진 화면이 `fullScreenCover(item:)`으로 띄운다. 띄울 때마다 새로 만들어 같은 사진이어도 다른 편집 화면이다.
extension PhotoEditSession: Identifiable {}
