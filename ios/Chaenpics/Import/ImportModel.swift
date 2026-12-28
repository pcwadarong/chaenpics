import Foundation

/// 가져오기 화면과 폴더 홈의 "새 사진" 알림이 함께 쓴다. 사진 앱에서 고른 사진을 업로드 큐에 넣고, 큐의 상태를 읽어 보여 준다.
///
/// 큐는 `UploadCenter.shared.queue` 하나뿐이다. 여기서 새로 만들면 같은 `queue.json`을 둘이 덮어쓴다.
/// 가져오기는 사용자가 누를 때만 한다(#15 소유자 결정). 앱을 열 때는 새 사진 수만 센다.
@MainActor
@Observable
final class ImportModel {
    /// 무엇을 가져올지 고르는 방법.
    enum Source: Hashable, CaseIterable {
        case new, period, picked

        var title: String {
            switch self {
            case .new: "새 사진"
            case .period: "기간"
            case .picked: "직접 고르기"
            }
        }
    }

    /// 고른 범위의 사진. `fresh`만 큐에 넣는다.
    struct Candidates: Equatable {
        let total: Int
        /// 서버에도 큐에도 없는 사진. 찍은 순서.
        let fresh: [LibraryAsset]
    }

    /// 서버가 가진 사진. 새 사진을 셀 때와 큐를 돌릴 때 쓰는 범위가 다르다.
    struct ServerPhotos: Sendable {
        /// 큐가 꺼내지 않고 건너뛸 사진(휴지통은 빼고). 휴지통의 사진과 같은 사진은 다시 올려 `recorded(inTrash)`로 남겨야
        /// 30일 뒤 서버에서 지워질 사진을 백업된 것으로 보지 않는다.
        var known = KnownOriginals()
        /// 휴지통에 있는 사진의 사진 앱 id. 일부러 버린 사진이라 새 사진으로 세지 않는다.
        var trashedAssetIds: Set<LibraryAsset.ID> = []
    }

    /// 확인 시트에 보일 것. 확인하면 센 그 사진을 그대로 넣는다. 그사이 사진 앱이 바뀌어도 더 넣지 않는다.
    struct Confirmation: Identifiable {
        let id = UUID()
        let assets: [LibraryAsset]
        var estimatedBytes: Int { assets.reduce(0) { $0 + $1.estimatedBytes } }
    }

    let library: any PhotoLibrarySource
    let queue: UploadQueue
    /// 서버 목록. 받지 못하면 nil이다.
    private let server: @MainActor () async -> ServerPhotos?
    /// 큐를 돌린다(`UploadCenter.resume`).
    private let resume: @MainActor (KnownOriginals) -> Void
    /// 사진 앱에서 지우기. 없으면 지우기를 보이지 않는다.
    private let deletion: LibraryDeletionTools?
    /// 필름 스캔의 롤 번호, 필름 종류, 폴더를 미리 채울 서버 목록. 받지 못하면 nil이다.
    private let filmLibrary: @MainActor () async -> FilmImportForm.Library?

