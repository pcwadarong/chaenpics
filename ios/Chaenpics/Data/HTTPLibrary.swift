import Foundation
import os

/// 서버에서 끝까지 받은 목록 전체. 모든 목록이 같은 `revision`일 때만 만들어진다.
/// 다른 목록에 없는 것을 가리키는 항목도 그대로 담아 둔다. 다음에 받으면 가리키는 것이 와서 이어진다.
struct HTTPLibrary: Sendable, Equatable {
    var faces: [Face]
    var hidden: [DismissedSuggestion]
    var dismissed: [DismissedCleanupItem]
    var photoTags: [PhotoTag]
    var memos: [Memo]
    var links: [PhotoLink]
    var similarMembers: [SimilarMember]
    var similarGroups: [SimilarGroup]
    var tags: [Tag]
    var photos: [Photo]
    var trashed: [TrashedPhoto]
    var folders: [Folder]
    let revision: String

    /// 화면에 줄 값. 모르는 사진, 폴더, 태그, 묶음을 가리키는 항목은 지우지 않고 여기서만 뺀다(api/README "목록끼리 시점 맞추기").
    var visible: HTTPLibrary {
        let folderIds = Set(folders.map(\.id))
        let shown = photos.filter { folderIds.contains($0.folderId) }
        let photoIds = Set(shown.map(\.id)).union(trashed.map(\.id))
        let tagIds = Set(tags.map(\.id))
        let groups = similarGroups.filter { photoIds.contains($0.coverPhotoId) }
        let groupIds = Set(groups.map(\.id))

        var visible = self
        visible.photos = shown
        visible.photoTags = photoTags.filter { photoIds.contains($0.photoId) && tagIds.contains($0.tagId) }
        visible.memos = memos.filter { $0.targetKind == .day || photoIds.contains($0.targetId) }
        visible.links = links.filter { photoIds.contains($0.photoId) }
        visible.similarGroups = groups
        visible.dismissed = dismissed.filter { item in
            item.id.kind == .similarGroup ? groupIds.contains(item.id.targetId) : photoIds.contains(item.id.targetId)
        }
        visible.similarMembers = similarMembers.filter { photoIds.contains($0.photoId) && groupIds.contains($0.groupId) }
        // 모르는 사람의 얼굴을 이름 없는 얼굴로 보이면 이미 이름 붙인 얼굴에 또 이름을 붙이게 된다.
        visible.faces = faces.filter { photoIds.contains($0.photoId) && ($0.tagId.map(tagIds.contains) ?? true) }
        visible.folders = folders.map { folder in
            guard let cover = folder.coverPhotoId, !photoIds.contains(cover) else { return folder }
            return Folder(
                id: folder.id, parentId: folder.parentId, name: folder.name, sortOrder: folder.sortOrder,
                coverPhotoId: nil, offlinePinned: folder.offlinePinned, updatedAt: folder.updatedAt, blogUrl: folder.blogUrl
            )
        }
        return visible
    }
}

