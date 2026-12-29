import UIKit

/// 로컬 서버(`api/`)를 쓰는 저장소. 읽기는 목록 전체를 같은 시점으로 받아 둔 `HTTPLibrarySync`에서 준다.
/// 사진 수정, 휴지통, 복구, 비우기, 되돌리기, 폴더 만들기는 `HTTPPhotoRepository+Edits.swift`에서,
/// 태그, 메모, 링크와 정리 화면의 쓰기는 `HTTPPhotoRepository+Attachments.swift`에서, 인물 탭의 쓰기는 `+People.swift`에서 보낸다.
/// 내보내기 프리셋은 서버로 보내지 않고 이 폰에 둔다(`ExportPresetStore`).
/// 목록과 작은 썸네일은 폰에 남아 서버가 꺼져 있어도 보인다(`LibraryCache`, `PhotoFileCache`).
struct HTTPPhotoRepository: PhotoRepository, AnalysisThumbnailFetcher {
    let client: APIClient
    let library: HTTPLibrarySync
    let sender: ChangeSender
    private let files: PhotoFileCache
    private let loads = PhotoFileLoads()
    /// 사진의 원본 해시를 찾는 곳. nil이면 받아 둔 목록에서 찾는다. 목록 없이 썸네일만 받는 테스트가 바꾼다.
    private let knownHash: (@Sendable (Photo.ID) async -> String?)?
    private let cache: LibraryCache?
    private let presets: ExportPresetStore
    /// 사본 묶음을 읽을 방법 번호(`GET /copy-groups?min_method=`). 앱은 다 올린 번호(`CopyUploader.uploadedMethod`)를 준다.
    let copyMethod: @Sendable () async -> Int

    /// `retryDelays`는 답을 못 받은 쓰기를 다시 보내기 전에 쉬는 시간이다. 테스트만 바꾼다.
    /// `syncInterval`, `changesInterval`, `quietDelay`, `outsideWriteGap`은 다시 받는 간격이다(`HTTPLibrarySync`). 테스트만 바꾼다.
    /// `cache`가 nil이면 목록을 디스크에 두지 않는다. 테스트가 앞의 테스트의 캐시를 읽지 않게 한다.
    init(
        client: APIClient, syncInterval: Duration = .seconds(30 * 60), changesInterval: Duration = .seconds(5 * 60),
        quietDelay: Duration = .seconds(120), files: PhotoFileCache = .standard,
        cache: LibraryCache? = .standard, pending: PendingChangeStore = .standard,
        retryDelays: [Duration] = [.seconds(1), .seconds(3)], presets: ExportPresetStore = .live,
        outsideWrites: @escaping @Sendable () -> Int = { OutsideWrites.count }, outsideWriteGap: Duration = .seconds(30),
        contentHash: (@Sendable (Photo.ID) async -> String?)? = nil,
        copyMethod: @escaping @Sendable () async -> Int = { CopyGroups.minMethod }
    ) {
        self.presets = presets
        self.copyMethod = copyMethod
        knownHash = contentHash
        if let cache {
            // 다른 서버의 캐시면 사진 id가 같아도 다른 사진이다. 썸네일과 확대한 원본(`purgeable` 안)까지 지운다.
            LibraryCache.claim(cache.directory, for: client.baseURL, clearing: [files.kept, files.purgeable])
            Task.detached(priority: .utility) {
                files.trimLarge()
                files.trimOriginals()
            }
        }
        self.client = client
        self.cache = cache
        library = HTTPLibrarySync(
            client: client, syncInterval: syncInterval, changesInterval: changesInterval, quietDelay: quietDelay,
            cache: cache, files: cache == nil ? nil : files,
            outsideWrites: outsideWrites, outsideWriteGap: outsideWriteGap
        )
        // 다른 서버에 남긴 변경을 이 서버로 보내지 않는다(`PendingChangeStore.claim`).
        sender = ChangeSender(client: client, store: pending.serving(client.baseURL), library: library, retryDelays: retryDelays)
        self.files = files
    }