    private(set) var access: LibraryAccess?
    private(set) var items: [UploadItem] = []
    /// 큐 저장 파일을 읽지 못했다. 어디까지 올렸는지 모르니 넣기를 막는다(`UploadQueue.QueueError.storeDamaged`).
    private(set) var isStoreDamaged = false
    /// 사진 앱 전체에서 아직 가져오지 않은 사진. 세기 전이거나 사진 앱을 읽을 수 없으면 nil이다.
    private(set) var newPhotos: Candidates?
    private(set) var periodPhotos: Candidates?
    private(set) var pickedPhotos: Candidates?
    /// 방금 한 일의 결과. 화면 아래에 한 줄로 보인다.
    private(set) var notice: String?
    private(set) var isAdding = false
    /// 서버 목록을 받지 못해 새 사진을 셀 수 없다. 이미 올린 사진까지 새 사진으로 세게 되니 수를 보이지 않는다.
    private(set) var isServerUnknown = false
    /// 방금 넣은 사진. 알림이 떠 있는 동안 되돌릴 수 있다.
    private(set) var lastAdded: [UploadItem.ID] = []
    /// 새 사진 중 필름 스캔으로 보이는 묶음. 들어온 순서다.
    private(set) var filmScans: [FilmScanBatch] = []
    /// 한 번 읽은 사진의 파일 이름과 EXIF. 새 사진을 다시 셀 때마다 파일을 다시 열지 않는다. 앱을 끄면 잊는다.
    private var filmScanItems: [LibraryAsset.ID: FilmScanBatch.Item] = [:]
    /// 마지막으로 센 기간과 고른 사진. 넣거나 되돌린 뒤 그 수를 다시 센다.
    private var periodRange: DateInterval?
    private var pickedRange: [LibraryAsset.ID]?
    /// 세기 종류마다 마지막으로 시작한 요청의 번호. 늦게 온 옛 답이나 취소된 세기가 결과를 덮지 않게 한다.
    private var latestCount: [CountKind: Int] = [:]
    /// 세기 종류마다 결과를 쓴 요청의 번호. 새 사진은 이보다 나중에 시작한 요청이면 쓴다.
    private var writtenCount: [CountKind: Int] = [:]
    private enum CountKind { case new, period, picked }
    /// 지난 묶음이 다 끝났다. 다음에 올릴 차례가 생기면(새로 넣기, 다시 시도) 새 묶음으로 센다.
    private var isBatchFinished = false
    /// 이번에 올리기 시작한 사진. 진행률은 이 묶음 안에서 센다. 큐에는 지난 기록이 다 남아 있어 전체로 세면 늘 거의 끝으로 보인다.
    private(set) var batch: Set<UploadItem.ID> = []
    /// 넣을 때 "올린 뒤 사진 앱에서 지우기"를 켠 사진. 모두 끝나면 지우기 시트를 연다. 앱을 끄면 잊는다.
    private(set) var deleteAfterUpload: Set<UploadItem.ID> = []

    init(
        library: any PhotoLibrarySource, queue: UploadQueue,
        server: @escaping @MainActor () async -> ServerPhotos?, resume: @escaping @MainActor (KnownOriginals) -> Void,
        deletion: LibraryDeletionTools? = nil,
        filmLibrary: @escaping @MainActor () async -> FilmImportForm.Library? = { nil }
    ) {
        self.library = library
        self.queue = queue
        self.server = server
        self.resume = resume
        self.deletion = deletion
        self.filmLibrary = filmLibrary
    }

    /// 서버를 쓰는 빌드에만 있다. 목데이터 빌드에는 올릴 곳이 없다.
    static func live(repository: any PhotoRepository) -> ImportModel? {
        guard let center = UploadCenter.shared else { return nil }
        return ImportModel(
            library: PhotoKitLibrary(), queue: center.queue,
            server: {
                guard let photos = try? await repository.allPhotos(), let trashed = try? await repository.knownTrashedPhotos() else { return nil }
                return ServerPhotos(known: KnownOriginals(photos: photos), trashedAssetIds: Set(trashed.compactMap(\.photo.sourceAssetId)))
            },
            resume: { center.resume(known: $0) },
            deletion: (repository as? HTTPPhotoRepository).flatMap { repository in
                guard Self.allowsLibraryDeletion(isLocalBuild: Build.isLocal, isSimulator: Build.isSimulator) else { return nil }
                return LibraryDeletionTools(eraser: PhotoKitEraser()) { try await Self.deletionServer(repository) }
            },
            filmLibrary: {
                guard let photos = try? await repository.allPhotos(), let folders = try? await repository.folders(),
                      let inboxId = try? await repository.inboxFolderId()
                else { return nil }
                return FilmImportForm.Library(photos: photos, folders: folders, inboxId: inboxId)
            }
        )
    }

    /// 사진 앱 지우기를 보일지. Local 빌드는 시뮬레이터에서만 보인다.
    /// Local 빌드의 서버는 맥의 로컬 서버라 다시 켜면 비고, 맥에서 "Designed for iPhone"으로 돌리거나 기기에서 중계로 붙으면
    /// 그 서버를 믿고 실제 보관함을 지우게 된다. 시뮬레이터의 사진 앱에는 시험용 사진만 있다.
    nonisolated static func allowsLibraryDeletion(isLocalBuild: Bool, isSimulator: Bool) -> Bool {
        !isLocalBuild || isSimulator
    }

