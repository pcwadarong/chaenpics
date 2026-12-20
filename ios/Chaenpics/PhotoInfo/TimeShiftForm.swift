import Foundation
import Observation

/// 시간 밀기 시트. 한 장이면 바로, 여러 장이면 장 수를 확인한 뒤에만 저장한다.
@MainActor @Observable
final class TimeShiftForm {
    var isLater = true {
        didSet { saving.clearError() }
    }
    var hours = 0 {
        didSet { saving.clearError() }
    }
    var minutes = 0 {
        didSet { saving.clearError() }
    }
    private(set) var target: TimeShiftTarget
    private let saving = ConfirmedSave(
        failureMessage: "시간을 밀지 못했어요. 다시 시도해 주세요",
        purgingMessage: "완전히 지우는 중인 사진이 있어 시간을 밀 수 없어요"
    )

    /// 가장 먼 두 시간대의 차이가 26시간이고, 날짜까지 하루 틀린 시계도 한 번에 맞출 수 있다.
    static let hourRange = 0...48

    init(target: TimeShiftTarget) {
        self.target = target
    }

    var isConfirming: Bool { saving.isConfirming }
    var isSaving: Bool { saving.isSaving }
    var errorMessage: String? { saving.errorMessage }

    /// 더할 시간(분). 이르게 밀면 음수다.
    var shift: Int { (isLater ? 1 : -1) * (hours * 60 + minutes) }

    var needsConfirmation: Bool { target.photos.count > 1 }

    var canPick: Bool { saving.isReady }

    /// 고른 시간으로 넘어갈 수 있는지. 한 장이면 저장이고 여러 장이면 장 수 확인이다.
    var canProceed: Bool { canPick && shift != 0 }

    var currentText: String { target.photo.localTimeText(of: target.photo.takenAt) }

    var shiftedText: String { target.photo.localTimeText(of: target.photo.takenAt.shifted(byMinutes: shift)) }

    func confirm() {
        guard needsConfirmation, canProceed else { return }
        saving.confirm()
    }

    func pickAgain() { saving.pickAgain() }

    /// 저장했으면 true. 실패하면 고른 시간을 그대로 두고 이유를 알린다.
    func save(with store: (_ minutes: Int, _ confirmed: TimeShiftTarget) async throws -> Void) async -> Bool {
        guard canProceed, isConfirming || !needsConfirmation else { return false }
        return await saving.save { try await store(shift, target) } changedMessage: { error in
            guard let changed = error as? TimeShiftTargetChangedError else { return nil }
            return update(to: changed.target)
        }
    }

    /// 고른 시간을 비워, 이미 밀린 시각에서 같은 만큼 또 밀지 않게 한다.
    private func update(to latest: TimeShiftTarget) -> String {
        let confirmed = target.takenAtById
        let current = latest.takenAtById
        let message = if current.keys != confirmed.keys {
            target.rollNo == nil
                ? "고른 사진이 \(confirmed.count.photoCountText)에서 \(current.count.photoCountText)으로 달라져서 "
                    + "아무것도 바꾸지 않았어요. 다시 확인해 주세요"
                : .rollChanged(from: confirmed.count, to: current.count)
        } else if current == confirmed.mapValues({ $0.shifted(byMinutes: shift) }) {
            "앞에서 누른 \(shift.signedTimeText)이 이미 저장되어 있어 더 밀지 않았어요"
        } else {
            "그 사이에 사진의 시각이 달라져서 아무것도 바꾸지 않았어요. 다시 확인해 주세요"
        }
        target = latest
        hours = 0
        minutes = 0
        return message
    }
}