    func folders() async throws -> [Folder] { try await library.current().folders }
    func serverFolderIds() async -> Set<Folder.ID>? { await library.freshFolderIds() }
    /// 받아 둔 id가 있으면 그것을 주고 서버에는 뒤에서 묻는다. 켤 때 첫 화면이 이 답을 기다리지 않게 한다.
    /// 받은 편지함은 지우거나 바꾸는 라우트가 없어 id가 바뀌지 않고, 다른 서버에 붙으면 `LibraryCache.claim`이 지운다.
    /// 같은 주소의 서버를 처음부터 다시 만든 경우(로컬 DB 초기화)만 다음에 켤 때 맞는다.
    func inboxFolderId() async throws -> Folder.ID {
        if let cache, let id = await cache.inboxFolderId() {
            Task { [client] in _ = try? await Self.askInboxFolderId(client: client, cache: cache) }
            return id
        }
        return try await Self.askInboxFolderId(client: client, cache: cache)
    }

    private static func askInboxFolderId(client: APIClient, cache: LibraryCache?) async throws -> Folder.ID {
        struct Inbox: Decodable { let id: Folder.ID }
        let id = try await client.send(.get, "/folders/inbox", as: Inbox.self).id
        await cache?.saveInboxFolderId(id)
        return id
    }

    func allPhotos() async throws -> [Photo] { try await library.current().photos }

    /// 받아 둔 목록에 없는 폴더면 다른 기기에서 막 만들었을 수 있어, 한 번 다시 받아 보고 그래도 없을 때 `folderNotFound`다.
    /// 이 앱이 만든 폴더는 만든 뒤에 받아 둔 목록을 버려서 여기까지 오지 않는다.
    /// `SnapshotRead` 안에서는 다시 받지 않는다. 받으면 이 읽기만 새 시점이고 같은 화면의 다른 읽기는 옛 시점이다.
    func photos(in folderId: Folder.ID) async throws -> [Photo] {
        var current = try await library.current()
        if SnapshotRead.current == nil, !current.folders.contains(where: { $0.id == folderId }) {
            current = try await library.refresh().visible
        }
        guard current.folders.contains(where: { $0.id == folderId }) else {
            throw PhotoRepositoryError.folderNotFound(folderId)
        }
        return current.photos.filter { $0.folderId == folderId }
    }

    /// 목록과 달리 EXIF 원문까지 서버에서 바로 받는다.
    func photo(id: Photo.ID) async throws -> Photo { try await client.send(.get, Self.photoPath(id)) }

    /// 이보다 많으면 한 장씩 묻지 않고 목록 전체를 받는다. 한 장은 요청 하나(D1 3줄), 전체는 요청 47개(7만 6천 줄)다.
    /// 6개씩 동시에 물어도 600장이면 100번을 차례로 기다려, 전체를 받는 시간과 비슷해진다(docs/CACHING.md 5-3).
    static let perPhotoCheckLimit = 600

    /// 받아 둔 목록이 아니라 서버의 지금 값. 고른 사진 가운데 휴지통 밖에 있는 것만 준다. 없는 사진은 빠진다.
    /// 받아 둔 값과 다른 사진이 있으면 다음 읽기가 목록 전체를 다시 받는다. 다른 화면도 그 사진을 옛 값으로 들고 있다.
    func currentPhotos(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        guard photoIds.count <= Self.perPhotoCheckLimit else {
            return try await library.reload().visible.photos.filter { photoIds.contains($0.id) }
        }
        let photos = try await withThrowingTaskGroup(of: Photo?.self) { group in
            var pending = photoIds.makeIterator()
            var photos: [Photo] = []
            func addNext() {
                guard let id = pending.next() else { return }
                group.addTask {
                    do {
                        let photo: Photo = try await client.send(.get, Self.photoPath(id))
                        return photo
                    } catch PhotoRepositoryError.photoNotFound {
                        return nil
                    }
                }
            }
            for _ in 0..<6 { addNext() }
            while let photo = try await group.next() {
                if let photo { photos.append(photo) }
                addNext()
            }
            return photos
        }
        let known = await library.lastReceived()
        let knownById = Dictionary(
            ((known?.photos ?? []) + (known?.trashed.map(\.photo) ?? [])).map { ($0.id, $0) }
        ) { first, _ in first }
        if photos.count != photoIds.count || photos.contains(where: { !(knownById[$0.id]?.hasSameEdits(as: $0) ?? false) }) {
            await library.needsFetch()
        }
        return photos.filter { $0.deletedAt == nil }
    }

    /// 받아 둔 목록을 버리고 서버에서 다시 받는다. 다시 받다가 횟수를 넘기면 던진다.
    func syncLibrary() async throws { _ = try await library.reload() }