/// 서버의 목록을 받아 같은 시점의 것으로 맞춘다. 화면이 여러 목록을 한꺼번에 읽어도 받기는 한 번만 한다.
/// 목록 전체는 처음 한 번 받고, 그 뒤로는 `GET /sync`로 토큰 뒤에 바뀐 것만 받아 넣는다(docs/CACHING.md 5-2, 9절 "PR 7에서 정한 것").
/// 바뀐 것을 받는 때는 넷이다. 화면이 나타날 때마다 받지 않는다.
/// - 쓰기의 답이 바뀐 것을 다 담지 못했거나 답을 못 받았다(`needsFetch`). 다음 읽기가 받는다.
/// - 앱이 앞으로 왔다. 그 뒤로 앞에 있는 동안 `changesInterval`마다, 쓰기가 `quietDelay` 동안 없을 때 뒤에서 받는다.
/// - 사용자가 당겨서 새로 고쳤다(`refresh`).
/// - 쓰기 직전에 디스크나 옛 값을 보였는지 확인한다(`confirmCurrent`).
/// 목록 전체는 토큰이 없을 때, 서버가 `full_required`로 답할 때, 답을 읽지 못할 때, 하루가 지났을 때(앞에 있고 데이터 요금이 없는 망에서 뒤에서) 받는다.
/// `/sync`가 없는 옛 서버(404)면 지금처럼 `syncInterval`마다 목록 전체를 받는다.
/// 이 앱이 보내는 쓰기와 받기는 겹치지 않는다(api/README "목록끼리 시점 맞추기"의 "자기 변경과 전체 받기를 겹치지 않게").
/// 받는 중에 쓰면 서버가 409 `list_changed`를 주고, 장마다 쓰기가 끼면 받기가 끝나지 않는다.
/// 그래서 받는 중에 쓰기가 오면 그 받기를 버리고 쓰기를 먼저 보낸 뒤 다시 받는다(`whileWriting`). 버린 받기의 값은 넣지 않는다.
///
/// 끝까지 받은 목록은 디스크(`LibraryCache`)에도 둔다. 켠 뒤 처음 읽기는 디스크의 값을 바로 주고 서버와 맞추는 일은 뒤에서 한다.
/// 서버에 닿지 못하면 받아 둔 값을 준다(메모리에 없으면 디스크).
/// 디스크의 값은 언제 받은 것인지 모른다. 그 값을 본 화면에서 쓰기 전에 서버의 `revision`과 맞는지 확인한다(`confirmCurrent`).
///
/// 얼굴 벡터는 목록에 넣지 않는다. 목록은 벡터 없이(`GET /faces?embedding=0`) 받고, 받기가 끝나면 벡터가 없는 얼굴의 것만
/// 뒤에서 `POST /faces/embeddings`로 받아 디스크의 다른 표에 둔다(`fillVectors`, docs/CACHING.md 5-2 "얼굴 벡터").
/// 벡터는 얼굴을 견줄 때(`comparableFaces`)만 디스크에서 읽는다. 벡터 받기는 목록을 바꾸지 않아 쓰기와 겹쳐도 된다.
actor HTTPLibrarySync {
    private static let log = Logger(subsystem: "com.chaenpics", category: "LibrarySync")
    /// 받는 동안 목록이 바뀌면 처음부터 다시 받는 횟수. 넘으면 전에 받은 것을 그대로 쓰고 다음 읽기에서 다시 한다.
    static let maxAttempts = 3
    /// 쓰기가 받기를 잇달아 버리는 횟수. 넘으면 다음 쓰기는 그 받기가 끝나기를 기다린다.
    /// 장소 이름 채우기처럼 쓰기가 이어지면 받기를 버리기만 해서 화면이 끝내 새 값을 받지 못한다.
    static let maxAbandons = 2

    /// 마지막 전체 받기에서 이만큼 지나면 뒤에서 전체를 받는다. 흐림 점수처럼 `/sync`가 잡지 못하는 값을 맞춘다(5-2).
    static let fullEvery: TimeInterval = 24 * 60 * 60
    /// 서버가 답했는데 바뀐 것 받기가 이만큼 잇달아 실패하면 다음 받기는 전체를 받는다.
    static let maxSyncFailures = 3
    /// `POST /faces/embeddings`가 한 번에 받는 얼굴 수(api/README "인물").
    static let embeddingBatch = 1_000

    private let client: APIClient
    private let cache: LibraryCache?
    /// 끝까지 받은 목록에서 빠진 사진의 작은 썸네일을 지운다.
    private let files: PhotoFileCache?
    /// `/sync`가 없는 옛 서버에서 앱이 앞에 있을 때 목록 전체를 다시 받는 가장 짧은 간격.
    /// 30분이면 하루 16시간 켜 둬도 32번, 1만 6천 장에서 약 245만 줄이라 D1 무료 한도(하루 500만 줄)의 절반이다.
    private let syncInterval: Duration
    /// 앱이 앞에 있을 때 `/sync`로 바뀐 것을 받는 간격. 바뀐 것이 없으면 D1 34줄이라 5분마다 16시간이어도 하루 약 6,500줄이다(9절 "PR 7에서 정한 것").
    private let changesInterval: Duration
    /// 앞으로 왔을 때 이 안에 받았으면 다시 묻지 않는다. 켜자마자 앞으로 온 때 같은 것을 두 번 묻지 않게 한다.
    private let foregroundGap: Duration
    /// 데이터 요금이 드는 망(셀룰러, 개인용 핫스팟, 저데이터 모드)인지. 하루 한 번 전체 받기를 미룬다.
    private let isExpensiveNetwork: @Sendable () -> Bool
    /// 하루 한 번 전체 받기를 재는 벽시계. 앱을 다시 켜도 이어 재려고 디스크에 남기는 값이라 `ContinuousClock`이 아니다.
    private let wallClock: @Sendable () -> Date
    /// 마지막 쓰기 뒤 이만큼 조용해야 뒤에서 받는다. 받는 동안 온 쓰기는 받기가 끝날 때까지 기다린다.
    private let quietDelay: Duration
    /// 지금의 `OutsideWrites.count`. 테스트는 다른 테스트의 올리기에 흔들리지 않게 따로 센다.
    private let outsideWrites: @Sendable () -> Int
    private var received: Received?
    /// `/sync`가 있는 서버인지. 404를 받으면 이번에 켠 동안은 지금처럼 목록 전체를 받는다.
    private var hasSyncRoute = true
    /// `POST /faces/embeddings`가 있는 서버인지. 404를 받으면 이번에 켠 동안은 벡터가 든 목록 전체를 받는다(지금처럼).
    private var hasVectorRoute = true
    /// 이번에 켠 뒤 받았거나 디스크에서 읽은 벡터. 받아 둔 목록의 얼굴 것만 남긴다.
    private var vectors: [Face.ID: [Double]] = [:]
    /// 디스크에 벡터가 있는 얼굴. 벡터가 없는 얼굴이 보일 때 디스크에 다시 묻는다(`fillVectors`).
    private var storedVectorIds: Set<Face.ID> = []
    /// 디스크의 벡터를 `vectors`에 읽었는지. 얼굴을 견줄 때 한 번만 읽는다.
    private var vectorRead: Task<[Face.ID: [Double]], Never>?
    private var isVectorReadDone = false
    /// 벡터가 있다고 했는데 서버가 주지 않은 얼굴(그사이 지웠거나 읽지 못함). 이번에 켠 동안 다시 묻지 않는다. 다음 `/sync`가 그 얼굴을 고친다.
    private var vectorless: Set<Face.ID> = []
    /// 뒤에서 벡터를 받는 일. 하나만 돈다.
    private var vectorFill: Task<Void, Never>?
    /// 로그아웃하거나 로그인이 풀릴 때마다 는다. 그 전에 시작한 벡터 받기의 값은 넣지 않는다.
    private var session = 0
    /// 서버가 답했는데 바뀐 것을 받지 못한 횟수. 받으면 0이다.
    private var syncFailures = 0
    /// 받아 둔 목록이 서버와 다를 수 있다. 다음 읽기가 받는다. 쓰기의 답이 바뀐 것을 다 담지 못했거나, 답을 못 받았거나, 거절됐다.
    private var mustFetch = false
    /// 받은 목록에 들어 있는 `OutsideWrites`. 그 뒤로 올린 사진이 있으면 받은 지 `outsideWriteGap`이 지난 다음 읽기가 받는다.
    private var outsideWritesSeen = 0
    /// 사진을 올리는 동안 다시 받는 가장 짧은 간격. 한 장 기록할 때마다 받으면 올리는 내내 화면 읽기마다 전체를 받는다.
    private let outsideWriteGap: Duration
    /// 간격 때문에 미룬 받기. 올리기가 끝나도 새 사진이 `outsideWriteGap` 안에 보이게 한다.
    private var outsideSync: Task<Void, Never>?
    /// 마지막 전체 받기 뒤 이 앱이 쓴 것. 디스크에도 같은 값을 둔다. nil이면 모른다(받은 적 없음, 적지 않은 옛 캐시).
    private var ownWrites: OwnWrites?
    /// 앱이 앞에 있다. 뒤에서 받기는 이때만 한다.
    private var isActive = false
    private var lastWriteAt: ContinuousClock.Instant?
    private var schedule: Task<Void, Never>?
    /// 뒤에서 받기(`syncWhenDue`)가 지금 받는 중이다. 그 받기가 넣는 자리에서 다시 잡으면 자기 자신을 취소해 화면 알림을 건너뛴다.
    /// 앞으로 왔다 뒤로 가며 바뀐 새 작업의 받기와 섞이지 않게 받기마다 표를 둔다.
    private var scheduleFetch: UUID?
    /// 뒤에서 받기를 끝낸 수. 늘면 떠 있는 화면이 받아 둔 값을 다시 읽는다(`ServerStatusModel.refresh`).
    private(set) var backgroundSyncs = 0
    /// 서버에서 새로 받지 못해 받아 둔 값(디스크나 메모리)을 화면에 줬을 때 그 `revision`. 서버와 같은지 아직 모른다. 확인하면 nil이다.
    private var unconfirmedRevision: String?
    /// 디스크의 값이 서버와 달랐다. 사용자가 화면을 모두 새로 읽을 때까지(`acknowledgeReread`) 쓰기를 막는다.
    /// 읽기 하나로 풀면, 다른 화면이 새로 받은 사이 옛 값을 띄운 화면의 쓰기가 그대로 지나간다.
    private var mustReread = false {
        didSet { if mustReread != oldValue { ServerConnectionNotice.post() } }
    }
    /// 마지막 받기가 서버에 닿지 못했거나 서버가 오류로 답했다. 받아 둔 값이 있으면 그것을 보이는 중이다.
    private var isOffline = false {
        didSet { if isOffline != oldValue { ServerConnectionNotice.post() } }
    }
    /// 마지막 받기가 서버에 닿았는데 거절됐다(401 같은 4xx, 읽지 못한 답). 닿지 못한 것과 알림 문구가 다르다.
    private var isRefused = false {
        didSet { if isRefused != oldValue { ServerConnectionNotice.post() } }
    }
    /// 디스크에서 꺼내기는 한 번만 한다. 같이 들어온 읽기는 그 결과를 기다린다.
    private var restoring: Task<Saved?, Never>?
    /// 지금 받는 것. 받기마다 순번을 달아, 쓰기가 버린 받기(`whileWriting`)가 늦게 끝나도 그 값을 넣지 않는다.
    private var loading: Loading?
    private var loadCount = 0
    /// 서버에서 받는 중인 받기의 순번. 받은 값을 넣기 시작하면 nil이라 쓰기가 더는 버리지 않는다.
    private var fetchingGeneration: Int?
    /// 쓰기가 받기를 잇달아 버린 수. 받기가 끝나면 0이다.
    private var abandonedInARow = 0
    /// 디스크에 쓰고 읽는 일의 줄. 부른 순서대로 한다.
    /// 쓰기는 받은 목록을 디스크에 두는 동안 기다리지 않아서, 받은 목록의 저장과 쓰기의 답이 디스크에서 뒤바뀌지 않게 한다.
    private var diskQueue: Task<Void, Never>?
    /// 켠 뒤 디스크의 값을 먼저 보였는지. `syncing`이면 그 값을 보이며 뒤에서 서버와 맞추는 중이다.
    private var savedFirst = SavedFirst.notTried
    /// 디스크의 값을 먼저 보인 뒤 처음 받은 값이 달라 쓰기를 막았다. 아래 알림 없이 화면을 모두 다시 읽게 한다(`ServerStatusModel.refresh`).
    private var rereadsQuietly = false
    /// 디스크의 값을 먼저 보인 뒤 서버와 맞추는 받기.
    private var savedSync: Task<Void, Never>?
    /// 디스크의 값을 먼저 보여도 되는지. 로그인이 풀린 것을 이미 알면 서버의 답을 기다린다.
    private let showsSavedFirst: @Sendable () -> Bool
    /// `SnapshotRead` 한 번에 준 값. 같은 한 번의 다음 읽기에도 이 값을 준다.
    private var pinned: [ObjectIdentifier: (read: WeakRead, library: HTTPLibrary)] = [:]
    /// 보내는 중인 쓰기 수. 0이 될 때까지 새 받기를 시작하지 않는다.
    private var writing = 0
    private var waitingForWrites: [CheckedContinuation<Void, Never>] = []
    #if DEBUG
    /// 켠 뒤 디스크의 값을 먼저 보이고 시작한 받기가 끝날 때까지 기다린다. 시험에서 쓴다.
    func untilSavedSynced() async { await savedSync?.value }
    /// 뒤에서 얼굴 벡터를 받는 일이 끝날 때까지 기다린다. 시험에서 쓴다.
    func untilVectorsFilled() async { await vectorFill?.value }
    /// 쓰기가 버린 받기 수. 시험에서 쓴다.
    private(set) var abandonedLoads = 0
    /// 받는 중인 것을 같이 기다리러 들어온 읽기 수. 테스트가 합류를 지연 시간 없이 기다릴 때 본다.
    private(set) var joined = 0
    #endif

    init(
        client: APIClient, syncInterval: Duration = .seconds(30 * 60), changesInterval: Duration = .seconds(5 * 60),
        quietDelay: Duration = .seconds(120), foregroundGap: Duration = .seconds(10),
        cache: LibraryCache? = nil, files: PhotoFileCache? = nil,
        outsideWrites: @escaping @Sendable () -> Int = { OutsideWrites.count }, outsideWriteGap: Duration = .seconds(30),
        showsSavedFirst: (@Sendable () -> Bool)? = nil,
        isExpensiveNetwork: @escaping @Sendable () -> Bool = { NetworkCost.isExpensive },
        wallClock: @escaping @Sendable () -> Date = { .now }
    ) {
        self.client = client
        self.changesInterval = changesInterval
        self.foregroundGap = foregroundGap
        self.isExpensiveNetwork = isExpensiveNetwork
        NetworkCost.startWatching()
        self.wallClock = wallClock
        self.showsSavedFirst = showsSavedFirst ?? { [client] in !client.isLoginExpired }
        self.outsideWrites = outsideWrites
        self.outsideWriteGap = outsideWriteGap
        self.syncInterval = syncInterval
        self.quietDelay = quietDelay
        self.cache = cache
        self.files = files
    }

    /// 화면에 줄 값. 받아 둔 것이 없거나 서버와 다를 수 있으면(`needsFetch`) 새로 받는다. `SnapshotRead` 안이면 그 한 번에 처음 준 값을 다시 준다.
    func current() async throws -> HTTPLibrary {
        guard let read = SnapshotRead.current else { return try await latest() }
        let key = ObjectIdentifier(read)
        // 주소는 다시 쓰일 수 있어서, 같은 한 번인지는 남아 있는 참조로 확인한다.
        if let pin = pinned[key], pin.read.value === read { return pin.library }
        let library = try await latest()
        // 기다리는 사이에 같은 한 번의 다른 읽기가 먼저 정했을 수 있다.
        if let pin = pinned[key], pin.read.value === read { return pin.library }
        pinned = pinned.filter { $0.value.read.value != nil }
        pinned[key] = (WeakRead(read), library)
        return library
    }

    /// 서버에서 받지 못하면 받아 둔 값을 준다. 메모리에 없으면 디스크에서 꺼낸다. 둘 다 없으면 받기의 오류를 던진다.
    private func latest() async throws -> HTTPLibrary {
        // 닿지 못한 뒤에는 읽을 때마다 다시 닿아 본다. 그래야 서버가 돌아온 것을 알고 아래 알림을 내린다.
        if let received, !received.isFromDisk, !mustFetch, !isOffline, !isRefused {
            let isUploaded = outsideWritesSeen != outsideWrites()
            if !isUploaded { return received.visible }
            let due = received.at + outsideWriteGap
            if due > .now {
                scheduleOutsideSync(at: due)
                return received.visible
            }
        }
        if let saved = await savedBeforeSync() { return saved }
        // 서버에서 새로 받지 못하고 받아 둔 값을 주면, 그 값이 메모리의 것이어도 언제 받은 것인지 모른다.
        // 디스크의 값처럼 쓰기 앞에서 서버와 맞는지 확인한다.
        var isFallback = false
        do {
            isFallback = try await !join().isFresh
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            // 로그인이 풀렸으면 디스크의 옛 목록을 꺼내지 않는다. 곧 로그인 화면으로 간다.
            if !error.isLoginRefused { await restoreFromDisk() }
            guard received != nil else { throw error }
            isFallback = true
        }
        let received = received!
        if isFallback || received.isFromDisk { unconfirmedRevision = received.library.revision }
        return received.visible
    }

    /// 켠 뒤 처음 읽기면 디스크의 값을 바로 주고, 서버와 맞추는 받기를 뒤에서 시작한다. 맞추는 동안 들어온 읽기도 디스크의 값을 받는다.
    /// 디스크에 없거나, 로그인이 풀린 것을 이미 알거나, 맞추는 받기가 끝났으면 nil이다. 그때는 지금처럼 서버에서 받는다.
    /// 디스크의 값을 본 화면의 쓰기는 `confirmCurrent`가 그 받기를 기다려 서버와 같은지 본다.
    private func savedBeforeSync() async -> HTTPLibrary? {
        if savedFirst == .notTried {
            guard received == nil, cache != nil, showsSavedFirst() else {
                savedFirst = .done
                return nil
            }
            await restoreFromDisk()
            // 기다리는 사이 같이 들어온 다른 읽기가 먼저 정했을 수 있다.
            if savedFirst == .notTried {
                guard let received, received.isFromDisk else {
                    savedFirst = .done
                    return nil
                }
                savedFirst = .syncing
                unconfirmedRevision = received.library.revision
                let shown = received.library
                savedSync = Task { await self.syncAfterShowingSaved(shown) }
            }
        }
        guard savedFirst == .syncing, let received, received.isFromDisk else { return nil }
        return received.visible
    }

    /// 디스크의 값을 먼저 보인 뒤 서버와 맞춘다. 받은 값이 다르면 떠 있는 화면이 받아 둔 값을 다시 읽는다.
    /// 서버에 닿지 못하면 지금처럼 아래 알림이 받아 둔 목록을 보인다고 알리고, 다음 읽기가 다시 닿아 본다.
    private func syncAfterShowingSaved(_ shown: HTTPLibrary) async {
        let fetched = try? await join()
        // 그사이 로그아웃했으면(`endSession`) 다음 로그인이 다시 한다.
        guard savedFirst == .syncing else { return }
        savedFirst = .done
        if let fetched, fetched.library != shown { backgroundSyncs += 1 }
        ServerConnectionNotice.post()
    }

    /// 이번에 켠 뒤로 한 번도 받지 못했을 때만 꺼낸다. 디스크의 값을 서버의 값으로 여기지 않게 표시해 둔다.
    private func restoreFromDisk() async {
        guard received == nil, cache != nil else { return }
        // 목록과 토큰을 디스크의 한 줄에서 같이 꺼낸다. 그 사이에 다른 디스크 일이 끼지 않는다(`onDisk`).
        let task = restoring ?? Task {
            await self.onDisk { cache -> Saved? in
                guard let library = await cache.load() else { return nil }
                return Saved(library: library, sync: await cache.syncPoint())
            } ?? nil
        }
        restoring = task
        guard let saved = await task.value, received == nil else { return }
        received = Received(library: saved.library, at: .now, isWritten: true, isFromDisk: true, sync: saved.sync)
        ownWrites = await onDisk { await $0.ownWrites() } ?? nil
        // 닿지 못했다고 알릴 때는 아직 보일 목록이 없었다. 이제 받아 둔 목록을 보인다고 다시 알린다.
        ServerConnectionNotice.post()
    }

    /// 로그아웃하거나 로그인이 풀려 화면을 버렸다. 받아 둔 목록을 메모리에서 버려, 다음 로그인 앞에 옛 목록이 남지 않게 한다.
    /// 디스크는 그대로다. 다시 로그인하면 켤 때처럼 디스크의 값을 먼저 보이고 서버와 맞춘다.
    func endSession() {
        loading?.task.cancel()
        loading = nil
        fetchingGeneration = nil
        abandonedInARow = 0
        outsideSync?.cancel()
        outsideSync = nil
        received = nil
        restoring = nil
        pinned = [:]
        ownWrites = nil
        unconfirmedRevision = nil
        mustFetch = false
        syncFailures = 0
        savedFirst = .notTried
        savedSync = nil
        rereadsQuietly = false
        mustReread = false
        isOffline = false
        isRefused = false
        forgetVectorsInMemory()
    }

    /// 사용자가 로그아웃했다. 디스크의 얼굴 벡터도 지운다. 얼굴 정보라 남기지 않는다. 목록은 그대로 두어, 다시 로그인하면 벡터만 다시 받는다.
    /// `work`(기기 등록 해제, 네트워크)보다 먼저 지워, 그사이 앱이 꺼져도 남지 않게 한다. 끝난 뒤 한 번 더 지운다.
    /// 받던 것을 버려도 기다리던 읽기가 다시 받는다(`join`). 기다리는 동안 그 받기가 벡터를 다시 쓸 수 있다. 부른 쪽은 이 뒤에 바로 토큰을 지운다.
    /// 화면을 버릴 때의 `endSession`과 어느 쪽이 먼저일지 몰라 여기서도 받던 것을 버린다.
    /// 401로 로그인이 풀린 것은 사용자가 로그아웃한 것이 아니라 부르지 않는다. 그때는 벡터를 남긴다.
    func signOut(around work: @Sendable () async -> Void = {}) async {
        await forgetVectors()
        await work()
        await forgetVectors()
    }

    private func forgetVectors() async {
        endSession()
        _ = await onDisk { await $0.removeFaceVectors() }
    }

    private func forgetVectorsInMemory() {
        session += 1
        vectorFill?.cancel()
        vectorFill = nil
        vectors = [:]
        storedVectorIds = []
        vectorRead = nil
        isVectorReadDone = false
        vectorless = []
    }

    /// 디스크의 일을 줄 끝에 넣고 끝나기를 기다린다. 디스크를 두지 않으면 nil이다.
    private func onDisk<Value: Sendable>(_ work: @escaping @Sendable (LibraryCache) async -> Value) async -> Value? {
        guard let cache else { return nil }
        let previous = diskQueue
        let task = Task {
            await previous?.value
            return await work(cache)
        }
        diskQueue = Task { _ = await task.value }
        return await task.value
    }

    /// 쓰기를 보내기 전에 부른다. 화면이 디스크의 값을 봤으면 서버에서 다시 받아 `revision`이 같을 때만 통과한다.
    /// 다르면 그 화면은 서버보다 오래된 값을 보고 고른 것이라 `LibraryOutdated`를 던진다. 서버에 닿지 못하면 받기의 오류를 던진다.
    /// 둘 다 아무것도 보내지 않았다. 남는 변경 파일도 없다.
    /// 같은 `revision`이면 그 사이에 바뀐 것은 새로 올린 사진, 폴더, 태그와, 서버가 `revision`에 넣지 않은 값뿐이다(api/README "목록끼리 시점 맞추기").
    /// 그래서 화면이 본 사진의 `blur_score`처럼 서버와 다를 수 있는 값이 있다. 흐린 사진 목록이 예전 점수로 골랐어도 쓰기는 사진 id로 보내고
    /// 장 수를 확인받으니, 고른 사진 말고 다른 사진이 바뀌지는 않는다.
    /// 켠 뒤 디스크의 값을 보이며 맞추는 중이면 그 받기를 같이 기다린다.
    /// 조용히 다시 읽는 중(`rereadsQuietly`)이면 `mustReread`로 막지 않는다. 화면은 알림 없이 곧 다시 읽고,
    /// 옛 값을 본 채 열린 메모, 링크 시트는 보내기 직전에 그 대상의 값을 견줘 막는다(`whileWriting`의 `unchanged`). 여러 장 쓰기는 `PhotoEditor.check`가 견준다.
    func confirmCurrent() async throws {
        if mustReread, !rereadsQuietly { throw LibraryOutdated() }
        guard unconfirmedRevision != nil else { return }
        // 새로 받으면 받기가 견주고 `mustReread`를 정한다(`loadKeepingPrevious`).
        // 막을지는 기다린 받기의 결과로 정한다. `mustReread`는 조용히 다시 읽기로 그사이 풀렸을 수 있다(`rereadsQuietly`).
        let fetched = try await join()
        guard fetched.isFresh else { throw ListChanged() }
        unconfirmedRevision = nil
        if fetched.isOutdated { throw LibraryOutdated(rereadsQuietly: fetched.rereadsQuietly) }
        if mustReread, !rereadsQuietly { throw LibraryOutdated() }
    }

    /// 화면 아래 알림(`ServerNotices`)이 보일 상태. `rereadsQuietly`면 `mustReread`를 알리지 않고 바로 다시 읽는다.
    func connection() -> (isShowingSaved: Bool, isRefused: Bool, mustReread: Bool, rereadsQuietly: Bool) {
        (isOffline && received != nil, isRefused, mustReread, mustReread && rereadsQuietly)
    }

    /// 사용자가 모든 화면을 새로 읽게 했다. 이 뒤로 화면이 보이는 값은 서버에서 새로 받은 것이라 쓰기를 다시 연다.
    func acknowledgeReread() {
        mustReread = false
        rereadsQuietly = false
    }

    /// 받아 둔 그대로의 값. 서버에 묻지 않는다. 쓰기를 보내기 전에 메모가 어느 사진의 것인지 찾을 때만 쓴다.
    /// `current()`로 찾으면 쓴 뒤라 다시 받으러 가고, 서버가 꺼져 있으면 디스크의 값을 줘서 쓰기가 확인을 한 번 더 거친다.
    func lastReceived() -> HTTPLibrary? { received?.library }

    /// 화면에 줄 얼굴에 벡터를 붙인 것. 묶기와 이름 제안처럼 얼굴을 견줄 때만 부른다. 처음 부를 때 디스크의 벡터를 읽는다.
    /// 벡터가 아직 오지 않은 얼굴은 `hasEmbedding`이 참이고 `embedding`이 nil이다. 견주기에서 빠지고 이름과 사람은 그대로다.
    func comparableFaces() async throws -> [Face] {
        let faces = try await current().faces
        await readStoredVectors()
        return faces.map { $0.hasEmbedding ? $0.with(embedding: vectors[$0.id]) : $0 }
    }

    /// 디스크의 벡터를 한 번 읽어 둔다. 같이 들어온 것은 그 결과를 기다린다. 이미 받아 둔 벡터를 덮지 않는다.
    private func readStoredVectors() async {
        guard !isVectorReadDone else { return }
        let session = session
        let task = vectorRead ?? Task { await self.onDisk { await $0.faceVectors() } ?? [:] }
        vectorRead = task
        let stored = await task.value
        guard session == self.session, !isVectorReadDone else { return }
        isVectorReadDone = true
        let faceIds = Set(received?.library.faces.map(\.id) ?? [])
        for (id, vector) in stored where vectors[id] == nil && faceIds.contains(id) { vectors[id] = vector }
    }

    /// 쓰기의 답을 받아 둔 목록에 넣는다. 디스크에도 같은 자리에 넣어 바로 뒤에 서버가 꺼져도 바뀐 값이 남는다.
    /// 쓴 뒤에 전체 받기가 이미 끝났으면(`isWritten`이 꺼짐) 넣지 않는다. 그 받기가 이 쓰기 뒤의 값이라, 답이 그보다 옛 값일 수 있다.
    func apply(_ patch: LibraryPatch) async {
        guard !patch.isEmpty, let current = received, current.isWritten else { return }
        let patch = patch.touchingFolders(in: current.library, at: .now)
        received?.library = current.library.applying(patch)
        let library = received!.library
        _ = await onDisk {
            await $0.apply(
                patch, trashed: library.trashed, faces: library.faces, hidden: library.hidden,
                similarGroups: library.similarGroups, similarMembers: library.similarMembers
            )
        }
    }

    /// 받은 그대로의 값. 지금 받고 있으면 그 결과를 같이 기다린다.
    /// 다시 받다가 횟수를 넘기면 전에 받은 것을 그대로 준다. 처음 받는 중이거나 서버에 닿지 못하면 던지고, 전에 받은 것은 남는다.
    @discardableResult
    func refresh() async throws -> HTTPLibrary { try await join().library }

    /// 서버의 지금 값. `refresh`와 달리 다시 받다가 횟수를 넘기면 전에 받은 것을 주지 않고 `ListChanged`를 던진다.
    /// 남은 변경이 서버에 들어갔는지 볼 때 쓴다. 옛 값을 보고 들어갔다고 여기면 들어가지 않은 변경의 기록을 지운다.
    func reload() async throws -> HTTPLibrary {
        let fetched = try await join()
        guard fetched.isFresh else { throw ListChanged() }
        return fetched.library
    }

    /// 받는 중이면 그것을 같이 기다리고, 아니면 받기를 시작한다. 쓰기가 그 받기를 버리면 쓰기가 끝난 뒤 다시 받는다.
    /// `full`이면 받기를 새로 시작할 때 바뀐 것이 아니라 목록 전체를 받는다(하루 한 번). 받는 중이면 그 받기를 같이 기다린다.
    private func join(full: Bool = false) async throws -> Fetched {
        while true {
            if loading == nil, writing > 0 {
                // 쓰는 중이면 끝난 뒤에 받는다. 마지막 쓰기가 끝날 때 받기를 시작해 둔다(`whileWriting`).
                await withCheckedContinuation { waitingForWrites.append($0) }
                continue
            }
            #if DEBUG
            if loading != nil { joined += 1 }
            #endif
            let current = loading ?? startLoad(full: full)
            do {
                let fetched = try await current.task.value
                if loading?.generation == current.generation { loading = nil }
                return fetched
            } catch is LoadAbandoned {
                continue
            } catch {
                if loading?.generation == current.generation { loading = nil }
                throw error
            }
        }
    }

    private func startLoad(full: Bool) -> Loading {
        loadCount += 1
        let generation = loadCount
        let started = Loading(task: Task { try await self.loadKeepingPrevious(generation: generation, full: full) }, generation: generation)
        loading = started
        fetchingGeneration = generation
        return started
    }

    /// 쓰기 하나를 보내는 동안 새 받기를 막는다. 받는 중이면 그 받기를 버리고 먼저 보낸다. 버린 받기는 기다리던 읽기가 쓰기 뒤에 다시 한다.
    /// 쓰기가 받기를 `maxAbandons`번 잇달아 버렸으면 이번에는 그 받기가 끝나기를 기다린다. 받은 값을 넣는 중이어도 기다리지 않는다(`diskQueue`).
    /// 답을 받으면 다시 받지 않는다. 보내는 쪽이 답으로 받아 둔 목록을 고친다(`apply`). 답이 다 담지 못하면 `needsFetch`를 부른다.
    /// 답을 못 받으면 다음 읽기가 다시 받는다. 응답을 못 받은 쓰기도 저장됐을 수 있다.
    /// `unchanged`는 받기를 버리거나 기다린 뒤, 쓰기를 세기 전에 받아 둔 목록으로 본다. 그 사이에 기다림이 없고, 쓰는 동안에는
    /// 받은 값을 넣지 않아 본 목록 그대로 보낸다. 거짓이면 보내지 않고 `AttachmentChangedElsewhere`를 던진다.
    func whileWriting<Value: Sendable>(
        unchanged: (@Sendable (HTTPLibrary) -> Bool)? = nil, _ write: @Sendable () async throws -> Value
    ) async throws -> Value {
        while let current = loading, fetchingGeneration == current.generation {
            guard abandonedInARow >= Self.maxAbandons else {
                abandonedInARow += 1
                #if DEBUG
                abandonedLoads += 1
                #endif
                loading = nil
                fetchingGeneration = nil
                current.task.cancel()
                break
            }
            _ = await current.task.result
            if loading?.generation == current.generation { loading = nil }
        }
        if let unchanged, let library = received?.library, !unchanged(library) { throw AttachmentChangedElsewhere() }
        writing += 1
        defer {
            writing -= 1
            received?.isWritten = true
            lastWriteAt = .now
            if writing == 0 {
                let waiting = waitingForWrites
                waitingForWrites = []
                // 기다리던 읽기가 깨어나기 전에 다음 쓰기가 끼면 읽기가 또 기다린다. 받기를 여기서 시작해 두면 그 쓰기가 버리거나 기다린다.
                if !waiting.isEmpty, loading == nil { _ = startLoad(full: false) }
                for continuation in waiting { continuation.resume() }
            }
        }
        do {
            return try await write()
        } catch {
            await needsFetch()
            throw error
        }
    }

    /// 서버에서 새로 받아 아직 서버와 같다고 볼 수 있는 폴더 목록. 디스크에서 꺼냈거나, 닿지 못했거나, 다시 받아야 하면 nil이다.
    func freshFolderIds() -> Set<Folder.ID>? {
        guard let received, !received.isFromDisk, !mustFetch, !isOffline, !isRefused, unconfirmedRevision == nil else { return nil }
        return Set(received.visible.folders.map(\.id))
    }

    /// 받아 둔 목록이 서버와 다를 수 있다. 다음 읽기가 다시 받는다.
    /// 쓰기의 답이 바뀐 것을 다 담지 못하거나(되돌리기, 비우기), 서버가 쓰기를 거절했거나 5xx로 답했을 때 부른다.
    /// 그 전에 서버에 닿지 못하게 되면, 다시 닿았을 때 받아 둔 값이 이 앱의 쓰기로만 달라졌는지 모르므로 화면을 새로 읽게 한다.
    func needsFetch() async {
        mustFetch = true
        guard var ownWrites, !ownWrites.isUncertain else { return }
        ownWrites.isUncertain = true
        await record(ownWrites)
    }

    /// 분석이 얼굴이나 비슷한 사진 묶음을 올리기 전에 부른다. 답을 받아 둔 목록에 넣지 않아서, 다시 닿았을 때 견주기에서 뺀다.
    func recordUploads(faces: Set<Face.ID> = [], similarPhotos: Set<Photo.ID> = []) async {
        guard var ownWrites else { return }
        ownWrites.faceIds.formUnion(faces)
        ownWrites.similarPhotoIds.formUnion(similarPhotos)
        await record(ownWrites)
    }

    private func record(_ ownWrites: OwnWrites) async {
        guard ownWrites != self.ownWrites else { return }
        self.ownWrites = ownWrites
        _ = await onDisk { await $0.saveOwnWrites(ownWrites) }
    }

    /// 받은 지 `outsideWriteGap`이 지나면 올린 사진을 받으러 간다. 그사이 화면이 읽지 않아도 새 사진이 보이게 한다.
    private func scheduleOutsideSync(at due: ContinuousClock.Instant) {
        guard outsideSync == nil else { return }
        outsideSync = Task {
            try? await Task.sleep(until: due)
            await self.syncOutsideWrites()
        }
    }

    private func syncOutsideWrites() async {
        outsideSync = nil
        // 올린 사진이 이 받기에 왔는지와 상관없이 알린다. 올린 쪽은 화면이 새 사진을 보기를 기다린다.
        guard !Task.isCancelled, outsideWritesSeen != outsideWrites(), let fetched = try? await join(), fetched.isFresh else { return }
        backgroundSyncs += 1
        ServerConnectionNotice.post()
    }

    /// 앱이 앞에 왔거나 뒤로 갔다. 앞에 있는 동안만 `syncInterval`마다 뒤에서 받는다.
    func setActive(_ active: Bool) {
        isActive = active
        schedule?.cancel()
        schedule = active ? Task { await self.syncWhenDue() } : nil
    }

    /// 토큰 없이(또는 바뀐 것이 많아) 30분을 기다리던 중에 바뀐 것을 받을 수 있게 됐다. 그대로 두면 다른 기기의 변경이 30분 가까이 안 보인다.
    /// 막 받았으니 앞으로 온 때처럼 바로 묻지 않고 `changesInterval` 뒤로 다시 잡는다.
    /// 뒤에서 받기가 받은 것이면 다시 잡지 않는다. 그 작업은 알림을 올린 뒤 다음 바퀴에서 새 주기를 고른다.
    private func rescheduleForChanges() {
        guard isActive, scheduleFetch == nil else { return }
        schedule?.cancel()
        schedule = Task { await self.syncWhenDue(cameForward: false) }
    }

    /// `/sync`가 있으면 앞으로 온 때 바로, 그 뒤로 앞의 받기에서 `changesInterval`이 지나고 쓰기가 `quietDelay` 동안 없을 때마다 받는다.
    /// 옛 서버면 앞의 받기에서 `syncInterval`이 지난 뒤 목록 전체를 받는다. 앱이 뒤로 가면 멈춘다.
    /// 받은 적이 없거나 디스크의 값만 있으면 받지 않는다. 그때는 화면의 다음 읽기가 받는다(켠 뒤 디스크 값을 맞추는 받기도 그 하나다).
    /// 바뀐 것이 있을 때만 떠 있는 화면이 다시 읽게 한다. 5분마다 아무것도 바뀌지 않았는데 화면마다 목록을 다시 거르지 않는다.
    private func syncWhenDue(cameForward: Bool = true) async {
        var cameForward = cameForward
        while isActive, !Task.isCancelled {
            let now = ContinuousClock.now
            let canSync = hasSyncRoute && received?.sync != nil
            // 바뀐 것이 많아 전체를 받았으면(컴퓨터로 많이 올리는 중) 다음 자동 받기는 `syncInterval` 뒤다.
            // 5분마다 다시 넘쳐 전체(7만 행대)를 받으면 하루 읽기 한도에 닿는다. 앞으로 온 때와 당겨 새로 고치기는 그대로 바로 받는다.
            let interval = canSync && received?.isBusy != true ? changesInterval : syncInterval
            var due = now + interval
            if let received, !received.isFromDisk {
                due = received.at + interval
                // 앞으로 온 때는 쓰기 뒤에도 기다리지 않는다. 바뀐 것 받기는 요청 하나라 쓰기가 오면 버리고 다시 받는다(`whileWriting`).
                // 방금 받았으면(켜자마자 앞으로 온 때) 한 번 더 묻지 않는다.
                if cameForward, canSync { due = min(due, received.at + foregroundGap) }
            }
            if !(cameForward && canSync), let lastWriteAt { due = max(due, lastWriteAt + quietDelay) }
            cameForward = false
            if due > now {
                guard (try? await Task.sleep(until: due)) != nil else { return }
                continue
            }
            let ticket = UUID()
            scheduleFetch = ticket
            let fetched = try? await join(full: canSync && isFullDue())
            if scheduleFetch == ticket { scheduleFetch = nil }
            guard let fetched, fetched.isFresh, !Task.isCancelled else {
                // 닿지 못했으면 화면의 다음 읽기가 다시 닿아 본다. 여기서 곧바로 다시 하면 꺼진 서버에 계속 묻는다.
                guard (try? await Task.sleep(for: interval)) != nil else { return }
                continue
            }
            guard fetched.changed else { continue }
            backgroundSyncs += 1
            ServerConnectionNotice.post()
        }
    }

    /// 마지막 전체 받기에서 하루가 지났고 데이터 요금이 없는 망이다. 셀룰러에서는 다음에 Wi-Fi일 때 받는다.
    private func isFullDue() -> Bool {
        guard let sync = received?.sync else { return false }
        return wallClock().timeIntervalSince(sync.fullAt) > Self.fullEvery && !isExpensiveNetwork()
    }

    /// 받기 하나. 토큰이 있으면 바뀐 것만, 없으면 목록 전체를 받아 받아 둔 목록을 바꾼다.
    private func loadKeepingPrevious(generation: Int, full: Bool) async throws -> Fetched {
        // 받기 전에 센다. 받는 동안 올린 사진은 이번 목록에 없을 수 있다.
        let outsideWritesNow = outsideWrites()
        let loaded: Loaded
        do {
            loaded = try await fetch(full: full)
        } catch {
            // 쓰기가 버린 받기다. 닿지 못한 것이 아니라 끊은 것이라 알리지 않는다.
            guard loading?.generation == generation else { throw LoadAbandoned() }
            fetchingGeneration = nil
            abandonedInARow = 0
            if error is ListChanged {
                guard let received else { throw ListChanged() }
                return Fetched(library: received.library, isFresh: false, isOutdated: false, rereadsQuietly: false, changed: false)
            }
            if !(error is CancellationError || Task.isCancelled) {
                isOffline = true
                isRefused = !error.isUnreachable
            }
            throw error
        }
        // 받는 동안 쓰기가 이 받기를 버렸으면 넣지 않는다. 그 쓰기의 앞인지 뒤인지 모르는 값이다.
        guard loading?.generation == generation else { throw LoadAbandoned() }
        // 여기서부터 디스크에 두기 전까지 기다리지 않고 넣는다. 그 사이에 쓰기가 끼지 않는다.
        fetchingGeneration = nil
        abandonedInARow = 0
        syncFailures = 0
        let shown = received?.library, couldSync = received?.sync != nil, wasBusy = received?.isBusy == true
        let library: HTTPLibrary, sync: SyncPoint?, changed: Bool, filesChanged: Bool
        var isBusy = false
        var inlineVectors: [Face.ID: [Double]] = [:]
        switch loaded {
        case .full(let fetched, let point, let vectors, let busy):
            (library, sync, changed, filesChanged, isBusy) = (fetched, point, fetched != shown, true, busy)
            inlineVectors = vectors
        case .changes(let changes, let fullAt):
            // 바뀐 것 받기는 받아 둔 목록이 있을 때만 한다. 그사이 쓰기의 답을 넣었으면 그것까지 든 지금 목록에 넣는다.
            let base = shown!
            library = base.applying(changes)
            sync = SyncPoint(token: changes.token, fullAt: fullAt)
            changed = changes.hasChanges
            // 편집을 되돌린 사진은 새 값에 `editJson`이 없다. 앞의 값에 편집이 있었는지도 본다.
            let editedBefore = changes.photos.isEmpty ? [] : Set(
                (base.photos + base.trashed.map(\.photo)).lazy.filter { $0.editJson != nil }.map(\.id)
            )
            filesChanged = !changes.removedPhotoIds.isEmpty
                || changes.photos.contains { $0.editJson != nil || editedBefore.contains($0.id) }
        }
        received = Received(library: library, at: .now, isWritten: false, isFromDisk: false, sync: sync)
        received?.isBusy = isBusy
        keepVectors(of: library, adding: inlineVectors)
        // 넘쳐서 30분을 기다리던 중에 당겨서 새로 고치기가 바뀐 것을 받았어도 5분 주기로 다시 잡는다.
        if !couldSync || (wasBusy && !isBusy), sync != nil, hasSyncRoute { rescheduleForChanges() }
        // 받는 동안에는 쓰지 않으므로(`whileWriting`), 받기 전에 끝난 쓰기는 모두 이 값에 들어 있다.
        mustFetch = false
        outsideWritesSeen = outsideWritesNow
        isOffline = false
        isRefused = false
        // 서버에서 받았으니 디스크의 값이 맞는지 여기서 안다. 쓰기 앞에서 다시 받지 않는다(`confirmCurrent`).
        // 달랐으면 사용자가 화면을 모두 새로 읽게 할 때까지(`acknowledgeReread`) 쓰기를 막는다.
        // 켠 뒤 디스크의 값을 먼저 보인 받기면 알림 없이 바로 다시 읽게 한다(`rereadsQuietly`).
        // 전체 받기는 `revision`으로, 바뀐 것 받기는 바뀐 것이 있는지로 먼저 거른다. 그다음 이 앱의 쓰기만 끼었는지 본다.
        // 이 앱이 쓴 것도 `/sync`에 다시 오고, 쓰기 뒤에는 다시 받지 않아 `revision`도 늘 뒤처진다. 그 차이로는 막지 않는다.
        var isOutdated = false
        if let revision = unconfirmedRevision {
            unconfirmedRevision = nil
            let differs = switch loaded {
            case .full: library.revision != revision
            case .changes(let changes, _): changes.hasChanges
            }
            let isOwnOnly = ownWrites.map { shown?.showsSame(as: library, ownWrites: $0) == true } ?? false
            if differs, !isOwnOnly {
                isOutdated = true
                rereadsQuietly = savedFirst == .syncing
                mustReread = true
            }
        }
        // 받은 목록에 앞의 쓰기가 모두 들어 있다. 바뀐 것 받기도 토큰 뒤의 쓰기를 모두 지금 값으로 준다.
        // 디스크의 목록이 옛것이어도 비운 기록이 옳은 쪽이다: 목록은 아래에서 바꾸고, 못 바꾸면 파일이 없어 적지 않는다.
        ownWrites = OwnWrites()
        // 쓰기는 이 뒤로 기다리지 않는다. 그 답은 디스크의 줄에서 이 저장 뒤에 들어간다(`onDisk`).
        // 목록과 토큰은 한 트랜잭션에 들어간다(`LibraryCache.save`). 중간에 꺼져도 옛 목록에 새 토큰이 붙지 않는다.
        let inline = inlineVectors
        let sessionBefore = session
        let disk = await onDisk { cache in
            let resets = await cache.fileResets
            let isSaved = await cache.save(library, syncPoint: sync)
            await cache.saveOwnWrites(OwnWrites())
            // 옛 서버는 목록에 벡터를 넣어 준다. 목록을 둔 뒤에 두어야 목록에 있는 얼굴의 것으로 남는다.
            await cache.saveFaceVectors(inline)
            return (isSaved: isSaved, isReset: await cache.fileResets != resets)
        }
        let isSaved = disk?.isSaved
        // 저장하다 파일을 새로 만들었으면 디스크의 벡터가 없다. 있다고 알던 것을 버려 다시 받는다.
        if disk?.isReset == true { storedVectorIds = [] }
        // 저장을 기다리는 사이 로그아웃했으면 벡터를 받지 않는다. 지운 벡터를 다시 쓰지 않는다.
        if session == sessionBefore { startVectorFill() }
        if isSaved == true, filesChanged, let files {
            // 이름 계산(사진마다 sha256)과 지우기가 1만 장이면 1초쯤 걸려 actor 밖에서 한다. 그사이 받은 파일은 남긴다.
            // 바뀐 것 받기는 지운 사진이나 편집한 사진이 있을 때만 한다. 5분마다 1만 장을 훑지 않는다.
            let started = Date.now, photos = library.photos + library.trashed.map(\.photo)
            Task.detached(priority: .utility) {
                files.removeAll(except: Set(photos.map(\.id)), savedBefore: started)
                files.removeEdited(keeping: photos, savedBefore: started)
            }
        }
        // 디스크에 두는 동안 쓰기의 답이 메모리 목록에 들어갔을 수 있다. 받은 목록이 아니라 그것까지 든 지금 목록을 준다.
        // 받은 목록을 주면 그것을 받아 쓰는 쪽이 방금 쓴 것을 모른다(웹의 같은 버그, 9절 "PR 9에서 정한 것").
        return Fetched(
            library: received?.library ?? library, isFresh: true, isOutdated: isOutdated,
            rereadsQuietly: isOutdated && rereadsQuietly, changed: changed
        )
    }

    /// 서버에서 받는다. 받아 둔 목록과 토큰이 있으면 바뀐 것만, 아니면(또는 `full`) 토큰을 먼저 받고 목록 전체를 받는다.
    private func fetch(full: Bool) async throws -> Loaded {
        guard !full, hasSyncRoute, syncFailures < Self.maxSyncFailures, let point = received?.sync else {
            return try await loadFull(token: nil)
        }
        let answer: SyncAnswer?
        do {
            answer = try await countingFailures { try await self.askChanges(since: point.token) }
        } catch let error as SyncUnreadable {
            // 답을 풀지 못했다. 받아 둔 목록에 넣으면 조용히 깨지고 다음 `/sync`부터는 맞출 길이 없다. 전체를 받는다.
            Self.log.error("바뀐 것을 읽지 못해 전체를 받아요: \(error.what, privacy: .public)")
            return try await loadFull(token: nil)
        }
        guard let answer else {
            hasSyncRoute = false
            return try await loadFull(token: nil)
        }
        switch answer {
        case .fullRequired(let reason, let token):
            // DB를 다시 넣었거나(`history_replaced`), 가려낼 수 없는 새 사진(`photo_rowid_reused`), 바뀐 것이 많음(`too_many_changes`).
            // 어느 쪽이든 같이 온 토큰을 들고 전체를 받아 목록을 통째로 바꾼다.
            Self.log.info("서버가 전체 받기를 알렸어요: \(reason, privacy: .public)")
            let loaded = try await loadFull(token: token)
            guard reason == "too_many_changes", case .full(let library, let point, let vectors, _) = loaded else { return loaded }
            return .full(library, point, vectors: vectors, isBusy: true)
        case .changes(let changes):
            guard received?.library != nil else { return try await loadFull(token: changes.token) }
            // 벡터를 따로 주는 라우트가 없는 서버면 새 얼굴의 벡터는 목록 전체에만 있다. 지금처럼 전체를 받는다.
            if !hasVectorRoute, changes.faces.contains(where: { $0.hasEmbedding && vectors[$0.id] == nil }) {
                return try await loadFull(token: nil)
            }
            return .changes(changes, fullAt: point.fullAt)
        }
    }

    /// 서버가 답했는데 오류면 센다. 세 번 이어지면 그 세션은 전체 받기로 돌아간다(`maxSyncFailures`).
    /// 닿지 못한 것은 세지 않는다. 읽지 못한 답(`SyncUnreadable`)은 부르는 쪽이 곧바로 전체를 받는다.
    private func countingFailures<Value>(_ body: () async throws -> Value) async throws -> Value {
        do {
            return try await body()
        } catch {
            switch error {
            case APIError.unreachable, is CancellationError, is SyncUnreadable: break
            default: syncFailures += 1
            }
            throw error
        }
    }

    /// 토큰을 먼저 받고 목록 전체를 받는다. 순서를 바꾸면 전체를 받은 뒤 토큰을 받기 전에 들어온 변경이 어디에도 없다(5-2 "이어 붙이는 순서").
    /// 토큰을 받는 동안의 변경은 전체에도 들고 다음 `/sync`에도 다시 온다. 같은 값을 다시 넣을 뿐이다.
    /// `/sync`가 없는 옛 서버면 토큰 없이 받는다. 다음 받기도 전체다.
    private func loadFull(token given: String?) async throws -> Loaded {
        var token = given
        if token == nil, hasSyncRoute {
            do {
                token = try await askToken()
            } catch {
                // 닿지 못했으면 목록도 받지 못한다. 그 밖의 오류(읽지 못한 답, 서버 오류)는 토큰 없이 받는다.
                // 그러면 다음 받기도 전체이고 그때 토큰을 다시 묻는다. `/sync`를 끄는 것은 404일 때뿐이다(`askToken`).
                if error.isUnreachable || error is CancellationError { throw error }
                Self.log.error("토큰을 받지 못했어요: \(String(describing: error), privacy: .public)")
            }
        }
        let (library, vectors) = try await Self.load(from: client, withoutVectors: hasVectorRoute)
        return .full(library, token.map { SyncPoint(token: $0, fullAt: wallClock()) }, vectors: vectors)
    }

    /// `since` 없이 부르면 서버는 지금의 토큰만 준다. 404면 `/sync`가 없는 옛 서버라 nil이고 `hasSyncRoute`를 끈다.
    private func askToken() async throws -> String? {
        let (status, data) = try await client.exchange(.get, "/sync")
        if status == 404 {
            hasSyncRoute = false
            return nil
        }
        guard (200..<300).contains(status) else { throw ServerError.decode(status: status, data: data) }
        struct Token: Decodable { let token: String }
        guard let token = try? APIClient.decoder.decode(Token.self, from: data).token, !token.isEmpty else {
            throw SyncUnreadable(what: "token")
        }
        return token
    }

    /// 토큰 뒤에 바뀐 것. 404면 옛 서버라 nil이다. 400 `invalid_token`(모양을 모르는 토큰)은 읽지 못한 답처럼 전체를 받게 한다.
    private func askChanges(since token: String) async throws -> SyncAnswer? {
        let (status, data) = try await client.exchange(.get, "/sync", query: [URLQueryItem(name: "since", value: token)])
        if status == 404 { return nil }
        if status == 400, ServerError.decode(status: status, data: data) as? APIError == .server(status: 400, code: "invalid_token") {
            throw SyncUnreadable(what: "invalid_token")
        }
        guard (200..<300).contains(status) else { throw ServerError.decode(status: status, data: data) }
        do {
            return try APIClient.decoder.decode(SyncAnswer.self, from: data)
        } catch {
            throw SyncUnreadable(what: String(describing: error))
        }
    }

    /// 얼굴 `embeddingBatch`개 안쪽의 벡터. 404면 그 라우트가 없는 서버라 nil이다.
    /// 그사이 얼굴이 없어졌으면(`missing`) 답에 없다. 다음 `/sync`가 그 얼굴을 뺀다.
    private func askEmbeddings(_ ids: [Face.ID]) async throws -> [Face.ID: [Double]]? {
        struct Body: Encodable { let ids: [Face.ID] }
        struct Item: Decodable { let id: Face.ID; let embedding: [Double]? }
        struct Answer: Decodable { let items: [Item] }
        let (status, data) = try await client.exchange(.post, "/faces/embeddings", body: try APIClient.encoder.encode(Body(ids: ids)))
        if status == 404 { return nil }
        guard (200..<300).contains(status) else { throw ServerError.decode(status: status, data: data) }
        guard let answer = try? APIClient.decoder.decode(Answer.self, from: data) else { throw SyncUnreadable(what: "faces/embeddings") }
        var vectors: [Face.ID: [Double]] = [:]
        for item in answer.items { if let vector = item.embedding, !vector.isEmpty { vectors[item.id] = vector } }
        return vectors
    }

    /// 받은 목록에 있는 얼굴의 벡터만 메모리에 남긴다. 옛 서버가 목록에 넣어 준 벡터(`adding`)도 여기서 둔다.
    private func keepVectors(of library: HTTPLibrary, adding inline: [Face.ID: [Double]]) {
        vectors.merge(inline) { old, _ in old }
        guard !vectors.isEmpty else { return }
        let faceIds = Set(library.faces.map(\.id))
        vectors = vectors.filter { faceIds.contains($0.key) }
    }

    /// 벡터가 있다는데 폰에 없는 얼굴. 받아 둔 목록의 순서다.
    private func missingVectorIds() -> [Face.ID] {
        guard let library = received?.library else { return [] }
        return library.faces.lazy
            .filter { $0.hasEmbedding && self.vectors[$0.id] == nil && !self.storedVectorIds.contains($0.id) && !self.vectorless.contains($0.id) }
            .map(\.id)
    }

    /// 서버에서 받은 뒤 벡터가 없는 얼굴이 있으면 뒤에서 받는다. 이미 받는 중이면 그 일이 이어서 한다.
    private func startVectorFill() {
        guard vectorFill == nil, hasVectorRoute, received?.isFromDisk == false else { return }
        let session = session
        vectorFill = Task {
            await self.fillVectors(session: session)
            self.endVectorFill(session: session)
        }
    }

    private func endVectorFill(session: Int) {
        if session == self.session { vectorFill = nil }
    }

    /// 벡터가 없는 얼굴의 것을 `embeddingBatch`개씩 받아, 받을 때마다 메모리와 디스크에 둔다.
    /// 끊기거나 서버가 오류로 답하면 받은 데까지 두고 멈춘다. 다음 받기가 끝나면 남은 것부터 다시 한다.
    /// 다 받으면 떠 있는 화면이 다시 읽게 한다. 인물 탭이 벡터가 다 온 얼굴로 다시 묶는다.
    /// 라우트가 없는 옛 서버(404)면 지금처럼 벡터가 든 목록 전체를 받는다.
    private func fillVectors(session: Int) async {
        // 없는 것이 없으면 디스크에 묻지 않는다. 5분마다 받을 때마다 id 6천 개를 읽지 않는다.
        guard !missingVectorIds().isEmpty else { return }
        let stored = await onDisk { await $0.faceVectorIds() } ?? []
        guard session == self.session else { return }
        storedVectorIds = stored
        var filled = 0
        while !Task.isCancelled {
            let batch = Array(missingVectorIds().prefix(Self.embeddingBatch))
            guard !batch.isEmpty else { break }
            let answer: [Face.ID: [Double]]?
            do {
                answer = try await askEmbeddings(batch)
            } catch {
                Self.log.info("얼굴 벡터를 다 받지 못해 다음에 이어 받아요: \(String(describing: error), privacy: .public)")
                break
            }
            guard session == self.session else { return }
            guard let answer else {
                hasVectorRoute = false
                if (try? await join(full: true))?.changed == true { backgroundSyncs += 1 }
                ServerConnectionNotice.post()
                return
            }
            vectorless.formUnion(batch.filter { answer[$0] == nil })
            // 받는 사이 목록에서 빠진 얼굴의 것은 남기지 않는다. 디스크도 목록에 있는 얼굴의 것만 둔다.
            let faceIds = Set(self.received?.library.faces.map(\.id) ?? [])
            let kept = answer.filter { faceIds.contains($0.key) }
            vectors.merge(kept) { old, _ in old }
            _ = await onDisk { await $0.saveFaceVectors(kept) }
            guard session == self.session else { return }
            filled += kept.count
        }
        guard filled > 0, session == self.session else { return }
        backgroundSyncs += 1
        ServerConnectionNotice.post()
    }

    /// 가리키는 목록을 먼저, 폴더를 마지막에 받는다(api/README "목록끼리 시점 맞추기").
    /// 받는 사이에 들어온 새 사진의 폴더와 대표 사진이 대부분 같이 온다.
    /// 얼굴은 `withoutVectors`면 벡터 없이 받는다. `embedding=0`을 모르는 옛 서버는 벡터를 넣어 주니, 목록에서 떼어 따로 준다.
    private static func load(from client: APIClient, withoutVectors: Bool) async throws -> (HTTPLibrary, [Face.ID: [Double]]) {
        for _ in 0..<maxAttempts {
            do {
                var revisions: Set<String> = []
                func fetch<Item: Decodable>(
                    _ path: String, as _: Item.Type = Item.self, query: [URLQueryItem] = []
                ) async throws -> [Item] {
                    let list = try await client.fetchList(path, as: Item.self, query: query)
                    revisions.insert(list.revision)
                    if revisions.count > 1 { throw ListChanged() }
                    return list.items
                }
                let received: [Face] = try await fetch(
                    "/faces", query: withoutVectors ? [URLQueryItem(name: "embedding", value: "0")] : []
                )
                var vectors: [Face.ID: [Double]] = [:]
                let faces = received.map { face in
                    if let vector = face.embedding, !vector.isEmpty { vectors[face.id] = vector }
                    return face.embedding == nil ? face : face.with(embedding: nil)
                }
                let hidden: [DismissedSuggestion] = try await fetch("/people/hidden")
                let dismissed = try await fetch("/cleanup/dismissed", as: DismissedRow.self).compactMap(\.item)
                let photoTags: [PhotoTag] = try await fetch("/photo-tags")
                let memos: [Memo] = try await fetch("/memos")
                let links: [PhotoLink] = try await fetch("/links")
                let similarMembers: [SimilarMember] = try await fetch("/similar-members")
                let similarGroups: [SimilarGroup] = try await fetch("/similar-groups")
                let tags: [Tag] = try await fetch("/tags")
                let photos: [Photo] = try await fetch("/photos")
                let trashed = try await fetch("/photos/trash", as: TrashItem.self).map(\.trashedPhoto)
                let folders: [Folder] = try await fetch("/folders")
                return (HTTPLibrary(
                    faces: faces, hidden: hidden, dismissed: dismissed, photoTags: photoTags, memos: memos, links: links,
                    similarMembers: similarMembers, similarGroups: similarGroups, tags: tags, photos: photos,
                    trashed: trashed, folders: folders, revision: revisions.first!
                ), vectors)
            } catch is ListChanged {
                try Task.checkCancellation()
                continue
            }
        }
        throw ListChanged()
    }
}

