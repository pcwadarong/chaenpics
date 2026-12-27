import SwiftUI

/// "새 사진으로 저장"을 큐에 넣고, 올라간 결과를 화면 아래 캡슐로 알린다(docs/PHOTO_EDIT.md 5절).
/// 그린 파일과 진행 상태는 업로드 큐가 들고 있어서, 앱이 꺼졌다 켜져도 이어 올리고 결과를 다시 보인다.
@MainActor @Observable
final class EditCopies {
    /// 사본을 들고 올리는 곳. 서버 빌드는 업로드 큐, 목데이터 빌드는 흉내 낸 큐다.
    protocol Backend: Sendable {
        /// `folder`의 파일을 큐로 옮기고 올리기 시작한다.
        func add(_ copy: EditCopy, from folder: URL) async throws
        func copies() async throws -> [EditCopy]
        func retry(_ id: EditCopy.ID) async throws
        /// 끝난 사본만 치운다.
        func remove(_ id: EditCopy.ID) async throws
    }

    private(set) var copies: [EditCopy] = []
    /// 이번에 닫은 알림. 끝나지 않은 사본의 알림은 닫아도 큐에 남고, 앱을 다시 켜면 다시 보인다.
    private var closed: Set<Notice.ID> = []
    private let repository: any PhotoRepository
    private let backend: any Backend
    /// 새 사진이 기록되면 목록을 다시 받게 한다.
    private let onSaved: @MainActor () -> Void

    init(repository: any PhotoRepository, backend: any Backend, onSaved: @escaping @MainActor () -> Void = {}) {
        self.repository = repository
        self.backend = backend
        self.onSaved = onSaved
    }

