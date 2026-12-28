import Foundation
import Observation

/// 휴지통의 폴더 칸을 복구하고 되돌린다. 편집기가 들고 있어 화면을 떠나도 끝까지 보낸다.
///
/// ```
/// 복구 확인 ─restore→ [기다림] ─차례→ restoreTrashedFolder
///     ├─ 성공 ─→ 되돌리기 알림(restored). 들어간 자리와 이름이 달라졌으면 알림에 적는다. 떠 있는 화면이 다시 읽는다
///     └─ 실패 ─→ 알림에 이유. 답을 못 받았으면 같은 변경 id로 "다시 복구"(서버가 두 번 복구하지 않는다)
/// ```
///
/// 폴더 지우기(`FolderDeleter`)처럼 누르면 바로 화면을 놓아 주고, 잠깐 안에 끝나지 않으면 "복구하는 중"을 보인다(소유자 결정 2026-12-28).
@MainActor @Observable
final class TrashFolderRestorer {
    struct Request: Identifiable {
        let cell: TrashFolderCell
        /// 다시 시도도 같은 id로 보낸다. 앞의 시도가 저장됐어도 서버가 두 번 복구하지 않는다.
        let changeId: PhotoChange.ID
        /// 한 번에 확인받은 칸끼리 같은 값이다. 되돌리기 알림 하나로 함께 알리고 함께 되돌린다.
        let batchId: PhotoChange.ID
        var id: PhotoChange.ID { changeId }
    }

    struct Failure: Identifiable {
        enum Reason: Equatable {
            /// 서버에 닿지 못했거나 답을 못 받았다. 복구됐을 수도 있다.
            case unknown
            /// 그사이 칸의 사진이나 폴더 수가 달라졌다. 휴지통을 다시 읽어 새 수를 보인다.
            case countsChanged
            /// 칸이 이미 휴지통에 없다(다른 기기가 복구했거나 뺐다).
            case gone
            /// 칸에 완전히 지우는 중인 사진이 있다.
            case purging
            case other
        }

        let request: Request
        let reason: Reason
        var id: PhotoChange.ID { request.id }
    }

    /// 복구했고 아직 되돌리지 않은 것. 마지막에 확인받은 묶음(`latestBatch`)을 되돌리기 알림으로 보인다.
    struct Done: Identifiable {
        let cell: TrashFolderCell
        let batchId: PhotoChange.ID
        let restore: TrashedFolderRestore
        /// 원래 위 폴더가 없어 다른 자리로 갔으면 그 자리의 이름. 맨 위로 갔거나 원래 자리면 nil이다.
        let newParentName: String?
        var id: PhotoChange.ID { restore.id }
    }

    private(set) var waiting: [Request] = []
    private(set) var failures: [Failure] = []
    private(set) var restored: [Done] = []
    /// 보내기가 잠깐 안에 끝나지 않았다. 줄이 빌 때까지 "복구하는 중"을 보인다.
    private(set) var isSlow = false

    private var undoCounts: [PhotoChange.ID: Int] = [:]
    @ObservationIgnored private var draining: Task<Void, Never>?
    private let repository: any PhotoRepository
    /// 폴더 목록을 읽는 화면이 다시 읽게 알린다(`FolderDeleter.changeCount`).
    private let deleter: FolderDeleter
    private let progressDelay: Duration

    init(repository: any PhotoRepository, deleter: FolderDeleter, progressDelay: Duration = .milliseconds(400)) {
        self.repository = repository
        self.deleter = deleter
        self.progressDelay = progressDelay
    }

    /// 확인받은 칸을 줄 끝에 넣는다. 같은 칸을 두 번 넣지 않는다.
    func restore(_ cells: [TrashFolderCell]) {
        let batchId = PhotoChange.newId()
        for cell in cells where !isSending(cell.id) {
            enqueue(Request(cell: cell, changeId: PhotoChange.newId(), batchId: batchId))
        }
    }

    /// 마지막에 확인받은 묶음에서 복구한 칸. 앞 칸에서 자리나 이름이 바뀐 것도 알림에 적으려고 묶음째 준다.
    var latestBatch: [Done] {
        guard let batchId = restored.last?.batchId else { return [] }
        return restored.filter { $0.batchId == batchId }
    }

