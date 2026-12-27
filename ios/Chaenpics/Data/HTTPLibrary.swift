import Foundation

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
                coverPhotoId: nil, offlinePinned: folder.offlinePinned, updatedAt: folder.updatedAt
            )
        }
        return visible
    }
}

/// 서버의 목록을 모두 받아 같은 시점의 것으로 맞춘다. 화면이 여러 목록을 한꺼번에 읽어도 받기는 한 번만 한다.
/// 이 앱이 보내는 쓰기와 받기는 겹치지 않는다(api/README "목록끼리 시점 맞추기"의 "자기 변경과 전체 받기를 겹치지 않게").
/// 받는 중에 쓰면 서버가 409 `list_changed`를 주고, 장마다 쓰기가 끼면 받기가 끝나지 않는다.
///
/// 끝까지 받은 목록은 디스크(`LibraryCache`)에도 둔다. 서버에 닿지 못하면 받아 둔 값을 준다(메모리에 없으면 디스크).
/// 디스크의 값은 언제 받은 것인지 모른다. 그 값을 본 화면에서 쓰기 전에 서버의 `revision`과 맞는지 확인한다(`confirmCurrent`).
actor HTTPLibrarySync {
    /// 받는 동안 목록이 바뀌면 처음부터 다시 받는 횟수. 넘으면 전에 받은 것을 그대로 쓰고 다음 읽기에서 다시 한다.
    static let maxAttempts = 3

    private let client: APIClient
    private let cache: LibraryCache?
    /// 끝까지 받은 목록에서 빠진 사진의 작은 썸네일을 지운다.
    private let files: PhotoFileCache?
    /// 받은 지 이만큼 지나면 다음 읽기에서 다시 받는다. 그 전에는 받아 둔 것을 준다.
    private let maxAge: Duration
    /// 받은 그대로와 화면에 줄 값. 화면 값은 읽을 때마다 거르지 않게 받을 때 한 번 만든다.
    /// `isStale`은 이 앱이 쓴 뒤에 켠다. 쓴 직후에 받아 둔 옛 값을 주지 않게 다음 읽기에서 다시 받는다.
    /// `isFromDisk`면 이번에 켠 뒤로 서버에서 받지 못해 디스크에서 꺼낸 값이다.
    private var received: (library: HTTPLibrary, visible: HTTPLibrary, at: ContinuousClock.Instant, isStale: Bool, isFromDisk: Bool)?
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
    private var restoring: Task<HTTPLibrary?, Never>?
    /// `isFresh`가 false면 다시 받다가 횟수를 넘겨 전에 받은 것을 준 것이다.
    private var loading: Task<(library: HTTPLibrary, isFresh: Bool), any Error>?
    /// `SnapshotRead` 한 번에 준 값. 같은 한 번의 다음 읽기에도 이 값을 준다.
    private var pinned: [ObjectIdentifier: (read: WeakRead, library: HTTPLibrary)] = [:]
    /// 보내는 중인 쓰기 수. 0이 될 때까지 새 받기를 시작하지 않는다.
    private var writing = 0
    private var waitingForWrites: [CheckedContinuation<Void, Never>] = []
    #if DEBUG
    /// 받는 중인 것을 같이 기다리러 들어온 읽기 수. 테스트가 합류를 지연 시간 없이 기다릴 때 본다.
    private(set) var joined = 0
    #endif

    init(client: APIClient, maxAge: Duration = .seconds(30), cache: LibraryCache? = nil, files: PhotoFileCache? = nil) {
        self.client = client
        self.maxAge = maxAge
        self.cache = cache
        self.files = files
    }

    /// 화면에 줄 값. 받아 둔 것이 오래됐거나 없으면 새로 받는다. `SnapshotRead` 안이면 그 한 번에 처음 준 값을 다시 준다.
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
        if let received, !received.isStale, !received.isFromDisk, received.at.duration(to: .now) < maxAge {
            return received.visible
        }
        // 서버에서 새로 받지 못하고 받아 둔 값을 주면, 그 값이 메모리의 것이어도 언제 받은 것인지 모른다.
        // 디스크의 값처럼 쓰기 앞에서 서버와 맞는지 확인한다.
        var isFallback = false
        do {
            isFallback = try await !join().isFresh
        } catch {
            if error is CancellationError || Task.isCancelled { throw error }
            await restoreFromDisk()
            guard received != nil else { throw error }
            isFallback = true
        }
        let received = received!
        if isFallback || received.isFromDisk { unconfirmedRevision = received.library.revision }
        return received.visible
    }

    /// 이번에 켠 뒤로 한 번도 받지 못했을 때만 꺼낸다. 디스크의 값을 서버의 값으로 여기지 않게 표시해 둔다.
    private func restoreFromDisk() async {
        guard received == nil, let cache else { return }
        let task = restoring ?? Task { await cache.load() }
        restoring = task
        guard let library = await task.value, received == nil else { return }
        received = (library, library.visible, .now, true, true)
        // 닿지 못했다고 알릴 때는 아직 보일 목록이 없었다. 이제 받아 둔 목록을 보인다고 다시 알린다.
        ServerConnectionNotice.post()
    }

    /// 쓰기를 보내기 전에 부른다. 화면이 디스크의 값을 봤으면 서버에서 다시 받아 `revision`이 같을 때만 통과한다.
    /// 다르면 그 화면은 서버보다 오래된 값을 보고 고른 것이라 `LibraryOutdated`를 던진다. 서버에 닿지 못하면 받기의 오류를 던진다.
    /// 둘 다 아무것도 보내지 않았다. 남는 변경 파일도 없다.
    /// 같은 `revision`이면 그 사이에 바뀐 것은 새로 올린 사진, 폴더, 태그와, 서버가 `revision`에 넣지 않은 값뿐이다(api/README "목록끼리 시점 맞추기").
    /// 그래서 화면이 본 사진의 `blur_score`처럼 서버와 다를 수 있는 값이 있다. 흐린 사진 목록이 예전 점수로 골랐어도 쓰기는 사진 id로 보내고
    /// 장 수를 확인받으니, 고른 사진 말고 다른 사진이 바뀌지는 않는다.
    func confirmCurrent() async throws {
        if mustReread { throw LibraryOutdated() }
        guard let revision = unconfirmedRevision else { return }
        let current = try await reload()
        unconfirmedRevision = nil
        guard current.revision == revision else {
            mustReread = true
            throw LibraryOutdated()
        }
    }

    /// 화면 아래 알림(`ServerNotices`)이 보일 상태.
    func connection() -> (isShowingSaved: Bool, isRefused: Bool, mustReread: Bool) {
        (isOffline && received != nil, isRefused, mustReread)
    }

    /// 사용자가 모든 화면을 새로 읽게 했다. 이 뒤로 화면이 보이는 값은 서버에서 새로 받은 것이라 쓰기를 다시 연다.
    func acknowledgeReread() { mustReread = false }

    /// 받아 둔 그대로의 값. 서버에 묻지 않는다. 쓰기를 보내기 전에 메모가 어느 사진의 것인지 찾을 때만 쓴다.
    /// `current()`로 찾으면 쓴 뒤라 다시 받으러 가고, 서버가 꺼져 있으면 디스크의 값을 줘서 쓰기가 확인을 한 번 더 거친다.
    func lastReceived() -> HTTPLibrary? { received?.library }

    /// 쓰기의 답을 받아 둔 목록에 넣는다. 디스크에도 같은 자리에 넣어 바로 뒤에 서버가 꺼져도 바뀐 값이 남는다.
    /// 쓴 뒤에 전체 받기가 이미 끝났으면(`isStale`이 꺼짐) 넣지 않는다. 그 받기가 이 쓰기 뒤의 값이라, 답이 그보다 옛 값일 수 있다.
    func apply(_ patch: LibraryPatch) async {
        guard !patch.isEmpty, let current = received, current.isStale else { return }
        let library = current.library.applying(patch)
        received = (library, library.visible, current.at, current.isStale, current.isFromDisk)
        await cache?.apply(
            patch, trashed: library.trashed, faces: library.faces, hidden: library.hidden,
            similarGroups: library.similarGroups, similarMembers: library.similarMembers
        )
    }

    /// 받은 그대로의 값. 지금 받고 있으면 그 결과를 같이 기다린다.
    /// 다시 받다가 횟수를 넘기면 전에 받은 것을 그대로 준다. 처음 받는 중이거나 서버에 닿지 못하면 던지고, 전에 받은 것은 남는다.
    @discardableResult
    func refresh() async throws -> HTTPLibrary { try await join().library }

    /// 서버의 지금 값. `refresh`와 달리 다시 받다가 횟수를 넘기면 전에 받은 것을 주지 않고 `ListChanged`를 던진다.
    /// 남은 변경이 서버에 들어갔는지 볼 때 쓴다. 옛 값을 보고 들어갔다고 여기면 들어가지 않은 변경의 기록을 지운다.
    func reload() async throws -> HTTPLibrary {
        let (library, isFresh) = try await join()
        guard isFresh else { throw ListChanged() }
        return library
    }

    private func join() async throws -> (library: HTTPLibrary, isFresh: Bool) {
        if loading == nil {
            // 쓰는 중이면 끝난 뒤에 받는다. 기다리는 사이에 다른 읽기가 받기를 시작했으면 그것을 같이 기다린다.
            while writing > 0 { await withCheckedContinuation { waitingForWrites.append($0) } }
        }
        #if DEBUG
        if loading != nil { joined += 1 }
        #endif
        let task = loading ?? Task { try await self.loadKeepingPrevious() }
        loading = task
        defer { if loading == task { loading = nil } }
        return try await task.value
    }

    /// 쓰기 하나를 보내는 동안 새 받기를 막는다. 받는 중이면 그 받기가 끝난 뒤에 보낸다.
    /// 성공했든 아니든 다음 읽기는 서버에서 다시 받는다. 응답을 못 받은 쓰기도 저장됐을 수 있다.
    func whileWriting<Value: Sendable>(_ write: @Sendable () async throws -> Value) async throws -> Value {
        while let task = loading {
            _ = await task.result
            if loading == task { loading = nil }
        }
        writing += 1
        defer {
            writing -= 1
            if writing == 0 {
                let waiting = waitingForWrites
                waitingForWrites = []
                for continuation in waiting { continuation.resume() }
            }
            received?.isStale = true
        }
        return try await write()
    }

    private func loadKeepingPrevious() async throws -> (library: HTTPLibrary, isFresh: Bool) {
        do {
            let library = try await Self.load(from: client)
            received = (library, library.visible, .now, false, false)
            isOffline = false
            isRefused = false
            // 서버에서 받았으니 디스크의 값이 맞는지 여기서 안다. 쓰기 앞에서 다시 받지 않는다(`confirmCurrent`).
            // 달랐으면 사용자가 화면을 모두 새로 읽게 할 때까지(`acknowledgeReread`) 쓰기를 막는다.
            if let revision = unconfirmedRevision {
                unconfirmedRevision = nil
                if library.revision != revision { mustReread = true }
            }
            // 화면에 주기 전에 디스크에 둔다. 쓰기는 받기가 끝난 뒤에 보내므로, 디스크에서 이 값과 쓰기의 답이 엇갈리지 않는다.
            if await cache?.save(library) == true {
                files?.removeAll(except: Set(library.photos.map(\.id) + library.trashed.map(\.id)))
                files?.removeEdited(keeping: library.photos + library.trashed.map(\.photo))
            }
            return (library, true)
        } catch is ListChanged {
            guard let received else { throw ListChanged() }
            return (received.library, false)
        } catch {
            if !(error is CancellationError || Task.isCancelled) {
                isOffline = true
                isRefused = !error.isUnreachable
            }
            throw error
        }
    }

    /// 가리키는 목록을 먼저, 폴더를 마지막에 받는다(api/README "목록끼리 시점 맞추기").
    /// 받는 사이에 들어온 새 사진의 폴더와 대표 사진이 대부분 같이 온다.
    private static func load(from client: APIClient) async throws -> HTTPLibrary {
        for _ in 0..<maxAttempts {
            do {
                var revisions: Set<String> = []
                func fetch<Item: Decodable>(_ path: String, as _: Item.Type = Item.self) async throws -> [Item] {
                    let list = try await client.fetchList(path, as: Item.self)
                    revisions.insert(list.revision)
                    if revisions.count > 1 { throw ListChanged() }
                    return list.items
                }
                let faces: [Face] = try await fetch("/faces")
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
                return HTTPLibrary(
                    faces: faces, hidden: hidden, dismissed: dismissed, photoTags: photoTags, memos: memos, links: links,
                    similarMembers: similarMembers, similarGroups: similarGroups, tags: tags, photos: photos,
                    trashed: trashed, folders: folders, revision: revisions.first!
                )
            } catch is ListChanged {
                try Task.checkCancellation()
                continue
            }
        }
        throw ListChanged()
    }
}

/// 서버와의 상태(닿는지, 새로 읽어야 하는지, 보내지 못한 변경)가 바뀌었다. 화면 아래 알림이 다시 본다.
/// 무엇이 바뀌었는지는 담지 않는다. 받는 쪽이 저장소에 지금 상태를 묻는다.
enum ServerConnectionNotice {
    static let name = Notification.Name("ChaenpicsServerConnectionChanged")
    static func post() { NotificationCenter.default.post(name: name, object: nil) }
}

/// 디스크에서 꺼낸 값을 본 화면의 쓰기를 보내지 않았다. 서버의 값이 그 뒤에 바뀌었다. 화면을 모두 새로 읽은 뒤(`acknowledgeReread`)에 다시 고른다.
struct LibraryOutdated: Error, Equatable {}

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
        case purgeRequestedAt, purgeAfter, purging, purgeError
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
            purgeError: try container.decodeIfPresent(String.self, forKey: .purgeError).flatMap(PurgeResult.Reason.init)
        )
    }
}