/// 받아 둔 목록을 거치지 않고 서버에 쓴 수. 사진 올리기(`HTTPUploadServer`)가 사진을 기록하거나 태그를 붙일 때 는다.
/// 올리기는 받아 둔 목록을 모르는 곳에서 돌아 세기만 하고, 받아 둔 목록이 다음 읽기에서 보고 다시 받는다.
enum OutsideWrites {
    private static let counter = OSAllocatedUnfairLock(initialState: 0)
    static var count: Int { counter.withLock { $0 } }
    static func add() { counter.withLock { $0 += 1 } }
}

/// 서버와의 상태(닿는지, 새로 읽어야 하는지, 보내지 못한 변경)가 바뀌었다. 화면 아래 알림이 다시 본다.
/// 무엇이 바뀌었는지는 담지 않는다. 받는 쪽이 저장소에 지금 상태를 묻는다.
enum ServerConnectionNotice {
    static let name = Notification.Name("ChaenpicsServerConnectionChanged")
    static func post() { NotificationCenter.default.post(name: name, object: nil) }
}

/// 받기 하나. `isFresh`가 false면 다시 받다가 횟수를 넘겨 전에 받은 것을 준 것이다.
/// `isOutdated`면 디스크나 옛 값을 보인 뒤 처음 받은 값이 그 값과 달랐다. 그 값을 본 쓰기를 막는다.
private struct Fetched: Sendable {
    let library: HTTPLibrary
    let isFresh: Bool
    let isOutdated: Bool
    /// 다른 값을 받았고, 화면이 알림 없이 다시 읽는다.
    let rereadsQuietly: Bool
    /// 받기 전 목록과 달라졌다. 아니면 떠 있는 화면이 다시 읽을 것이 없다.
    let changed: Bool
}