    func retry(_ failure: Failure) {
        failures.removeAll { $0.id == failure.id }
        guard !isSending(failure.request.cell.id) else { return }
        enqueue(failure.request)
    }

    func close(_ failure: Failure) { failures.removeAll { $0.id == failure.id } }

    /// 되돌리기 알림이 사라지면 앞의 것도 함께 잊는다. 하나만 지우면 지난 알림이 다시 나온다.
    func expire(batch batchId: PhotoChange.ID) {
        if restored.last?.batchId == batchId { restored = [] }
    }

    /// 묶음에서 아직 되돌리지 않은 칸을 차례로 되돌린다. 중간에 막히면 앞 칸은 되돌린 채로 멈추고, 다시 시도는 남은 칸만 보낸다.
    /// 서버가 한 칸의 장 수를 다르게 주면 남은 칸을 합친 수로 알린다. 확인 창도 그 합을 보인다.
    /// 앞 칸을 되돌린 뒤 막히면 "하나도"가 아니라 되돌린 칸과 남은 칸을 나눠 알린다(`PartlyUndone`).
    func undo(batch batchId: PhotoChange.ID) async throws {
        var undone: [Done] = []
        for done in restored where done.batchId == batchId {
            do {
                try await undo(done)
                undone.append(done)
            } catch is FolderDeleter.UndoCountChanged {
                throw FolderDeleter.UndoCountChanged(photoCount: photoCount(of: restored.filter { $0.batchId == batchId }))
            } catch {
                guard !undone.isEmpty else { throw error }
                let rest = restored.filter { $0.batchId == batchId }
                throw PartlyUndone(done: Self.subject(undone, isRest: false), rest: Self.subject(rest, isRest: true), error: error)
            }
        }
    }

    /// "2026.10 제주 폴더는", "폴더 2개는", "나머지 폴더 2개는"
    private static func subject(_ cells: [Done], isRest: Bool) -> String {
        if cells.count == 1, let cell = cells.first { return "\(cell.cell.folder.name) 폴더는" }
        return (isRest ? "나머지 " : "") + "폴더 \(cells.count.countText)개는"
    }

    /// 사진이 둘 이상이면 꺼낸 장 수를 확인받는다. 서버가 다른 장 수를 주면 그 수를 남기고 다시 시도가 그 수로 보낸다.
    /// 되돌린 뒤 답만 잃고 다시 누르면 서버는 `already_undone`이다. 되돌려진 것이라 같은 정리를 한다.
    func undo(_ done: Done) async throws {
        let count = photoCount(of: done)
        do {
            _ = try await repository.undoChange(id: done.id, confirmedCount: count > 1 ? count : nil)
        } catch PhotoRepositoryError.alreadyUndone {
            // 앞서 보낸 되돌리기가 저장됐다.
        } catch PhotoRepositoryError.confirmationRequired(let targetCount) {
            undoCounts[done.id] = targetCount
            throw FolderDeleter.UndoCountChanged(photoCount: targetCount)
        }
        undoCounts[done.id] = nil
        restored.removeAll { $0.id == done.id }
        deleter.foldersChanged()
    }

    func photoCount(of done: Done) -> Int { undoCounts[done.id] ?? done.restore.photoCount }

    func photoCount(of batch: [Done]) -> Int { batch.reduce(0) { $0 + photoCount(of: $1) } }

    func isSending(_ folderId: Folder.ID) -> Bool { waiting.contains { $0.cell.id == folderId } }

    /// 큐가 빌 때까지 기다린다. 시험에서 쓴다.
    func untilIdle() async { await draining?.value }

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
        let cell = request.cell
        do {
            let restore = try await repository.restoreTrashedFolder(cell.id, confirmed: cell.counts, changeId: request.changeId)
            // 앞서 되돌린 요청을 다시 보낸 답이면 칸은 다시 휴지통에 있다.
            if !restore.isUndone {
                deleter.forget(cell.folder.changeId)
                let parentName = await parentName(of: restore, from: cell)
                restored.append(Done(cell: cell, batchId: request.batchId, restore: restore, newParentName: parentName))
            }
        } catch {
            failures.append(Failure(request: request, reason: Self.reason(error)))
        }
        deleter.foldersChanged()
    }

    /// 버릴 때의 위 폴더가 아닌 곳에 들어갔으면 그 폴더의 이름. 이름을 읽지 못하면 "그 위 폴더"로 말한다(`Done.summary`).
    private func parentName(of restore: TrashedFolderRestore, from cell: TrashFolderCell) async -> String? {
        guard let parentId = restore.parentId, parentId != cell.folder.parentId else { return nil }
        return try? await repository.folders().first { $0.id == parentId }?.name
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
}

