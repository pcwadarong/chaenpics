import Observation

/// 바꿀 값을 고르는 시트에서, 고른 값과 대상 장 수를 보여주고 저장하는 순서. 값을 고를 때마다 확인할 대상을 새로 만든다.
@MainActor @Observable
final class BatchPicker {
    /// 고른 사진. 저장하기 직전에 다시 읽은 값이 다르면 그 값으로 바뀐다.
    private(set) var photos: [Photo]
    /// 사진마다 붙어 있는 태그. 태그를 바꿀 때만 채운다.
    private(set) var tagIds: [Photo.ID: Set<Tag.ID>]
    /// 고른 값으로 바꾸는 일. 고른 값이 없으면 nil이다.
    private(set) var batch: BatchForm?
    /// 누른 순간부터 끝날 때까지. `batch`의 저장은 조금 늦게 시작해서, 그 전에 눌린 다른 버튼이 값을 바꿀 수 있다.
    private(set) var isSaving = false
    /// 시트가 내려가는 동안에도 버튼이 눌린다. 또 저장하면 방금 고른 값이 아닌 것으로 바뀐다.
    private var isSaved = false
    /// 저장하기 직전에 사진이 달라져 고른 시간을 비웠을 때의 이유. 다시 고르면 없어진다.
    private(set) var clearedMessage: String?
    @ObservationIgnored var onCleared: () -> Void = {}
    private let editor: PhotoEditor

    init(photos: [Photo], tagIds: [Photo.ID: Set<Tag.ID>] = [:], editor: PhotoEditor) {
        self.photos = photos
        self.tagIds = tagIds
        self.editor = editor
    }

    /// 응답을 받지 못해 저장됐는지 모른다. 이때 다른 값을 고르면 앞의 변경을 되돌릴 기록이 남지 않아, 같은 값으로만 다시 보낸다.
    var isUncertain: Bool { batch?.isUncertain == true }
    var canPick: Bool { !isSaving && !isUncertain && !isSaved }
    var canSave: Bool { batch?.isReady == true && batch?.isConfirming == true && !isSaving }

    /// nil이면 고른 것을 푼다.
    func pick(_ action: BatchTarget.Action?) {
        guard canPick else { return }
        clearedMessage = nil
        batch = action.map {
            BatchForm(target: BatchTarget(action: $0, photos: photos, tagIds: tagIds), editor: editor)
        }
    }

    /// 누른 순간에 잠그고 저장을 시작한다. 저장했으면 true, 저장할 수 없는 때면 nil이다.
    func startSaving() -> Task<Bool, Never>? {
        guard canSave, let batch else { return nil }
        isSaving = true
        return Task {
            defer { isSaving = false }
            isSaved = await batch.save()
            if !isSaved {
                (photos, tagIds) = (batch.target.photos, batch.target.tagIds)
                if !batch.isConfirming { clearShift(batch) }
            }
            return isSaved
        }
    }

    /// 확인한 값을 뒤에서 보내도록 넘기고 잠근다. 시트는 기다리지 않고 닫는다(`BatchSender`). 넘겼으면 true.
    func send() -> Bool {
        guard canSave, let batch else { return false }
        isSaved = true
        editor.batchSender.send(batch)
        return true
    }

    /// 앞에서 응답을 잃은 밀기가 이미 저장됐을 수 있다. 고른 시간을 남기면 다시 확인했을 때 같은 만큼 또 밀린다.
    /// 나머지는 같은 값을 다시 넣어도 결과가 같아 남겨 둔다.
    private func clearShift(_ changed: BatchForm) {
        guard case .shift = changed.target.action else { return }
        clearedMessage = changed.errorMessage
        batch = nil
        onCleared()
    }

    /// 저장됐는지 모르면 왜 다른 값을 고를 수 없는지도 `uncertain`으로 알린다.
    /// "다시 시도해 주세요"는 한 번만 둔다. 다시 하는 길은 아래의 같은 버튼이다.
    func errorMessage(uncertain: String) -> String? {
        guard isUncertain, !isSaving, let message = batch?.errorMessage else { return batch?.errorMessage }
        let retry = ". 다시 시도해 주세요"
        let head = message.hasSuffix(retry) ? String(message.dropLast(retry.count)) : message
        return "\(head). \(uncertain)"
    }
}