/// 서버에서 받은 것. 넣기 전에 순번을 본다(`loadKeepingPrevious`).
private enum Loaded: Sendable {
    /// 목록 전체와, 옛 서버가 목록에 넣어 준 벡터(새 서버면 비어 있다).
    /// `isBusy`는 바뀐 것이 많아(`too_many_changes`) 받은 전체다. 다음 자동 받기를 `syncInterval` 뒤로 미룬다.
    case full(HTTPLibrary, SyncPoint?, vectors: [Face.ID: [Double]], isBusy: Bool = false)
    /// 바뀐 것. 새 얼굴의 벡터는 받은 뒤 따로 받는다(`fillVectors`). `fullAt`은 마지막 전체 받기의 때를 이어 간다.
    case changes(SyncChanges, fullAt: Date)
}

/// 받은 그대로와 화면에 줄 값. 화면 값은 읽을 때마다 거르지 않게 목록이 바뀔 때 한 번 만든다.
/// `isWritten`은 받은 뒤에 이 앱이 쓴 적이 있는지다. 그 쓰기의 답만 받아 둔 목록에 넣는다(`apply`).
/// `isFromDisk`면 이번에 켠 뒤로 서버에서 받지 못해 디스크에서 꺼낸 값이다.
/// `sync`는 이 목록을 맞춘 `/sync`의 토큰이다. 쓰기의 답을 넣어도 그대로 둔다. 그 쓰기는 다음 `/sync`에 다시 온다.
/// `isBusy`면 바뀐 것이 많아 전체를 받은 목록이다(`Loaded.full`).
private struct Received {
    var library: HTTPLibrary { didSet { visible = library.visible } }
    private(set) var visible: HTTPLibrary
    let at: ContinuousClock.Instant
    var isWritten: Bool
    let isFromDisk: Bool
    let sync: SyncPoint?
    var isBusy = false