    /// 지울 사진을 가를 서버 목록. 받아 둔 목록이 아니라 서버의 지금 목록이고, 받지 못하면 던져 지우지 않는다.
    static func deletionServer(_ repository: HTTPPhotoRepository) async throws -> LibraryDeletionTarget.Server {
        let library = try await repository.library.reload()
        // 휴지통에 넣거나 라이브를 껐는데 답을 못 받은 변경. 서버 목록에는 아직 반영되지 않았다.
        // 다시 보내려고 쉬는 중인 변경도 넣는다. 곧 보내져 휴지통에 들어가거나 30일 뒤 영상이 지워질 수 있다.
        let unanswered = try await repository.sender.unanswered().filter { $0.method == .post }
        func photoIds(_ path: String) -> Set<Photo.ID> {
            unanswered.filter { $0.path == path }.reduce(into: []) { $0.formUnion($1.photoIds) }
        }
        return LibraryDeletionTarget.Server(
            photos: library.photos, trashedAssetIds: Set(library.trashed.compactMap(\.photo.sourceAssetId))
        )
        .trashing(photoIds("/photos/trash"))
        .turningLiveOff(photoIds("/photos/live-off"))
    }

    var summary: UploadSummary { UploadSummary(items) }

    /// 이번 묶음에서 끝난 장 수와 전체.
    var progress: (done: Int, total: Int) {
        // 묶음에서 치운 사진은 세지 않는다.
        let inBatch = items.filter { batch.contains($0.id) }
        return (inBatch.filter { !$0.isPending }.count, inBatch.count)
    }

    var failedItems: [UploadItem] { items.filter { if case .failed = $0.state { true } else { false } } }
    var stoppedItems: [UploadItem] { items.filter { if case .notUploadable = $0.state { true } else { false } } }

    var canAdd: Bool { !isStoreDamaged && !isAdding && access?.canRead == true }

    // MARK: 읽기

    /// 화면을 열 때와 앱이 앞으로 올 때. 권한은 묻지 않는다. 이미 허용했을 때만 새 사진을 센다.
    func load() async {
        access = await library.access()
        await refresh()
        await countNew()
    }

    /// 큐를 다시 읽는다. 열지 못하면 넣기를 막고 그대로 둔다.
    func refresh() async {
        do {
            try await queue.open()
            isStoreDamaged = false
        } catch {
            isStoreDamaged = true
            return
        }
        apply(await queue.items)
    }