    func memos() async throws -> [Memo] { try await library.current().memos }
    func tags() async throws -> [Tag] { try await library.current().tags }
    func photoTags() async throws -> [PhotoTag] { try await library.current().photoTags }
    func links() async throws -> [PhotoLink] { try await library.current().links }
    func similarGroups() async throws -> [SimilarGroup] { try await library.current().similarGroups }
    func similarMembers() async throws -> [SimilarMember] { try await library.current().similarMembers }
    /// 인물 탭이 얼굴을 묶고 이름을 제안할 때만 부른다. 벡터를 디스크에서 읽어 붙인다(`HTTPLibrarySync.comparableFaces`).
    func faces() async throws -> [Face] { try await library.comparableFaces() }
    func faceSpots() async throws -> [Face] { try await library.current().faces }
    func dismissedSuggestions() async throws -> [DismissedSuggestion] { try await library.current().hidden }

    /// 비우기 상태는 `revision`이 그대로여도 서버가 바꾸므로, 받아 둔 목록이 아니라 서버에서 처음부터 다시 받는다.
    func trashedPhotos() async throws -> [TrashedPhoto] {
        for _ in 0..<HTTPLibrarySync.maxAttempts {
            do {
                return try await client.fetchList("/photos/trash", as: TrashItem.self).items.map(\.trashedPhoto)
            } catch is ListChanged {
                continue
            }
        }
        throw ListChanged()
    }

    /// 앱이 앞으로 올 때마다 새 사진을 세며 부른다. 휴지통을 따로 받지 않고 `/sync`로 맞춘 목록의 것을 준다.
    func knownTrashedPhotos() async throws -> [TrashedPhoto] { try await library.current().trashed }

    func dismissedCleanupItems() async throws -> [DismissedCleanupItem] { try await library.current().dismissed }

    /// 내보내기 직전의 값이라 받아 둔 목록이 아니라 한 장씩 서버에 묻는다. 없어졌거나 휴지통에 들어간 사진은 뺀다.
    func photosToExport(_ photoIds: Set<Photo.ID>) async throws -> [Photo] {
        try await withThrowingTaskGroup(of: Photo?.self) { group in
            var pending = photoIds.makeIterator()
            var photos: [Photo] = []
            func addNext() {
                guard let id = pending.next() else { return }
                group.addTask {
                    do {
                        let photo: Photo = try await client.send(.get, Self.photoPath(id))
                        return photo.deletedAt == nil ? photo : nil
                    } catch PhotoRepositoryError.photoNotFound {
                        return nil
                    }
                }
            }
            // 수천 장이어도 요청을 한꺼번에 열지 않는다.
            for _ in 0..<6 { addNext() }
            while let photo = try await group.next() {
                if let photo { photos.append(photo) }
                addNext()
            }
            return photos
        }
    }
    func exportPresets() async throws -> [ExportPreset] { presets.presets }

    func saveExportPreset(_ preset: ExportPreset, replacing: Bool) async throws -> ExportPreset {
        try presets.save(preset, replacing: replacing)
    }