    /// 그리는 동안 파일을 두는 곳. 큐에 넣으면 큐 폴더로 옮겨 간다. 켤 때마다 새 폴더라,
    /// 지난번에 그리다 앱이 꺼져 남은 파일을 지금 그리는 것과 가려 지울 수 있다(`removeLeftovers`).
    nonisolated static let workRoot = URL.temporaryDirectory.appending(path: "edit-copies", directoryHint: .isDirectory)
    nonisolated static let workDirectory = workRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    /// 지난번까지 그리다 남은 폴더를 지운다. 48MP면 한 장에 수십 MB라 iOS가 tmp를 비울 때까지 두지 않는다.
    /// 이번에 켠 뒤의 폴더는 그리는 중일 수 있어 남기고, 큐에 넣은 파일은 큐 폴더에 있어 여기 없다. 여러 번 불러도 같다.
    nonisolated static func removeLeftovers(in root: URL = workRoot, keeping current: URL = workDirectory) {
        let kept = current.lastPathComponent
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name != kept {
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }

    /// 서버 빌드는 업로드 큐로, 목데이터 빌드는 흉내 낸 큐로 올린다. 올릴 곳이 없으면 nil이라 편집 화면이 고르기를 보이지 않는다.
    static func live(repository: any PhotoRepository, onSaved: @escaping @MainActor () -> Void) -> EditCopies? {
        Task.detached(priority: .utility) { removeLeftovers() }
        if let center = UploadCenter.shared {
            return EditCopies(repository: repository, backend: QueueCopies(center: center), onSaved: onSaved)
        }
        guard repository is MockPhotoRepository else { return nil }
        return EditCopies(repository: repository, backend: MockCopies(), onSaved: onSaved)
    }

    var hasPending: Bool { copies.contains(where: \.isPending) }

    /// 편집 화면이 들어올 때의 사진 id로만 부른다. 그 사이 사진 화면이 넘어갔어도 다른 사진에 저장하지 않는다.
    /// 바탕 사진은 다시 읽어 폴더, 날짜 같은 값을 지금 값으로 옮기고, 태그도 지금 붙은 것을 옮긴다. 바탕 사진에는 아무것도 쓰지 않는다.
    /// 동영상은 `localOriginal`(편집 화면이 받아 둔 원본)로 만들고, 내보내는 동안 `progress`로 진행을 알린다. 취소하면 만들던 파일을 지우고 큐에 넣지 않는다.
    func save(
        _ edit: PhotoEdit, of basePhotoId: Photo.ID, localOriginal: URL? = nil,
        progress: @escaping @Sendable (Double?) -> Void = { _ in }
    ) async throws {
        guard let base = try await repository.photosToExport([basePhotoId]).first(where: { $0.id == basePhotoId }) else {
            throw EditCopyError.baseGone
        }
        let tagIds = try await repository.photoTags().filter { $0.photoId == basePhotoId }.map(\.tagId).sorted()
        let saveId = UUID().uuidString.lowercased()
        let made = base.editsAsVideo
            ? try await VideoEditCopyMaker.make(
                base: base, edit: edit, tagIds: tagIds, saveId: saveId, originals: repository, localOriginal: localOriginal,
                in: Self.workDirectory, progress: progress
            )
            : try await EditCopyMaker.make(
                base: base, edit: edit, tagIds: tagIds, saveId: saveId, originals: repository, in: Self.workDirectory
            )
        // 다 만든 뒤 취소됐으면 큐에 넣지 않는다. 사용자는 취소를 눌렀다.
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: made.folder)
            throw CancellationError()
        }
        do {
            try await backend.add(made.copy, from: made.folder)
        } catch {
            try? FileManager.default.removeItem(at: made.folder)
            throw error
        }
        await refresh()
    }

    func refresh() async {
        guard let next = try? await backend.copies() else { return }
        let wasSaved = Set(copies.filter(\.isSaved).map(\.id))
        copies = next
        if next.contains(where: { $0.isSaved && !wasSaved.contains($0.id) }) { onSaved() }
    }

    /// 올라가는 사본이 있는 동안 큐를 따라 읽는다. 큐는 백그라운드 세션이 끝낸 결과로도 바뀌어 직접 알 수 없다.
    func watch(every interval: Duration = .seconds(1)) async {
        await refresh()
        while hasPending, !Task.isCancelled {
            try? await Task.sleep(for: interval)
            await refresh()
        }
    }

    // MARK: 알림

    /// 사본 하나의 지금 상태를 알리는 캡슐.
    struct Notice: Identifiable, Equatable {
        /// 상태가 바뀌면 새 알림이 되어 다시 읽어 주고 처음부터 센다.
        struct ID: Hashable { let copyId: EditCopy.ID; let state: EditCopy.State }
        enum Action: Equatable { case close, retry }

        let id: ID
        let message: String
        let action: Action
        /// 저절로 사라진다(`NoticeLifetime`). 저장하지 못했거나 결과를 알려야 하는 것은 닫을 때까지 남는다.
        let expires: Bool
    }

    var notices: [Notice] {
        copies.compactMap { copy in
            let notice = Self.notice(for: copy)
            return closed.contains(notice.id) ? nil : notice
        }
    }

    static func notice(for copy: EditCopy) -> Notice {
        let id = Notice.ID(copyId: copy.id, state: copy.state)
        let thing = [.video, .screenRecording].contains(copy.photo.kind) ? "동영상" : "사진"
        switch copy.state {
        case .prepared, .recorded:
            return Notice(id: id, message: "새 \(thing)으로 저장하는 중이에요", action: .close, expires: true)
        case .saved:
            var parts = ["새 \(thing)으로 저장했어요"]
            if copy.tagsDropped { parts.append("없어진 태그는 빼고 옮겼어요") }
            if let lost = copy.hdr?.lostMessage { parts.append(lost) }
            return Notice(id: id, message: parts.joined(separator: ". "), action: .close, expires: true)
        case .existing(_, let inTrash):
            return Notice(id: id, message: inTrash ? "휴지통에 같은 \(thing)이 있어요" : "이미 같은 \(thing)이 있어요", action: .close, expires: false)
        case .failed:
            return Notice(id: id, message: "새 \(thing)을 올리지 못했어요", action: .retry, expires: false)
        case .filesLost:
            return Notice(id: id, message: "새 \(thing) 파일을 찾지 못해 저장하지 않았어요. 다시 편집해 주세요", action: .close, expires: false)
        }
    }

    /// 알림을 치운다. 끝난 사본은 큐에서도 치우고, 아직 올라가는 사본은 그대로 올린다.
    func close(_ notice: Notice) {
        closed.insert(notice.id)
        guard copies.first(where: { $0.id == notice.id.copyId })?.isFinished == true else { return }
        Task {
            try? await backend.remove(notice.id.copyId)
            await refresh()
        }
    }

    func retry(_ notice: Notice) {
        Task {
            try? await backend.retry(notice.id.copyId)
            await watch()
        }
    }
}