    /// 화면이 떠 있는 동안 큐를 따라 읽는다. 큐는 백그라운드 세션이 끝낸 결과로도 바뀌어 화면이 직접 알 수 없다.
    func watch(every interval: Duration = .seconds(1)) async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: interval)
        }
    }

    func requestAccess() async {
        access = await library.requestAccess()
        await countNew()
    }

    func countNew() async {
        guard access?.canRead == true else {
            latestCount[.new, default: 0] += 1
            writtenCount[.new] = latestCount[.new]
            newPhotos = nil
            filmScans = []
            return
        }
        await count(.new, into: \.newPhotos) { try await self.library.assets(takenIn: Self.allTime) }
        await detectFilmScans()
    }

    /// 새 사진에서 필름 스캔 묶음을 찾는다. 들어온 시각으로 먼저 거른 사진만 파일을 열어 본다.
    /// 라이브 포토, 스크린샷, 동영상은 사진 앱의 종류로 미리 뺀다.
    private func detectFilmScans() async {
        guard let fresh = newPhotos?.fresh else {
            filmScans = []
            return
        }
        let stills = fresh.filter { $0.kind == .photo && $0.takenAt != nil }
        let possible = FilmScanBatch.possibleIds(stills.map { ($0.id, $0.takenAt!) })
        let unread = stills.filter { possible.contains($0.id) && filmScanItems[$0.id] == nil }
        if !unread.isEmpty {
            let read: [FilmScanBatch.Item]
            do {
                read = try await library.filmScanItems(of: unread)
            } catch {
                // 옛 묶음을 남기면 이미 큐에 넣은 사진이 든 카드가 보이고, 카드와 시트의 장 수가 달라진다.
                if !Task.isCancelled { filmScans = [] }
                return
            }
            guard !Task.isCancelled else { return }
            for item in read { filmScanItems[item.id] = item }
        }
        filmScans = FilmScanBatch.detected(in: stills.compactMap { possible.contains($0.id) ? filmScanItems[$0.id] : nil })
    }

    /// 묶음을 가져오기 전에 정할 것. 롤 번호와 필름 종류를 채우려고 서버 목록을 새로 받는다.
    func filmImportForm(for batch: FilmScanBatch) async -> FilmImportForm {
        FilmImportForm(batch: batch, assets: newPhotos?.fresh ?? [], library: await filmLibrary())
    }

    func countPeriod(_ period: DateInterval) async {
        if periodRange != period { forgetPeriod() }
        periodRange = period
        await count(.period, into: \.periodPhotos) { try await self.library.assets(takenIn: period) }
    }

    func countPicked(_ ids: [LibraryAsset.ID]) async {
        if pickedRange != ids { forgetPicked() }
        pickedRange = ids
        guard !ids.isEmpty else {
            latestCount[.picked, default: 0] += 1
            return
        }
        await count(.picked, into: \.pickedPhotos) { try await self.library.assets(ids: ids) }
    }

    /// 기간을 바꾼 그 자리에서 부른다. 새로 세는 동안 옛 결과로 가져오기를 누르면 고르지 않은 사진이 들어간다.
    func forgetPeriod() { periodPhotos = nil }

    /// 고른 사진을 바꾼 그 자리에서 부른다. `forgetPeriod`와 같은 까닭이다.
    func forgetPicked() { pickedPhotos = nil }

    /// 취소된 세기(세는 중에 화면을 나감)는 아무것도 쓰지 않는다.
    /// 홈 배너가 같은 `newPhotos`를 보고 있어서, 취소를 "새 사진 없음"으로 쓰면 알림이 사라진다.
    /// 기간과 고른 사진은 마지막으로 시작한 세기만 쓴다. 범위가 바뀌었으니 앞선 답은 고르지 않은 사진이다.
    /// 새 사진은 범위가 늘 같아서, 이미 쓴 답보다 나중에 시작한 세기면 쓴다. 마지막 세기만 쓰면, 켠 직후 홈이 세는 사이
    /// 가져오기 화면을 열었다 바로 나갈 때 화면의 세기는 취소되고 홈의 세기는 마지막이 아니어서 배너가 뜨지 않는다.
    private func count(
        _ kind: CountKind, into result: ReferenceWritableKeyPath<ImportModel, Candidates?>,
        _ read: () async throws -> [LibraryAsset]
    ) async {
        latestCount[kind, default: 0] += 1
        let request = latestCount[kind, default: 0]
        let counted = await candidates(read)
        guard !Task.isCancelled else { return }
        let isNewer = kind == .new ? request > writtenCount[kind, default: 0] : request == latestCount[kind]
        guard isNewer else { return }
        writtenCount[kind] = request
        isServerUnknown = counted.isServerUnknown
        self[keyPath: result] = counted.candidates
    }

    /// 서버에도(휴지통 포함) 큐에도 없는 사진만 남긴다. 서버에 있는지는 사진 앱 id로만 본다. 해시는 꺼내 봐야 알아서 큐가 본다.
    /// 서버 목록을 받지 못하면 세지 않는다.
    private func candidates(_ read: () async throws -> [LibraryAsset]) async -> (candidates: Candidates?, isServerUnknown: Bool) {
        guard let server = await server() else { return (nil, true) }
        guard let assets = try? await read() else { return (nil, false) }
        let queued = Set(items.map(\.id))
        return (Candidates(total: assets.count, fresh: assets.filter {
            !server.known.contains(assetId: $0.id) && !server.trashedAssetIds.contains($0.id) && !queued.contains($0.id)
        }), false)
    }

    /// 사진 앱이 아는 모든 때. `PhotoKitLibrary`는 찍은 시각이 없는 사진을 주지 않는다.
    static let allTime = DateInterval(start: .distantPast, end: .distantFuture)

    /// 고른 두 날을 포함하는 기간. 날은 폰의 달력으로 나눈다. 사진 앱의 찍은 시각은 시차가 없는 시각이라 이 폰의 하루와 견준다.
    static func period(from first: Date, to last: Date, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.startOfDay(for: min(first, last))
        let lastDay = calendar.startOfDay(for: max(first, last))
        let end = calendar.date(byAdding: .day, value: 1, to: lastDay) ?? lastDay
        return DateInterval(start: start, end: end)
    }

    // MARK: 넣기

    /// 확인 시트를 띄울 것. 넣을 사진이 없으면 nil이다.
    func confirmation(for candidates: Candidates?) -> Confirmation? {
        guard let fresh = candidates?.fresh, !fresh.isEmpty else { return nil }
        return Confirmation(assets: fresh)
    }

    /// 확인한 사진을 그대로 큐에 넣고 돌린다. 다시 세지 않는다. 확인한 수와 넣는 수가 달라지면 안 된다.
    /// `deleteAfterUpload`면 이번에 넣은 사진이 모두 끝난 뒤 사진 앱에서 지우기 시트를 연다. 지우는 건 그 시트에서 눌러야 한다.
    func importConfirmed(_ confirmation: Confirmation, deleteAfterUpload: Bool = false) async {
        await importAssets(confirmation.assets, deleteAfterUpload: deleteAfterUpload)
    }

    /// 필름 사진은 롤 정보와 함께, 빼낸 사진은 일반 사진으로 넣는다. 시트에서 누른 "가져오기"가 장 수 확인이다.
    func importFilm(_ plan: FilmImportForm.Plan, deleteAfterUpload: Bool = false) async {
        await importAssets(plan.assets, film: plan.filmInfo, deleteAfterUpload: deleteAfterUpload)
    }

    private func importAssets(
        _ assets: [LibraryAsset], film: [LibraryAsset.ID: FilmScanInfo] = [:], deleteAfterUpload: Bool
    ) async {
        guard canAdd else { return }
        isAdding = true
        defer { isAdding = false }
        await add(assets, film: film)
        if deleteAfterUpload { self.deleteAfterUpload.formUnion(lastAdded) }
        await countNew()
        await countPeriodAndPickedAgain()
    }

    /// 넣은 뒤 화면에 보이던 다른 수도 맞춘다.
    private func countPeriodAndPickedAgain() async {
        if let periodRange { await countPeriod(periodRange) }
        if let pickedRange { await countPicked(pickedRange) }
    }

    private func add(_ assets: [LibraryAsset], film: [LibraryAsset.ID: FilmScanInfo] = [:]) async {
        let before = Set(items.map(\.id))
        do {
            try await queue.open()
            let added = try await queue.add(assets, film: film)
            say(added == 0 ? "새로 가져올 사진이 없어요" : "\(added.photoCountText)을 올릴 차례에 넣었어요")
            lastAdded = assets.map(\.id).filter { !before.contains($0) }
        } catch {
            say("올릴 차례에 넣지 못했어요. 폰 저장 공간을 확인해 주세요")
        }
        await refresh()
        resume(await server()?.known ?? KnownOriginals())
    }

    /// 방금 넣은 사진 중 아직 올리기 시작하지 않은 것을 뺀다. 올리기 시작한 사진은 그대로 올린다.
    func undoAdd() async {
        let ids = lastAdded
        guard !ids.isEmpty else { return }
        do {
            let removed = try await queue.cancel(ids)
            let kept = ids.count - removed
            say(kept == 0
                ? "\(removed.photoCountText)을 넣기 전으로 돌렸어요"
                : "\(removed.photoCountText)을 넣기 전으로 돌렸어요. \(kept.photoCountText)은 이미 올리기 시작해서 그대로 올려요")
        } catch {
            say("되돌리지 못했어요")
        }
        await refresh()
        await countNew()
        await countPeriodAndPickedAgain()
    }

    /// 알림을 바꾼다. 되돌리기는 넣은 바로 그 알림에서만 한다.
    private func say(_ message: String?) {
        notice = message
        lastAdded = []
    }

    func dismissNotice() { say(nil) }

    // MARK: 다시 시도

    func retryFailed() async {
        do {
            let count = try await queue.retryFailed()
            say(count == 0 ? nil : "\(count.photoCountText)을 다시 올려요")
        } catch {
            say("다시 올리지 못했어요")
        }
        await refresh()
        resume(await server()?.known ?? KnownOriginals())
    }

    func retryStopped(_ id: UploadItem.ID) async {
        do {
            if try await queue.retryStopped(id) { say("다시 올려 볼게요") }
        } catch {
            say("다시 올리지 못했어요")
        }
        await refresh()
        resume(await server()?.known ?? KnownOriginals())
    }

    /// 사진 앱의 사진은 그대로다. 큐에서 빠지니 새 사진으로 다시 센다. 묶음의 한 장이 서버에 있으면 다시 세지 않는다.
    func remove(_ id: UploadItem.ID) async {
        do {
            if try await queue.remove(id) { say("목록에서 치웠어요. 사진 앱의 사진은 그대로예요") }
        } catch {
            say("목록에서 치우지 못했어요")
        }
        await refresh()
        await countNew()
        await countPeriodAndPickedAgain()
    }

    // MARK: 사진 앱에서 지우기

    var canDeleteFromLibrary: Bool { deletion != nil }

    /// 큐의 모든 사진을 보고, 서버에 원본이 있다고 확인한 사진만 지운다. 올리는 중이거나 실패한 사진은 시트에서 빠진 수로만 보인다.
    func deletionForm() -> DeleteFromLibraryForm? { deletionForm(for: items.map(\.id)) }

    /// "올린 뒤 사진 앱에서 지우기"를 켜고 넣은 사진이 모두 올리기를 마쳤다(실패도 마친 것으로 본다).
    var isDeletionPromptReady: Bool {
        let marked = items.filter { deleteAfterUpload.contains($0.id) }
        return !marked.isEmpty && marked.allSatisfy { !$0.isPending }
    }

    /// 켜고 넣은 사진으로 지우기 시트를 만들고 표시를 지운다. 한 번만 묻는다.
    func takeDeletionPrompt() -> DeleteFromLibraryForm? {
        guard isDeletionPromptReady else { return nil }
        let ids = items.map(\.id).filter(deleteAfterUpload.contains)
        deleteAfterUpload = []
        return deletionForm(for: ids)
    }

    private func deletionForm(for ids: [UploadItem.ID]) -> DeleteFromLibraryForm? {
        guard let deletion, !ids.isEmpty else { return nil }
        return DeleteFromLibraryForm(ids: ids, library: library, queue: queue, tools: deletion)
    }

    // MARK: 묶음

    /// 지난 묶음이 다 끝난 뒤 올릴 차례가 생기면 새 묶음을 연다. 아직 도는 중이면 더한다.
    /// 다시 시도한 사진은 이미 지난 묶음에 있어서, 들어 있는지로 가리면 끝난 묶음에 붙어 "2장 중 1장"이 된다.
    private func apply(_ items: [UploadItem]) {
        self.items = items
        // 되돌리거나 치워 큐에서 빠진 사진은 지울지 묻지 않는다.
        deleteAfterUpload.formIntersection(items.map(\.id))
        let pending = Set(items.filter(\.isPending).map(\.id))
        if isBatchFinished {
            guard !pending.isEmpty else { return }
            batch = pending
        } else {
            batch.formUnion(pending)
        }
        isBatchFinished = !batch.isEmpty && items.allSatisfy { !batch.contains($0.id) || !$0.isPending }
    }
}

extension LibraryAsset {
    /// 확인 시트에 "약"을 붙여 보이는 크기. 사진 앱은 파일 크기를 공개 API로 주지 않고, 파일마다 열어 보면 수천 장에서 느리다.
    /// 아이폰 기본 설정(HEIC, HEVC)으로 찍은 파일의 대략값이다. 사진은 화소당 0.25바이트(1,200만 화소 약 3MB),
    /// 라이브 포토는 짧은 영상 약 2MB를 더하고, 영상은 긴 변이 4K면 초당 6MB, 1080p면 2.2MB, 그 아래는 1MB로 본다.
    var estimatedBytes: Int {
        switch kind {
        case .video, .screenRecording:
            let seconds = duration.map { Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18 } ?? 0
            let longSide = max(width, height)
            let perSecond = longSide >= 3_840 ? 6_000_000.0 : longSide >= 1_920 ? 2_200_000.0 : 1_000_000.0
            return Int(seconds * perSecond)
        case .live:
            return width * height / 4 + 2_000_000
        default:
            return width * height / 4
        }
    }
}