    init(library: HTTPLibrary, at: ContinuousClock.Instant, isWritten: Bool, isFromDisk: Bool, sync: SyncPoint?) {
        self.library = library
        visible = library.visible
        self.at = at
        self.isWritten = isWritten
        self.isFromDisk = isFromDisk
        self.sync = sync
    }
}

/// 디스크에서 꺼낸 목록과 그 짝인 토큰.
private struct Saved: Sendable {
    let library: HTTPLibrary
    let sync: SyncPoint?
}

/// `/sync`의 답이나 토큰을 읽지 못했다. 받아 둔 목록에 넣지 않고 전체를 받는다.
private struct SyncUnreadable: Error {
    let what: String
}

private struct Loading {
    let task: Task<Fetched, any Error>
    let generation: Int
}

/// 쓰기가 버린 받기. 기다리던 읽기는 쓰기가 끝난 뒤 다시 받는다.
private struct LoadAbandoned: Error {}

extension Error {
    /// 서버가 로그인을 받지 않았다(401). 로그아웃한 채 보내려 해도 같은 오류다(`SessionLogin.authorize`).
    var isLoginRefused: Bool {
        guard case APIError.server(status: 401, _)? = self as? APIError else { return false }
        return true
    }
}

private enum SavedFirst { case notTried, syncing, done }

