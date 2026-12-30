import Observation
import UIKit

/// 확인을 마친 옮기기와 삭제를 뒤에서 누른 순서대로 하나씩 보낸다. 누르면 시트와 고르기가 바로 닫히고,
/// 보내는 사진은 그리드에서 빠져 기다리는 동안에도 스크롤하고 사진을 열고 다른 폴더로 갈 수 있다(docs/CACHING.md 5-3).
///
/// ```
/// 누름 ─send→ [기다림] ─차례→ BatchForm.save (check → apply)
///                                  ├─ 성공 ─→ 되돌리기 알림(PhotoEditor.batchChanges)
///                                  ├─ 실패 ─→ 사진이 제자리로, 알림에 이유와 다시 시도
///                                  └─ 답을 못 받음 ─→ 그 사진만 서버에 다시 물어 화면을 맞추고 결과를 정한다(`BatchForm.settle`)
///                                        ├─ 들어갔음 ─→ 같은 변경 id로 다시 보내 기록을 받아 되돌리기 알림
///                                        ├─ 안 들어갔음 ─→ 보통 실패. 다시 시도는 `check`를 거친다
///                                        ├─ 일부만 ─→ 더 보내지 않고 닫기만
///                                        └─ 묻지도 못함 ─→ 확인하지 못했다고 알림. 다시 시도는 먼저 다시 묻는다
/// ```
///
/// - 보내는 동안 그 사진은 고를 수 없다. 그리드에서 빠지고, 고른 것도 보이는 칸만 남기 때문이다(`PhotoSelectionArea`).
///   실패해서 돌아오면 다시 고를 수 있다. 그 사진에 뒤의 쓰기가 들어가면 남아 있던 옛 다시 시도는 지운다.
/// - 사진 화면의 삭제와 정리 탭의 삭제도 이 줄로 보낸다. 그 화면은 휴지통으로 보내는 사진만 뺀다(`trashingIds`).
///   다른 길로 같은 사진을 또 바꾸면 막지 않는다. 차례가 오면 그 사진을 서버에 다시 물어(`PhotoEditor.check`)
///   누를 때 본 것과 다르면 아무것도 바꾸지 않는다.
/// - 앱이 뒤로 가면 iOS가 주는 시간 안에서 이어 보낸다. 보내기 전에 앱이 꺼지면 보내지 않은 것이 되어 사진은 서버에 그대로 있다.
///   꺼진 뒤에 몰래 보내지 않는다. 보내는 중에 꺼지면 남은 변경(`PendingChangeStore`)이 다음에 켤 때 알린다.
/// - 로그아웃하거나 로그인이 끊기면(`stop`) 줄에 남은 것은 보내지 않는다.
@MainActor @Observable
final class BatchSender {
    /// 보낼 차례를 기다리는 것. 맨 앞이 지금 보내는 것이다.
    private(set) var waiting: [Sending] = []
    /// 보내지 못한 것. 닫거나 다시 보낼 때까지 알림으로 남는다.
    private(set) var failures: [Sending] = []
    /// 보내기가 잠깐 안에 끝나지 않았다. 그때부터 큐가 빌 때까지 "옮기는 중"을 보인다.
    private(set) var isSlow = false

    /// 끝났지만 화면이 아직 그 결과를 반영하지 않았을 수 있는 것. 숨김을 풀면 반영하기 전의 값이 한 번 보인다.
    @ObservationIgnored private var finished: [(ids: Set<Photo.ID>, editCount: Int, isTrash: Bool)] = []
    @ObservationIgnored private var draining: Task<Void, Never>?
    @ObservationIgnored private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var isStopped = false

    private unowned let editor: PhotoEditor
    private let lifecycle: any UploadCenter.Lifecycle
    private let progressDelay: Duration

    /// `progressDelay` 안에 끝나면 "옮기는 중" 없이 바로 되돌리기 알림이 나온다. 보통 쓰기 한 번은 폰에서 0.1~0.3초다(어림).
    init(
        editor: PhotoEditor, progressDelay: Duration = .milliseconds(400),
        lifecycle: any UploadCenter.Lifecycle = ApplicationLifecycle()
    ) {
        self.editor = editor
        self.progressDelay = progressDelay
        self.lifecycle = lifecycle
    }

    struct Sending: Identifiable {
        let form: BatchForm
        /// 누를 때 바뀔 사진. 보내는 동안 그리드에서 뺀다.
        let ids: Set<Photo.ID>
        var id: ObjectIdentifier { ObjectIdentifier(form) }
        @MainActor var isTrash: Bool { form.target.action == .trash }
    }

