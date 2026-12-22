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

    let library: any PhotoLibrarySource
    let queue: UploadQueue
    /// 서버에 이미 있는 사진(휴지통은 빼고). 읽지 못하면 비어 있어도 된다. 서버가 해시로 다시 걸러 겹쳐 올리지 않는다.
    private let known: @MainActor () async -> KnownOriginals
    /// 큐를 돌린다(`UploadCenter.resume`).
    private let resume: @MainActor (KnownOriginals) -> Void

    private(set) var access: LibraryAccess?
    private(set) var items: [UploadItem] = []
    /// 큐 저장 파일을 읽지 못했다. 어디까지 올렸는지 모르니 넣기를 막는다(`UploadQueue.QueueError.storeDamaged`).
    private(set) var isStoreDamaged = false
    /// 사진 앱 전체에서 아직 가져오지 않은 사진. 세기 전이거나 사진 앱을 읽을 수 없으면 nil이다.
    private(set) var newPhotos: Candidates?
    private(set) var periodPhotos: Candidates?
    private(set) var pickedPhotos: Candidates?
    /// 방금 한 일의 결과. 화면 아래에 한 줄로 보인다.
    var notice: String?
    private(set) var isAdding = false
    /// 이번에 올리기 시작한 사진. 진행률은 이 묶음 안에서 센다. 큐에는 지난 기록이 다 남아 있어 전체로 세면 늘 거의 끝으로 보인다.
    private(set) var batch: Set<UploadItem.ID> = []

    init(
        library: any PhotoLibrarySource, queue: UploadQueue,
        known: @escaping @MainActor () async -> KnownOriginals, resume: @escaping @MainActor (KnownOriginals) -> Void
    ) {
        self.library = library
        self.queue = queue
        self.known = known
        self.resume = resume
    }

    /// 서버를 쓰는 빌드에만 있다. 목데이터 빌드에는 올릴 곳이 없다.
    static func live(repository: any PhotoRepository) -> ImportModel? {
        guard let center = UploadCenter.shared else { return nil }
        return ImportModel(
            library: PhotoKitLibrary(), queue: center.queue,
            known: { (try? await repository.allPhotos()).map(KnownOriginals.init(photos:)) ?? KnownOriginals() },
            resume: { center.resume(known: $0) }
        )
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
            newPhotos = nil
            return
        }
        newPhotos = try? await candidates(library.assets(takenIn: Self.allTime))
    }

    func countPeriod(_ period: DateInterval) async {
        periodPhotos = try? await candidates(library.assets(takenIn: period))
    }

    func countPicked(_ ids: [LibraryAsset.ID]) async {
        pickedPhotos = ids.isEmpty ? nil : try? await candidates(library.assets(ids: ids))
    }

    /// 서버에도 큐에도 없는 사진만 남긴다. 서버에 있는지는 사진 앱 id로만 본다. 해시는 꺼내 봐야 알아서 큐가 본다.
    private func candidates(_ assets: [LibraryAsset]) async -> Candidates {
        let known = await known()
        let queued = Set(items.map(\.id))
        return Candidates(total: assets.count, fresh: assets.filter { !known.contains(assetId: $0.id) && !queued.contains($0.id) })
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

    /// 새 사진을 모두 가져온다. 센 뒤에 사진 앱이 바뀌었을 수 있어 넣기 직전에 다시 센다.
    func importNew() async {
        await adding {
            await countNew()
            await add(newPhotos?.fresh ?? [])
        }
        await countNew()
    }

    func importPeriod(_ period: DateInterval) async {
        await adding {
            await countPeriod(period)
            await add(periodPhotos?.fresh ?? [])
        }
        await countPeriod(period)
        await countNew()
    }

    func importPicked(_ ids: [LibraryAsset.ID]) async {
        await adding {
            await countPicked(ids)
            await add(pickedPhotos?.fresh ?? [])
        }
        await countPicked(ids)
        await countNew()
    }

    /// 다시 세는 동안에도 두 번 눌리지 않게 막는다. 같은 사진은 큐가 한 번만 넣지만, 알림이 겹친다.
    private func adding(_ work: () async -> Void) async {
        guard canAdd else { return }
        isAdding = true
        defer { isAdding = false }
        await work()
    }

    private func add(_ assets: [LibraryAsset]) async {
        guard !assets.isEmpty else {
            notice = "새로 가져올 사진이 없어요"
            return
        }
        do {
            let added = try await queue.add(assets)
            notice = "\(added.photoCountText)을 올릴 차례에 넣었어요"
        } catch {
            notice = "올릴 차례에 넣지 못했어요. 폰 저장 공간을 확인해 주세요"
        }
        await refresh()
        resume(await known())
    }

    // MARK: 다시 시도

    func retryFailed() async {
        do {
            let count = try await queue.retryFailed()
            notice = count == 0 ? nil : "\(count.photoCountText)을 다시 올려요"
        } catch {
            notice = "다시 올리지 못했어요"
        }
        await refresh()
        resume(await known())
    }

    func retryStopped(_ id: UploadItem.ID) async {
        do {
            if try await queue.retryStopped(id) { notice = "다시 올려 볼게요" }
        } catch {
            notice = "다시 올리지 못했어요"
        }
        await refresh()
        resume(await known())
    }

    /// 사진 앱의 사진은 그대로다. 큐에서 빠지니 새 사진으로 다시 센다.
    func remove(_ id: UploadItem.ID) async {
        do {
            if try await queue.remove(id) { notice = "목록에서 치웠어요. 사진 앱의 사진은 그대로예요" }
        } catch {
            notice = "목록에서 치우지 못했어요"
        }
        await refresh()
        await countNew()
    }

    // MARK: 묶음

    private func apply(_ items: [UploadItem]) {
        self.items = items
        let pending = Set(items.filter(\.isPending).map(\.id))
        guard !pending.isSubset(of: batch) else { return }
        // 지난 묶음이 다 끝났으면 새 묶음을 연다. 아직 도는 중이면 더한다.
        let isBatchDone = items.allSatisfy { !batch.contains($0.id) || !$0.isPending }
        batch = isBatchDone ? pending : batch.union(pending)
    }
}
