import Foundation
import Observation

/// "비우기"를 확인한 사진. 확인한 순간의 값이라, 그 뒤에 휴지통에 들어온 사진은 들어 있지 않다.
struct PurgeTarget: Hashable, Sendable {
    let photos: [TrashedPhoto]

    /// 저장소에 보내는 값. 버린 시각까지 같아야 화면에서 본 그 사진이다.
    var deletedAtById: [Photo.ID: Date] { Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.deletedAt) }) }

    /// 방금 읽은 휴지통으로 다시 만든 대상. 휴지통에서 나갔거나 나갔다가 다시 버려진 사진은 빠지고, 확인하지 않은 사진은 들어오지 않는다.
    func refreshed(from trashed: [TrashedPhoto]) -> PurgeTarget {
        let confirmed = deletedAtById
        return PurgeTarget(photos: trashed.filter { confirmed[$0.id] == $0.deletedAt })
    }
}

/// 확인한 사진이 그 사이에 달라졌다. 아무것도 지우지 않았다.
struct PurgeTargetChangedError: Error {
    let target: PurgeTarget
}

/// 응답을 받지 못해 지우기 시작했는지 모른다. `target`은 그 뒤에 다시 읽어 남아 있는 사진이다.
struct PurgeUnansweredError: Error {
    let target: PurgeTarget
}

/// 완전히 지우는 순서. 장 수와 되돌릴 수 없음을 보여주고, 확인을 눌러야 지운다.
@MainActor @Observable
final class PurgeForm: Identifiable {
    private(set) var target: PurgeTarget
    /// 지운 뒤에만 있다.
    private(set) var result: PurgeResult?
    private let editor: PhotoEditor
    private let saving = ConfirmedSave(
        failureMessage: "휴지통을 비우지 못했어요. 다시 시도해 주세요",
        purgingMessage: "이미 완전히 지우는 중인 사진이 있어 비우지 못했어요"
    )

    /// 같이 고른 빈 폴더 칸 수. 지울 사진이 없어 확인하면 바로 빠진다(`TrashFolderClearer`).
    let emptyFolderCount: Int

    init(target: PurgeTarget, editor: PhotoEditor, emptyFolderCount: Int = 0) {
        self.target = target
        self.editor = editor
        self.emptyFolderCount = emptyFolderCount
        saving.confirm()
    }

    var isSaving: Bool { saving.isSaving }
    var isReady: Bool { saving.isReady }
    var isConfirming: Bool { saving.isConfirming }
    var errorMessage: String? { saving.errorMessage }
    /// 서버가 답하고 아무것도 지우지 않고 멈췄다. 응답을 못 받은 것과 달리 사진이 그대로 있다고 말할 수 있다.
    private(set) var isStoppedByServer = false
    var hasPhotos: Bool { !target.photos.isEmpty }

    func confirmAgain() {
        guard hasPhotos else { return }
        saving.confirm()
    }

    /// 요청이 끝났으면 true. 잠긴 사진은 남아 있을 수 있어 `result`를 보여준다.
    func purge() async -> Bool {
        guard isConfirming, hasPhotos else { return false }
        isStoppedByServer = false
        return await saving.save { result = try await editor.purge(target) } changedMessage: { error in
            let confirmed = target
            switch error {
            case let changed as PurgeTargetChangedError:
                target = changed.target
                return target.changedMessage(from: confirmed)
            case let unanswered as PurgeUnansweredError:
                target = unanswered.target
                return "응답을 받지 못해 비우기가 시작됐는지 알 수 없어요. " + (
                    target == confirmed ? "사진을 다시 확인해 주세요" : target.changedMessage(from: confirmed)
                )
            case PhotoRepositoryError.environmentUnverified:
                isStoppedByServer = true
                return PurgeAlert.stoppedMessage
            default: return nil
            }
        }
    }
}

/// 알림창에 보이는 글. 지우는 중에는 알림창이 없다.
struct PurgeAlert: Equatable {
    enum Step: Equatable {
        /// 장 수와 되돌릴 수 없음을 묻는다.
        case confirm
        /// 지운 장 수와, 남은 사진은 왜 남았는지.
        case result
        /// 하나도 지우지 않았거나 지웠는지 모른다.
        case failure
    }

    let step: Step
    let title: String
    let message: String

    static let failureTitle = "비우기"
    static let stoppedTitle = "비우지 않았어요"
    static let stoppedMessage = "서버 설정을 확인해야 해요. 사진은 그대로 있어요"
    static let purgeTitle = "완전히 지우기"
    static let confirmAgainTitle = "다시 확인"
    static let irreversibleNote = "원본까지 지워져 되돌릴 수 없어요"
    static let waitNote = "24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 그 전에 복구하면 취소돼요"

