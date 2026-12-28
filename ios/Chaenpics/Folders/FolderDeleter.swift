import Foundation
import Observation

/// 폴더 지우기를 고르고 보내고 되돌린다. 편집기가 들고 있어 화면을 떠나도 끝까지 보낸다.
///
/// ```
/// 메뉴 "폴더 지우기" ─choose→ 받아 둔 목록으로 센다
///     ├─ 빈 폴더 ─→ 묻지 않고 send(.remove)
///     └─ 아니면 ─→ 고르기 시트(choosing) ─고름→ send(mode)
/// send ─→ [기다림] ─차례→ deleteFolder
///     ├─ 성공 ─→ 되돌리기 알림(deletions), 그 안의 화면을 닫고(justGone) 떠 있는 화면이 다시 읽는다(changeCount)
///     └─ 실패 ─→ 알림에 이유. 수가 달라졌으면 "다시 보기"로 새 수의 시트, 답을 못 받았으면 같은 변경 id로 "확인"
///                 답을 못 받은 알림을 닫으면 unsettled에 두고, 다음에 서버에서 새 폴더 목록을 받으면 정리한다(settle)
/// ```
///
/// 시트는 고르면 바로 닫힌다. 보내는 동안 화면은 그대로 쓰고, 잠깐 안에 끝나지 않으면 "폴더 지우는 중"을 보인다(소유자 결정 2026-12-28).
@MainActor @Observable
final class FolderDeleter {
    struct Request: Identifiable {
        let plan: FolderDeletePlan
        let mode: FolderDeleteMode
        /// 다시 시도도 같은 id로 보낸다. 앞의 시도가 저장됐어도 서버가 두 번 지우지 않는다.
        let changeId: PhotoChange.ID
        var id: PhotoChange.ID { changeId }
    }

    struct Failure: Identifiable {
        enum Reason: Equatable {
            /// 서버에 닿지 못했거나 답을 못 받았다. 지워졌을 수도 있다.
            case unknown
            /// 그사이 폴더 안이 바뀌었다. 지금 수로 다시 확인받는다.
            case countsChanged
            /// 이미 없는 폴더다.
            case gone
            /// 휴지통으로 보낼 사진 중 완전히 지우는 중인 것이 있다. 다시 시도해도 같다.
            case purging
            /// 시트에 보일 수를 세지 못했다. 아무것도 보내지 않았다.
            case notCounted
            case other
        }

        let request: Request
        let reason: Reason
        var id: PhotoChange.ID { request.id }
    }

    /// 이번에 지운 폴더. 바뀔 때마다 그 안에 있던 화면을 닫는다. 지난번에 지운 폴더를 다른 기기나 휴지통에서
    /// 되살려 보고 있을 때 다음 지우기가 그 화면까지 닫지 않게, 쌓지 않고 이번 것만 둔다.
    struct Gone: Equatable {
        let serial: Int
        let folderIds: Set<Folder.ID>
    }

    /// 되돌리려는 사이 서버의 장 수가 달라졌다. 다시 시도하면 이 수로 확인받아 보낸다.
    struct UndoCountChanged: Error {
        let photoCount: Int
    }

    /// 지웠고 아직 되돌리지 않은 것. 마지막 것을 되돌리기 알림으로 보인다.
    struct Done: Identifiable {
        let deletion: FolderDeletion
        let plan: FolderDeletePlan
        var id: PhotoChange.ID { deletion.id }
    }

    /// 고르기 시트에 띄울 폴더.
    var choosing: FolderDeletePlan?
    private(set) var waiting: [Request] = []
    private(set) var failures: [Failure] = []
    private(set) var deletions: [Done] = []
    /// 보내기가 잠깐 안에 끝나지 않았다. 줄이 빌 때까지 "폴더 지우는 중"을 보인다.
    private(set) var isSlow = false
    /// 이번 줄에서 지운 폴더(휴지통으로 보낸 것은 하위 폴더까지). 연달아 끝나면 화면이 바뀜을 한 번만 볼 수 있어,
    /// 줄이 빌 때까지 앞에 지운 것을 함께 담는다. 새 줄은 비우고 시작해 그 전에 지운 뒤 되살아난 폴더는 닫지 않는다.
    private(set) var justGone = Gone(serial: 0, folderIds: [])
    /// 답을 못 받은 채 알림을 닫은 요청. 폴더만 지운 것은 알림 말고 되돌릴 길이 없어 버리지 않는다.
    private(set) var unsettled: [Request] = []
    /// 지우거나 되돌릴 때마다 는다. 떠 있는 화면이 다시 읽는다(`LoadsModifier`). 답에 사진이 없어 화면마다 고칠 값이 없다.
    private(set) var changeCount = 0