    /// 한 번 받은 썸네일은 폰에 두고 다시 묻지 않는다. 휴지통에 있는 사진도 준다.
    /// 작은 썸네일은 풀어서 메모리에도 둔다(`PhotoFileLoads.memory`). 큰 썸네일은 사진 화면이 앞뒤만 들고 있다(`LargeThumbnails`).
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        guard let hash = await contentHash(of: photoId) else { return try await unsavedThumbnail(for: photoId, size: size) }
        let key = "\(size.file.rawValue)/\(PhotoFileCache.fileName(of: photoId, sha256: hash))"
        if size == .small, let image = loads.remembered(key) { return image }
        let url = try await savedFile(of: photoId, sha256: hash, size.file)
        guard let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) else {
            // 그림이 아닌 파일을 남겨 두면 다음에도 같은 실패를 캐시에서 꺼낸다.
            try? FileManager.default.removeItem(at: url)
            throw APIError.invalidResponse(status: 200)
        }
        return size == .small ? await remember(image, as: key) : image
    }

    /// 그린 그림은 폰에 두고 다시 그리지 않는다. 이름에 편집 글자의 해시가 들어가 편집이 바뀌면 새로 그린다.
    func editedThumbnail(for photoId: Photo.ID, editJson: String?, size: ThumbnailSize) async throws -> UIImage {
        guard let editJson, case .edited(let edit) = PhotoEdit.read(editJson), edit.changesPicture else {
            return try await thumbnail(for: photoId, size: size)
        }
        guard let hash = await contentHash(of: photoId) else {
            let original = try await thumbnail(for: photoId, size: size)
            guard let image = edit.rendered(original) else { throw PhotoEditRenderFailed() }
            return image
        }
        let key = "edited_\(size.file.rawValue)/\(PhotoFileCache.editedFileName(of: photoId, sha256: hash, editJson: editJson))"
        if size == .small, let image = loads.remembered(key) { return image }
        if let url = files.existingEdited(photoId, sha256: hash, editJson: editJson, size.file),
           let image = UIImage(contentsOfFile: url.path(percentEncoded: false)) {
            return size == .small ? await remember(image, as: key) : image
        }
        let original = try await thumbnail(for: photoId, size: size)
        guard let image = edit.rendered(original), let data = image.jpegData(compressionQuality: 0.9) else {
            throw PhotoEditRenderFailed()
        }
        // 못 써도 그린 그림은 보인다. 다음에 다시 그린다.
        try? files.saveEdited(data, of: photoId, sha256: hash, editJson: editJson, size.file)
        return size == .small ? await remember(image, as: key) : image
    }

    /// 파일만 받아 둔다. 다른 곳이 같은 파일을 받는 중이면 그것을 기다리고, 이 작업이 취소돼도 그쪽의 받기는 이어진다.
    func prefetchThumbnail(for photoId: Photo.ID, size: ThumbnailSize) async {
        // 해시를 찾는 동안 칸이 지나갔으면 보내지 않는다. 빠르게 넘기면 여기서 멈추는 것이 대부분이다.
        guard let hash = await contentHash(of: photoId), !Task.isCancelled else { return }
        _ = try? await savedFile(of: photoId, sha256: hash, size.file)
    }

    /// 계산하려고 작은 썸네일을 받아 둔다(`AnalysisRunner`). 그리드가 받는 파일과 같은 자리(`PhotoFileCache.kept`)라 한도도 같다.
    /// 화면이 받는 파일이 있으면 다 받을 때까지 기다렸다가 받는다. 화면의 받기와 겹치지 않아 스크롤 중인 칸이 늦게 뜨지 않는다.
    /// 풀어서 메모리에 두지 않는다. 화면이 쓰는 그림을 밀어내지 않는다.
    func fetchForAnalysis(_ photoId: Photo.ID) async -> ThumbnailFetch {
        guard let hash = await contentHash(of: photoId) else { return .unknown }
        if files.existing(photoId, sha256: hash, .thumbSm) != nil { return .saved }
        while await loads.downloads.count > 0 {
            guard (try? await Task.sleep(for: Self.screenFirstPoll)) != nil else { return .stopped }
        }
        do {
            _ = try await savedFile(of: photoId, sha256: hash, .thumbSm)
            return .saved
        } catch APIError.fileMissing {
            return .missing
        } catch PhotoRepositoryError.photoNotFound(let id) where id == photoId {
            return .missing
        } catch {
            return .stopped
        }
    }

    /// 화면이 받는 파일이 끝났는지 다시 보는 간격.
    private static let screenFirstPoll: Duration = .milliseconds(200)

    /// 최근 확대한 원본은 Caches에 남긴다(`PhotoFileCache.trimOriginals`). 원본의 R2 키가 내용 해시라 같은 이름이면 같은 파일이다.
    /// 읽지 못한 파일은 지워서 다음에 다시 받는다.
    func viewOriginal(of photo: Photo, decode: @Sendable (URL) -> UIImage?) async throws -> UIImage? {
        let url = try await savedFile(of: photo.id, sha256: photo.sha256, .original)
        guard let image = decode(url) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        files.trimOriginals(keeping: url)
        return image
    }

    /// 받아 둔 목록에서 찾은 원본 해시. 목록에 없는 사진이면 nil이다. 받기는 하지 않는다.
    func contentHash(of photoId: Photo.ID) async -> String? {
        if let knownHash { return await knownHash(photoId) }
        guard let received = await library.lastReceived() else { return nil }
        return loads.hashes.hash(of: photoId, in: received)
    }

    private func savedFile(of photoId: Photo.ID, sha256: String, _ file: PhotoFileCache.File) async throws -> URL {
        if let url = files.existing(photoId, sha256: sha256, file) { return url }
        let url = files.url(of: photoId, sha256: sha256, file)
        try await loads.downloads.run(url) { [files, client] in
            // 앞서 같이 받던 쪽이 막 끝냈으면 다시 받지 않는다.
            guard !FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return }
            try files.prepare(file)
            // 기다리던 쪽이 모두 떠나 멈춘 받기는 보내기 전에 끝낸다.
            try Task.checkCancellation()
            try await client.download("\(Self.photoPath(photoId))/\(file.rawValue)", to: url)
        }
        return url
    }

    /// 화면에 그리기 전에 메인 스레드 밖에서 풀어 둔다. 풀지 못하면 그대로 쓴다.
    private func remember(_ image: UIImage, as key: String) async -> UIImage {
        let prepared = await image.byPreparingForDisplay() ?? image
        loads.remember(prepared, as: key)
        return prepared
    }

    /// 받아 둔 목록에 없는 사진(목록을 받기 전, 다른 기기가 막 올린 사진)은 어느 원본의 그림인지 몰라 폰에 남기지 않는다.
    private func unsavedThumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        let directory = URL.temporaryDirectory.appending(path: "UnsavedThumbnails", directoryHint: .isDirectory)
        let url = directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try await client.download("\(Self.photoPath(photoId))/\(size.file.rawValue)", to: url)
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { throw APIError.invalidResponse(status: 200) }
        return image
    }

    /// 원본은 크고 내보내기가 끝나면 지우는 사본이라 캐시에 두지 않고 `url`에 바로 받는다.
    func copyOriginal(of photo: Photo, to url: URL) async throws {
        try await client.download("\(Self.photoPath(photo.id))/original", to: url)
    }

    /// 서명된 주소로 필요한 부분만 받는다. 주소가 만료되면 서버에서 다시 받아 잇는다(`RemoteOriginalStream`).
    func originalStream(of photo: Photo) -> any OriginalStream {
        RemoteOriginalStream(client: client, path: "\(Self.photoPath(photo.id))/original")
    }

    func copyLiveVideo(of photo: Photo, to url: URL) async throws {
        try await client.download("\(Self.photoPath(photo.id))/live_video", to: url)
    }

    private static func photoPath(_ id: Photo.ID) -> String { "/photos/\(id)" }
}