/// 디스크에서 꺼낸 값을 본 화면의 쓰기를 보내지 않았다. 서버의 값이 그 뒤에 바뀌었다. 화면을 모두 새로 읽은 뒤(`acknowledgeReread`)에 다시 고른다.
/// `rereadsQuietly`면 화면이 알림 없이 이미 다시 읽어, 사용자가 누를 "새로 불러오기"가 없다.
struct LibraryOutdated: Error, Equatable {
    var rereadsQuietly = false
}

/// 끝난 `SnapshotRead`를 붙잡아 두지 않는다.
private struct WeakRead {
    weak var value: SnapshotRead?
    init(_ value: SnapshotRead) { self.value = value }
}

/// `GET /cleanup/dismissed`의 한 줄.
private struct DismissedRow: Decodable {
    /// 글자로 받는다. `CleanupKind`로 받으면 서버가 먼저 더한 분류의 줄 하나 때문에 목록 전체를 읽지 못한다.
    let kind: String
    let targetId: String
    let dismissedAt: Date

    /// 앱이 모르는 분류면 nil이다. 정리 화면에 그 분류가 없으니 빼도 보이는 것이 달라지지 않는다.
    var item: DismissedCleanupItem? {
        CleanupKind(rawValue: kind).map { DismissedCleanupItem(id: .init(kind: $0, targetId: targetId), dismissedAt: dismissedAt) }
    }
}