    /// 되돌리기가 `confirmation_required`로 받은 새 장 수. 다시 시도는 이 수로 보내고, 되돌리기 알림의 설명과 버튼도 이 수를 쓴다.
    private var undoCounts: [PhotoChange.ID: Int] = [:]
    @ObservationIgnored private var isSettling = false
    /// 닫은 알림을 정리하려고 다시 보낸 것. 실패해도 알림, "지우는 중", 다시 읽기를 띄우지 않는다.
    @ObservationIgnored private var quietIds: Set<PhotoChange.ID> = []
    @ObservationIgnored private var draining: Task<Void, Never>?
    /// 이번 줄에서 지운 폴더를 지우기마다 모은다(`justGone`). 줄이 끝나기 전에 되돌리거나 휴지통에서 복구한 지우기는 빼서,
    /// 다음 지우기가 되살아난 폴더의 화면을 닫지 않는다.
    @ObservationIgnored private var goneInLine: [PhotoChange.ID: Set<Folder.ID>] = [:]
    private let repository: any PhotoRepository
    private let progressDelay: Duration

    init(repository: any PhotoRepository, progressDelay: Duration = .milliseconds(400)) {
        self.repository = repository
        self.progressDelay = progressDelay
    }

    /// 받아 둔 목록으로 세어 시트를 띄운다. 빈 폴더는 묻지 않고 바로 지운다. 이미 보내는 폴더면 아무것도 하지 않는다.
    func choose(_ folder: Folder) async {
        guard !isSending(folder.id) else { return }
        guard let plan = try? await plan(for: folder) else {
            let unread = FolderDeletePlan(folder: folder, folders: [folder], photos: [])
            failures.append(Failure(request: Request(plan: unread, mode: .remove, changeId: PhotoChange.newId()), reason: .notCounted))
            return
        }
        if plan.isEmpty {
            send(plan, mode: .remove)
        } else {
            choosing = plan
        }
    }

    /// 시트에서 고른 것을 줄 끝에 넣고 시트를 닫는다. 같은 폴더를 두 번 넣지 않는다.
    func send(_ plan: FolderDeletePlan, mode: FolderDeleteMode) {
        if choosing?.id == plan.id { choosing = nil }
        guard !isSending(plan.folder.id) else { return }
        enqueue(Request(plan: plan, mode: mode, changeId: PhotoChange.newId()))
    }

    func retry(_ failure: Failure) {
        failures.removeAll { $0.id == failure.id }
        guard !isSending(failure.request.plan.folder.id) else { return }
        enqueue(failure.request)
    }

    /// 수가 달라졌거나 세지 못한 것은 같은 요청을 다시 보내지 않고 지금 수로 시트를 다시 띄운다.
    func reopen(_ failure: Failure) async {
        failures.removeAll { $0.id == failure.id }
        await choose(failure.request.plan.folder)
    }

    func close(_ failure: Failure) {
        failures.removeAll { $0.id == failure.id }
        if failure.reason == .unknown { unsettled.append(failure.request) }
    }

    /// 답을 못 받은 채 닫은 요청을 서버에서 새로 받은 폴더 목록으로 정리한다. 폴더가 없으면 지워진 것이라 같은 변경 id로
    /// 다시 보내 서버가 첫 답을 주게 하고 되돌리기 알림을 띄운다. 폴더가 그대로면 지워지지 않은 것이라 잊는다.
    /// 폴더가 있을 때 다시 보내면 사용자가 닫은 뒤에 지우게 되어, 없을 때만 보낸다.
    /// 받아 둔 목록밖에 없으면(서버에 닿지 못함) 아무것도 정하지 않고 그대로 둔다. 옛 목록에는 지운 폴더가 남아 있을 수 있고,
    /// 그 목록으로 보내면 실패 → 다시 읽기 → 또 보내기가 인터넷이 없는 동안 끝없이 돈다.
    func settle() async {
        guard !unsettled.isEmpty, !isSettling else { return }
        isSettling = true
        defer { isSettling = false }
        guard let live = await repository.serverFolderIds() else { return }
        let requests = unsettled
        unsettled = []
        for request in requests where !live.contains(request.plan.folder.id) && !isSending(request.plan.folder.id) {
            enqueue(request, quietly: true)
        }
    }