    /// 사진 든 칸과 함께 고른 빈 칸. 기다릴 사진이 없어 확인하면 바로 빠진다.
    static func emptyFoldersNote(_ count: Int) -> String { "같이 고른 빈 폴더 \(count.countText)개는 바로 완전히 지워져요" }

    /// 이미 24시간을 기다린 사진과 아닌 사진이 섞였을 때. 앞의 사진은 이번 요청으로 바로 지워진다.
    static func mixedNote(dueCount: Int) -> String {
        "사진 \(dueCount.photoCountText)은 바로, 나머지는 24시간 뒤에 원본까지 지워져 되돌릴 수 없어요. 기다리는 동안 복구하면 취소돼요"
    }
}

extension PurgeForm {
    var alert: PurgeAlert? {
        if isSaving { return nil }
        if let result {
            return PurgeAlert(step: .result, title: result.title, message: result.messages.joined(separator: "\n"))
        }
        if let errorMessage { return PurgeAlert(
                step: .failure, title: isStoppedByServer ? PurgeAlert.stoppedTitle : PurgeAlert.failureTitle, message: errorMessage
            ) }
        guard isConfirming, hasPhotos else { return nil }
        let emptyNote = emptyFolderCount > 0 ? "\n" + PurgeAlert.emptyFoldersNote(emptyFolderCount) : ""
        return PurgeAlert(step: .confirm, title: target.question, message: target.note(at: .now) + emptyNote)
    }

    /// 실패한 뒤 남은 사진으로 다시 물을 수 있는지.
    var canConfirmAgain: Bool { isReady && hasPhotos }
}

extension PurgeTarget {
    var question: String { "사진 \(photos.count.photoCountText)을 완전히 지울까요?" }

    /// 확인 알림창의 둘째 줄. 서버는 요청한 지 24시간이 지난 사진만 지운다. 버린 지 30일이 지난 사진도 같다.
    /// 그래서 기다림이 끝난 사진은 바로, 나머지는 24시간 뒤에 지워진다고 말한다.
    func note(at now: Date) -> String {
        let dueCount = photos.count { $0.purgeAfter.map { $0 <= now } == true }
        if dueCount == photos.count { return PurgeAlert.irreversibleNote }
        return dueCount == 0 ? PurgeAlert.waitNote : PurgeAlert.mixedNote(dueCount: dueCount)
    }

    func changedMessage(from confirmed: PurgeTarget) -> String {
        guard !photos.isEmpty else { return "고른 사진이 모두 휴지통에서 나갔거나 이미 지워졌어요" }
        let gone = (confirmed.photos.count - photos.count).photoCountText
        return "고른 사진 \(confirmed.photos.count.photoCountText) 중 \(gone)은 휴지통에서 나갔거나 이미 지워졌어요. "
            + "남은 \(photos.count.photoCountText)을 다시 확인해 주세요"
    }
}

extension PurgeResult {
    /// 한 장도 지우지 못했거나 일부만 지웠으면 다 끝난 것처럼 말하지 않는다.
    var title: String {
        let isRestEmpty = failed.isEmpty && notAttemptedCount == 0
        if purgedIds.isEmpty { return waitingCount > 0 && isRestEmpty ? "24시간 뒤에 지워요" : "아직 지우지 못했어요" }
        return isRestEmpty && waitingCount == 0 ? "모두 지웠어요" : "일부만 지웠어요"
    }

    /// 지운 장 수와, 남은 사진은 왜 남았는지.
    var messages: [String] {
        func count(_ reasons: Reason...) -> Int { failed.values.count { reasons.contains($0) } }
        func message(_ count: Int, _ text: (String) -> String) -> String? {
            count == 0 ? nil : text(count.photoCountText)
        }
        return [
            message(purgedIds.count) { "사진 \($0)을 완전히 지웠어요" },
            message(waitingCount) { "사진 \($0)은 24시간 뒤에 완전히 지워져요. 그 전에 복구하면 취소돼요" },
            message(count(.originalRemains)) {
                "\($0)은 아직 남아 있어요. 올린 지 30일이 안 된 사진은 잠금이 풀린 뒤에 지워지고, 그 전엔 복구할 수 있어요"
            },
            message(notAttemptedCount) { "\($0)은 이번에 지우지 못했고 다음 차례에 이어서 지워져요" },
            message(count(.unconfirmed, .thumbsRemain, .recordFailed)) { "\($0)은 아직 지우는 중이라 복구할 수 없어요" },
            message(count(.originalMissing)) { "\($0)은 저장소에서 원본을 찾지 못해 사진 정보를 남겨 뒀어요" },
        ].compactMap(\.self)
    }
}