extension EditedImageFile.HDR {
    /// 새 사진에 HDR 밝기가 빠졌다는 글. 빠지지 않았으면 nil이다.
    var lostMessage: String? {
        switch self {
        case .none, .kept: nil
        case .droppedByColor: "색을 보정해서 HDR 밝기는 빠졌어요"
        case .notWritten: "HDR 밝기는 옮기지 못했어요"
        }
    }
}

extension EditCopy {
    fileprivate var isSaved: Bool { if case .saved = state { true } else { false } }
}

/// 업로드 큐에 넣고 `UploadCenter`가 올린다. 큐에 넣은 뒤에는 앱이 꺼져도 다음에 켤 때나 백그라운드 세션이 깨울 때 이어 간다.
private struct QueueCopies: EditCopies.Backend {
    let center: UploadCenter

    func add(_ copy: EditCopy, from folder: URL) async throws {
        let queue = await center.queue
        try await queue.open()
        try await queue.addCopy(copy, from: folder)
        await center.resume()
    }

    func copies() async throws -> [EditCopy] {
        let queue = await center.queue
        try await queue.open()
        return await queue.copies
    }

    func retry(_ id: EditCopy.ID) async throws {
        if try await center.queue.retryCopy(id) { await center.resume() }
    }

    func remove(_ id: EditCopy.ID) async throws {
        try await center.queue.removeCopy(id)
    }
}

/// 목데이터 빌드에는 올릴 서버가 없다. 받은 사본을 잠깐 뒤 저장된 것으로 바꿔 화면의 흐름만 보인다. 파일은 바로 지운다.
private actor MockCopies: EditCopies.Backend {
    private var stored: [EditCopy] = []

    func add(_ copy: EditCopy, from folder: URL) async throws {
        try? FileManager.default.removeItem(at: folder)
        stored.append(copy)
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            finish(copy.id)
        }
    }

    private func finish(_ id: EditCopy.ID) {
        guard let index = stored.firstIndex(where: { $0.id == id }) else { return }
        stored[index].tagBatches = []
        stored[index].state = .saved(photoId: "mock-copy-\(id.prefix(8))")
    }

    func copies() -> [EditCopy] { stored }
    func retry(_ id: EditCopy.ID) {}
    func remove(_ id: EditCopy.ID) { stored.removeAll { $0.id == id && $0.isFinished } }
}

/// 사본마다 지금 상태를 탭 막대 위에 알린다. 앱 어디서 저장했든 같은 자리에 보인다.
struct EditCopyNotices: View {
    let copies: EditCopies

    var body: some View {
        VStack(spacing: 0) {
            ForEach(copies.notices) { notice in
                row(notice).id(notice.id)
            }
        }
        // 올라가는 사본이 생기면 따라 읽기 시작하고, 다 끝나면 멈춘다.
        .task(id: copies.hasPending) { await copies.watch() }
    }

    @ViewBuilder
    private func row(_ notice: EditCopies.Notice) -> some View {
        let close = { copies.close(notice) }
        switch notice.action {
        case .close where notice.expires:
            TimedNotice(id: notice.id, message: notice.message, buttonTitle: "확인", action: close, dismiss: close)
        case .close:
            SaveNotice(message: notice.message, buttonTitle: "확인", action: close)
        case .retry:
            SaveNotice(message: notice.message, buttonTitle: "다시 시도", action: { copies.retry(notice) }, close: close)
        }
    }
}