    /// 장 수를 확인받은 대상을 줄 끝에 넣는다. 같은 것을 두 번 넣지 않는다.
    func send(_ form: BatchForm) {
        guard !isStopped, !waiting.contains(where: { $0.form === form }) else { return }
        failures.removeAll { $0.form === form }
        waiting.append(Sending(form: form, ids: form.target.changingIds))
        guard draining == nil else { return }
        draining = Task { await drain() }
    }

    /// 같은 변경 id로 다시 보낸다. 답을 못 받은 것도 서버가 두 번 바꾸지 않는다.
    func retry(_ sending: Sending) {
        guard canRetry(sending) else { return }
        send(sending.form)
    }

    func close(_ sending: Sending) { failures.removeAll { $0.id == sending.id } }

    /// 대상이 달라져 멈춘 것은 다시 보내지 않는다. 새 장 수로 다시 골라야 한다.
    func canRetry(_ sending: Sending) -> Bool {
        sending.form.isConfirming && sending.form.hasPhotosToChange && sending.form.isReady
    }

    /// 그리드에서 뺄 사진. 보내는 중인 것과, 끝났지만 `shownEditCount`(`Loader.appliedEditCount`)가 아직 결과를 담지 않은 것이다.
    func hiddenIds(shownEditCount: Int) -> Set<Photo.ID> { hiddenIds(shownEditCount: shownEditCount, trashOnly: false) }

    /// 휴지통으로 보내는 사진만. 사진 화면은 사진 정보에서 옮긴 사진을 보던 장에서 빼지 않는다.
    func trashingIds(shownEditCount: Int) -> Set<Photo.ID> { hiddenIds(shownEditCount: shownEditCount, trashOnly: true) }

    private func hiddenIds(shownEditCount: Int, trashOnly: Bool) -> Set<Photo.ID> {
        let sending = waiting.filter { !trashOnly || $0.isTrash }.reduce(into: Set<Photo.ID>()) { $0.formUnion($1.ids) }
        return finished.filter { shownEditCount < $0.editCount && (!trashOnly || $0.isTrash) }
            .reduce(into: sending) { $0.formUnion($1.ids) }
    }

    /// 로그아웃하거나 로그인이 끊겨 이 편집기를 버릴 때(`LoginGate`의 `SessionEnding`). 줄에 남은 것은 보내지 않고 알림도 지운다.
    /// 화면이 덮일 때는 부르지 않는다. 다시 로그인하면 새 화면이 새 편집기와 새 줄을 만든다.
    /// 알림의 폼이 편집기를 붙잡고 편집기가 이 줄을 붙잡아, 지우지 않으면 옛 편집기가 풀리지 않는다.
    /// 지금 보내는 하나는 이미 서버로 갔을 수 있어 끊지 않는다. 다시 들어오면 새 화면이 서버 값을 읽어, 보내지 않은 사진은 제자리에 보인다.
    func stop() {
        isStopped = true
        waiting.removeLast(max(waiting.count - 1, 0))
        failures = []
    }

    /// 큐가 빌 때까지 기다린다. 시험에서 쓴다.
    func untilIdle() async { await draining?.value }

    private func drain() async {
        beginBackgroundTask()
        let progress = Task { [progressDelay] in
            try? await Task.sleep(for: progressDelay)
            if !Task.isCancelled { isSlow = true }
        }
        while let sending = waiting.first {
            let isSaved = await deliver(sending.form)
            waiting.removeFirst()
            finished.append((sending.ids, editor.savedEdits.count, sending.isTrash))
            if finished.count > Self.finishedLimit { finished.removeFirst(finished.count - Self.finishedLimit) }
            guard !isStopped else { break }
            if isSaved {
                failures.removeAll { !$0.ids.isDisjoint(with: sending.ids) }
            } else {
                failures.append(sending)
            }
        }
        progress.cancel()
        isSlow = false
        draining = nil
        endBackgroundTask()
    }

