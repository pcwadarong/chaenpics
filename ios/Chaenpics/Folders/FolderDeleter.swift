import Foundation
import Observation

/// 폴더 지우기를 고르고 보내고 되돌린다. 편집기가 들고 있어 화면을 떠나도 끝까지 보낸다.
///
/// ```
/// 메뉴 "폴더 지우기" ─choose→ 받아 둔 목록으로 센다
///     ├─ 빈 폴더 ─→ 묻지 않고 send(.remove)
///     └─ 아니면 ─→ 고르기 시트(choosing) ─고름→ send(mode)
/// send ─→ [기다림] ─차례→ deleteFolder
///     ├─ 성공 ─→ 되돌리기 알림(deletions), 그 안의 화면을 닫고(goneFolderIds) 떠 있는 화면이 다시 읽는다(changeCount)
///     └─ 실패 ─→ 알림에 이유. 수가 달라졌으면 "다시 보기"로 새 수의 시트, 답을 못 받았으면 같은 변경 id로 "다시 시도"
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
    /// 지웠고 되돌리지 않은 폴더(휴지통으로 보낸 것은 하위 폴더까지). 그 안에 있던 화면을 닫는다.
    private(set) var goneFolderIds: Set<Folder.ID> = []
    /// 지우거나 되돌릴 때마다 는다. 떠 있는 화면이 다시 읽는다(`LoadsModifier`). 답에 사진이 없어 화면마다 고칠 값이 없다.
    private(set) var changeCount = 0

    @ObservationIgnored private var draining: Task<Void, Never>?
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

    func close(_ failure: Failure) { failures.removeAll { $0.id == failure.id } }

    /// 되돌리기 알림이 사라지면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func expire(_ id: PhotoChange.ID) {
        if deletions.last?.id == id { deletions = [] }
    }

    /// 사진이 둘 이상이면 옮기거나 버린 장 수를 확인받는다(서버 `confirmed_count`).
    func undo(_ done: Done) async throws {
        let count = done.deletion.photoCount
        _ = try await repository.undoChange(id: done.deletion.id, confirmedCount: count > 1 ? count : nil)
        deletions.removeAll { $0.id == done.id }
        goneFolderIds.subtract(done.plan.goneFolderIds(done.deletion.mode))
        changeCount += 1
    }

    /// 큐가 빌 때까지 기다린다. 시험에서 쓴다.
    func untilIdle() async { await draining?.value }

    func isSending(_ folderId: Folder.ID) -> Bool { waiting.contains { $0.plan.folder.id == folderId } }

    private func enqueue(_ request: Request) {
        waiting.append(request)
        guard draining == nil else { return }
        draining = Task { await drain() }
    }

    private func drain() async {
        let progress = Task { [progressDelay] in
            try? await Task.sleep(for: progressDelay)
            if !Task.isCancelled { isSlow = true }
        }
        while let request = waiting.first {
            await deliver(request)
            waiting.removeFirst()
        }
        progress.cancel()
        isSlow = false
        draining = nil
    }

    private func deliver(_ request: Request) async {
        let plan = request.plan
        do {
            let deletion = try await repository.deleteFolder(
                plan.folder.id, mode: request.mode, confirmed: plan.counts(for: request.mode), changeId: request.changeId
            )
            // 앞서 되돌린 요청을 다시 보낸 답이면 폴더는 그대로다.
            if !deletion.isUndone {
                deletions.append(Done(deletion: deletion, plan: plan))
                goneFolderIds.formUnion(plan.goneFolderIds(request.mode))
            }
        } catch {
            failures.append(Failure(request: request, reason: Self.reason(error)))
        }
        changeCount += 1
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