private extension Photo {
    /// 사용자가 바꾸는 값이 같은지. EXIF 원문은 목록에 없고 흐림 점수는 `revision`에 들지 않아 견주지 않는다.
    func hasSameEdits(as other: Photo) -> Bool {
        folderId == other.folderId && favorite == other.favorite && takenAtOverride == other.takenAtOverride
            && locationOverride == other.locationOverride && placeName == other.placeName && placeDetail == other.placeDetail
            && liveVideo == other.liveVideo && deletedAt == other.deletedAt && editJson == other.editJson
    }
}

extension HTTPPhotoRepository: ServerConnection {
    func state() async -> ServerState {
        let (isShowingSaved, isRefused, mustReread, rereadsQuietly) = await library.connection()
        var state = ServerState(isShowingSaved: isShowingSaved, isRefused: isRefused, mustReread: mustReread)
        state.rereadsQuietly = rereadsQuietly
        state.backgroundSyncs = await library.backgroundSyncs
        do {
            state.unsent = try await sender.unsent()
        } catch let error as PendingChangesUnreadable {
            state.unreadableFile = error.fileName
        } catch is PendingChangesServerUnconfirmed {
            state.isServerUnconfirmed = true
        } catch let error as PendingChangesServerMarkerBroken {
            state.brokenServerMarker = error.pendingCount
        } catch {}
        return state
    }

    func reconnect() async throws { try await library.refresh() }
    func setActive(_ active: Bool) async { await library.setActive(active) }
    func acknowledgeReread() async { await library.acknowledgeReread() }
    func endSession() async { await library.endSession() }
    /// 로그아웃할 때 폰에 받아 둔 얼굴 벡터를 `work`의 앞뒤로 지운다(`HTTPLibrarySync.signOut`).
    func forgetFaceVectors(around work: @Sendable () async -> Void = {}) async { await library.signOut(around: work) }
    func dropApplied() async throws { try await sender.dropApplied() }
    func resend(_ changeId: PhotoChange.ID) async throws { try await sender.resend(changeId) }
    func discard(_ changeId: PhotoChange.ID) async throws -> DiscardedChange? { try await sender.discard(changeId) }
    func keep(_ discarded: DiscardedChange) async throws { try await sender.keep(discarded) }
    func setAsideUnreadable(fileName: String) async throws { try await sender.setAsideUnreadable(fileName: fileName) }
    func setAsideBrokenServerMarker() async throws { try await sender.setAsideBrokenServerMarker() }
}