    /// 저장했으면 true. 답을 못 받으면 사진을 돌려놓기 전에 서버의 지금 값을 읽어 화면을 맞추고 결과를 정한다.
    private func deliver(_ form: BatchForm) async -> Bool {
        // 다시 시도. 실패한 뒤 사진을 다시 고를 수 있어서, 보내기 전에 서버에 다시 물어 누를 때와 같은지 본다.
        // 앞에서 묻지 못해 결과를 모르는 것도 여기서 정한다. 묻지 못하면 보내지 않는다.
        if form.errorMessage != nil || form.isUncertain, !(await settle(form)) { return false }
        if await form.save() { return true }
        // 묻지도 못하면 화면은 누르기 전 값이고, 다음 읽기가 목록 전체를 받는다(`HTTPLibrarySync.needsFetch`).
        guard form.isUncertain, await settle(form), form.isUncertain else { return false }
        // 이미 들어갔다. 같은 변경 id로 한 번 더 보내 되돌리기 기록을 받는다.
        return await form.save()
    }

    private func settle(_ form: BatchForm) async -> Bool {
        guard let current = await editor.reread(form.target) else { return false }
        form.settle(with: current)
        return true
    }

    /// 화면은 저장된 수정을 다음 그리기 전에 반영해서, 몇 개만 들고 있으면 된다.
    private static let finishedLimit = 50

    private func beginBackgroundTask() {
        backgroundTask = lifecycle.beginBackgroundTask { [weak self] in self?.endBackgroundTask() }
    }

    /// 시간이 다 되면 iOS가 앱을 멈춘다. 그때 보내던 것은 남은 변경으로, 아직 보내지 않은 것은 보내지 않은 것으로 남는다.
    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        lifecycle.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

/// 알림에 보이는 글.
@MainActor
extension BatchSender.Sending {
    /// 이 줄로 보내는 일의 글. 옮기기, 삭제, 정리 탭의 날짜 맞추기다.
    private var words: Words {
        let photos = "사진 \(ids.count.photoCountText)"
        return switch form.target.action {
        case .trash: Words(
            doing: "\(photos) 삭제하는 중", uncertain: "삭제됐는지", nothing: "아무것도 삭제하지", more: "더 삭제하지",
            failed: "\(photos)을 삭제하지"
        )
        case .days: Words(
            doing: "\(photos) 날짜를 바꾸는 중", uncertain: "날짜가 바뀌었는지", nothing: "아무 날짜도 바꾸지", more: "더 날짜를 바꾸지",
            failed: "\(photos)의 날짜를 바꾸지"
        )
        default: Words(
            doing: "\(photos) 옮기는 중", uncertain: "옮겨졌는지", nothing: "아무것도 옮기지", more: "더 옮기지",
            failed: "\(photos)을 옮기지"
        )
        }
    }

    private struct Words {
        let doing: String
        let uncertain: String
        let nothing: String
        let more: String
        let failed: String
    }

    /// "사진 2장 옮기는 중"
    var progressMessage: String { words.doing }

    /// 보내지 못한 까닭. 다시 하기 전에 할 일이 있거나(새로 불러오기, 남은 변경) 더 바꿀 사진이 없으면(묶음이 달라짐) 그 글을 그대로 쓴다.
    /// 시트의 "다시 확인해 주세요"는 시트가 닫혀 쓸 수 없어, 사진이 달라져 멈춘 것은 짧은 글로 바꾼다. 다시 고르면 새 장 수로 확인받는다.
    var failureMessage: String {
        let words = words
        if form.isUncertain { return "\(words.uncertain) 확인하지 못했어요" }
        if form.isPartlyChanged { return "사진 일부가 이미 바뀌어 있어 \(words.more) 않았어요" }
        // 다시 읽어 바뀐 것을 알면(`BatchForm.settle`) 앞의 실패 글이 남아 있어도 이 글이 먼저다.
        if !form.isConfirming, form.hasPhotosToChange { return "그사이 사진이 바뀌어 \(words.nothing) 않았어요" }
        if form.hasPlainFailure { return "\(words.failed) 못했어요" }
        // 시트의 글은 시트를 닫고 아래 알림을 보라고 한다. 여기는 그 알림과 나란히 떠 있다.
        return switch form.errorMessage {
        case ConfirmedSave.pendingMessage: "앞서 보내지 못한 변경이 남아 있어 보내지 않았어요"
        case ConfirmedSave.outdatedMessage: "그사이 서버의 값이 바뀌어 보내지 않았어요. 새로 불러온 뒤 다시 해 주세요"
        case ConfirmedSave.quietlyOutdatedMessage: "그사이 서버의 값이 바뀌어 보내지 않았어요. 바뀐 값을 확인한 뒤 다시 해 주세요"
        case let message: message ?? ""
        }
    }
}