/// `GET /photos/trash`의 한 장. 사진의 값에 비우기 상태가 더 붙어 온다.
struct TrashItem: Decodable {
    let trashedPhoto: TrashedPhoto

    private enum CodingKeys: String, CodingKey {
        case purgeRequestedAt, purgeAfter, purging, purgeError, trashFolderId
    }

    init(from decoder: any Decoder) throws {
        let photo = try Photo(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let deletedAt = photo.deletedAt else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "휴지통 사진에 버린 시각이 없다"))
        }
        trashedPhoto = TrashedPhoto(
            photo: photo, deletedAt: deletedAt,
            purgeRequestedAt: try container.decodeIfPresent(Date.self, forKey: .purgeRequestedAt),
            purgeAfter: try container.decodeIfPresent(Date.self, forKey: .purgeAfter),
            isPurging: try container.decode(Bool.self, forKey: .purging),
            // 앱이 모르는 이유면 이유 없이 비우기를 기다리는 사진으로 보인다. 지우는 중이면 `isPurging`이 따로 막는다.
            purgeError: try container.decodeIfPresent(String.self, forKey: .purgeError).flatMap(PurgeResult.Reason.init),
            // 폴더 칸을 모르는 옛 서버는 보내지 않는다. 그때는 모두 낱장으로 보인다.
            trashFolderId: try container.decodeIfPresent(Folder.ID.self, forKey: .trashFolderId)
        )
    }
}