// MARK: 글

extension TrashFolderRestorer.Done {
    /// "2026.10 제주 폴더를 복구했어요". 들어간 자리나 이름이 버릴 때와 다르면 그 까닭과 함께 적는다.
    /// 이미 완전히 지운 사진이 있으면 그 수도 적는다. 돌아오지 않은 사진을 모르고 넘어가지 않게 한다.
    var summary: String {
        let folder = cell.folder
        let isMoved = restore.parentId != folder.parentId
        let isRenamed = restore.name != folder.name
        var text: String
        if !isMoved, !isRenamed {
            text = "\(folder.name) 폴더를 복구했어요"
        } else {
            let place = isMoved ? (restore.parentId == nil ? "맨 위에" : "\(newParentName ?? "그 위") 폴더 안에") : nil
            let name = isRenamed ? "\(restore.name) 이름으로" : nil
            let reason = isMoved ? "원래 위 폴더가 없어" : "같은 이름이 있어"
            text = "\(reason) \(folder.name) 폴더를 \([place, name].compactMap(\.self).joined(separator: " ")) 복구했어요"
        }
        if restore.purgedCount > 0 { text += ". 사진 \(restore.purgedCount.photoCountText)은 이미 완전히 지워졌어요" }
        return text
    }

    /// 버릴 때와 같은 자리, 같은 이름으로 돌아왔고 이미 지워진 사진도 없다. 여러 칸을 알릴 때 이런 칸은 따로 적지 않는다.
    var isPlain: Bool {
        restore.parentId == cell.folder.parentId && restore.name == cell.folder.name && restore.purgedCount == 0
    }
}

extension [TrashFolderRestorer.Done] {
    /// 한 칸이면 그 칸의 글. 여러 칸이면 "폴더 3개를 복구했어요" 아래에 자리, 이름이 바뀌었거나 사진이 지워진 칸을 한 줄씩 적는다.
    var summary: String {
        guard count > 1 else { return first?.summary ?? "" }
        return (["폴더 \(count.countText)개를 복구했어요"] + filter { !$0.isPlain }.map(\.summary)).joined(separator: "\n")
    }

    /// 묶음의 칸을 모두 되돌린다. 확인받는 장 수는 칸마다 합친 수다.
    @MainActor
    func undoPrompt(in restorer: TrashFolderRestorer) -> UndoPrompt {
        let photoCount = restorer.photoCount(of: self)
        let folders = count == 1 ? "\(self[0].restore.name) 폴더" : "폴더 \(count.countText)개"
        let target = photoCount > 0 ? "\(folders)와 사진 \(photoCount.photoCountText)을" : "\(folders)를"
        let cells = map(\.cell)
        let batchId = first?.batchId ?? ""
        return UndoPrompt(
            title: "복구 되돌리기",
            detail: "\(target) 다시 휴지통으로 보내요. 남은 날은 30일부터 다시 세요",
            count: photoCount,
            laterChange: "다시 휴지통으로 보낸",
            laterFolderChange: "복구한 폴더의 이름이나 자리를 바꿨거나 그 안에 폴더나 사진을 넣어서",
            fileName: { photoId in cells.lazy.flatMap(\.photos).first { $0.id == photoId }?.photo.fileName }
        ) { try await restorer.undo(batch: batchId) }
    }
}

extension TrashFolderRestorer.Failure {
    var message: String {
        let name = request.cell.folder.name
        return switch reason {
        case .unknown: "\(name) 폴더를 복구했는지 확인하지 못했어요"
        case .countsChanged: "그사이 \(name) 폴더 안이 바뀌어 복구하지 않았어요. 휴지통에서 다시 확인해 주세요"
        case .gone: "\(name) 폴더는 이미 휴지통에 없어요"
        case .purging: "완전히 지우는 중인 사진이 있어 \(name) 폴더를 복구하지 않았어요"
        case .other: "\(name) 폴더를 복구하지 못했어요"
        }
    }
}