    /// 되돌리기 알림이 사라지면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func expire(_ id: PhotoChange.ID) {
        if deletions.last?.id == id { deletions = [] }
    }

    /// 사진이 둘 이상이면 옮기거나 버린 장 수를 확인받는다(서버 `confirmed_count`).
    /// 서버가 다른 장 수를 주면(`confirmation_required`) 그 수를 남기고 `UndoCountChanged`로 알린다. 다시 시도가 그 수로 보낸다.
    /// 되돌린 뒤 답만 잃고 다시 누르면 서버는 `already_undone`이다. 되돌려진 것이라 같은 정리를 한다.
    func undo(_ done: Done) async throws {
        let count = photoCount(of: done)
        do {
            _ = try await repository.undoChange(id: done.deletion.id, confirmedCount: count > 1 ? count : nil)
        } catch PhotoRepositoryError.alreadyUndone {
            // 앞서 보낸 되돌리기가 저장됐다. 아래 정리를 그대로 한다.
        } catch PhotoRepositoryError.confirmationRequired(let targetCount) {
            undoCounts[done.id] = targetCount
            throw UndoCountChanged(photoCount: targetCount)
        }
        undoCounts[done.id] = nil
        goneInLine[done.id] = nil
        deletions.removeAll { $0.id == done.id }
        changeCount += 1
    }

    /// 되돌릴 때 확인받을 장 수. 서버가 새 수를 줬으면 그 수다.
    func photoCount(of done: Done) -> Int { undoCounts[done.id] ?? done.deletion.photoCount }

    /// 다른 곳(옮기기)에서 폴더가 이미 없다는 답을 받았다. 떠 있는 화면이 폴더 목록을 다시 읽는다.
    func folderWentMissing() { changeCount += 1 }

    /// 휴지통의 폴더 칸을 복구했거나 그것을 되돌렸다(`TrashFolderRestorer`). 답에 사진이 없어 떠 있는 화면이 모두 다시 읽는다.
    func foldersChanged() { changeCount += 1 }

    /// 휴지통으로 보낸 것을 휴지통의 폴더 칸에서 복구했다. 그 지우기의 되돌리기 알림을 내리고, 줄이 아직 돌면 닫을 폴더에서 뺀다.
    /// 남겨 두면 되돌리기 알림 둘이 겹치고, 이미 꺼낸 폴더를 "휴지통에서 꺼내요"로 또 되돌리게 된다.
    func forget(_ id: PhotoChange.ID) {
        goneInLine[id] = nil
        deletions.removeAll { $0.id == id }
        undoCounts[id] = nil
    }

    /// 큐가 빌 때까지 기다린다. 시험에서 쓴다.
    func untilIdle() async { await draining?.value }

    func isSending(_ folderId: Folder.ID) -> Bool { waiting.contains { $0.plan.folder.id == folderId } }

    private func enqueue(_ request: Request, quietly: Bool = false) {
        if quietly { quietIds.insert(request.id) }
        waiting.append(request)
        guard draining == nil else { return }
        draining = Task { await drain() }
    }

    private func drain() async {
        let progress = Task { [progressDelay] in
            try? await Task.sleep(for: progressDelay)
            // 닫은 알림을 정리하는 것만 가는 중이면 사용자가 기다리는 일이 아니다.
            if !Task.isCancelled, waiting.contains(where: { !quietIds.contains($0.id) }) { isSlow = true }
        }
        goneInLine = [:]
        while let request = waiting.first {
            if let folderIds = await deliver(request) {
                goneInLine[request.changeId] = folderIds
                justGone = Gone(serial: justGone.serial + 1, folderIds: goneInLine.values.reduce(into: []) { $0.formUnion($1) })
            }
            waiting.removeFirst()
        }
        progress.cancel()
        isSlow = false
        draining = nil
    }

    /// 지웠으면 닫을 폴더를 돌려준다.
    private func deliver(_ request: Request) async -> Set<Folder.ID>? {
        let plan = request.plan
        let isQuiet = quietIds.contains(request.id)
        defer { quietIds.remove(request.id) }
        do {
            let deletion = try await repository.deleteFolder(
                plan.folder.id, mode: request.mode, confirmed: plan.counts(for: request.mode), changeId: request.changeId
            )
            // 앞서 되돌린 요청을 다시 보낸 답이면 폴더는 그대로다.
            changeCount += 1
            guard !deletion.isUndone else { return nil }
            deletions.append(Done(deletion: deletion, plan: plan))
            return plan.goneFolderIds(request.mode)
        } catch {
            let reason = Self.reason(error)
            guard !isQuiet else {
                // 또 닿지 못했으면 다음에 새 목록을 받을 때 다시 본다. 다시 읽기를 부르지 않는다. 부르면 그 읽기가 또 settle을 부른다.
                if reason == .unknown { unsettled.append(request) }
                return nil
            }
            failures.append(Failure(request: request, reason: reason))
            changeCount += 1
            return nil
        }
    }

    private static func reason(_ error: any Error) -> Failure.Reason {
        switch error {
        case PhotoRepositoryError.folderCountsChanged: .countsChanged
        case PhotoRepositoryError.folderNotFound: .gone
        case PhotoRepositoryError.photoPurging: .purging
        case let error where error.isUnreachable || error is URLError: .unknown
        default: .other
        }
    }

    private func plan(for folder: Folder) async throws -> FolderDeletePlan {
        try await SnapshotRead.together { [repository] in
            async let folders = repository.folders()
            async let photos = repository.allPhotos()
            let current = try await folders
            // 그사이 다른 기기에서 이름이 바뀌었으면 받아 둔 목록의 이름을 쓴다.
            return try await FolderDeletePlan(
                folder: current.first { $0.id == folder.id } ?? folder, folders: current, photos: photos
            )
        }
    }
}

extension FolderDeletePlan {
    /// 지운 뒤 없어지는 폴더. 폴더만 지우면 하위 폴더는 위로 올라가 남는다.
    func goneFolderIds(_ mode: FolderDeleteMode) -> Set<Folder.ID> {
        mode == .remove ? [folder.id] : trashedFolderIds
    }
}
