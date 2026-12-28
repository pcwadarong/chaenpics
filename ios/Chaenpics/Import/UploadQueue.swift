import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 사진 앱의 사진을 한 장씩 서버에 올리는 큐. 사진마다 지금 단계를 `queue.json`에 남겨, 앱을 다시 열면 남은 것만 이어서 올린다.
/// 파일은 `HTTPUploadServer`가 백그라운드 세션으로 보내 앱이 멈춰도 이어진다. 앱을 깨우고 다시 `run`하는 것은 `UploadCenter`가 한다.
///
/// 사진 앱의 파일은 읽기만 한다. 지우는 것은 큐 폴더에 꺼낸 사본뿐이다.
actor UploadQueue {
    enum QueueError: Error, Equatable {
        /// 저장 파일을 읽지 못했다. 어디까지 올렸는지 모르니 아무것도 보내지 않고, 파일도 덮어쓰지 않는다.
        case storeDamaged
        /// `open()`을 먼저 불러야 한다.
        case notOpened
        /// 백그라운드에서 사진 앱의 원본을 꺼내거나 썸네일을 쓰지 못했거나, 서버에 닿지 못한 사진이 있다.
        /// 잠긴 폰, iCloud, 끊긴 연결처럼 다음에 깨거나 앱이 켜지면 풀릴 수 있어 실패로 남기지 않고 그 단계에 둔다.
        /// 다른 사진은 끝까지 올린 뒤에 던진다.
        case deferredToForeground
        /// 서버가 세션을 받지 않았거나 로그아웃된 채다(401). 이 사진과 남은 사진을 그 단계에 두고 멈춘다.
        /// 다시 로그인하면 이어서 올린다. 실패로 남기면 유일한 사본인 사진이 서버가 거절한 것처럼 보인다.
        case signedOut
        /// 큐 폴더에 적힌 서버가 이 서버가 아니다(폴더 이름의 해시가 겹쳤거나 누가 고쳤다). 남의 큐를 이 서버로 올리지 않는다.
        case otherServer
    }

    /// 저장 파일의 모양이 바뀌면 올린다. 다른 값이면 깨진 파일과 같게 멈춘다.
    /// 2판: 라이브 포토의 영상(`PreparedUpload.liveVideo`, `NewPhoto.liveVideo`)과 `UploadItem.mismatches`를 더했다.
    /// 1판은 받아들이되, 꺼내 둔 사진은 영상 없이 만든 값이라 버리고 사진 앱에서 다시 꺼낸다(`migrated(fromVersion1:)`).
    /// 3판: RAW와 함께 찍은 사진을 두 장으로 올린다(`PreparedUpload.raw`, `UploadItem.bundleId`).
    /// 2판의 꺼낸 사진 중 짝 파일을 빼 둔 것은 RAW 없이 만든 값이라 다시 꺼낸다(`migrated(fromVersion2:)`).
    /// 4판: "새 사진으로 저장"의 사본(`copies`)을 더했다. 3판은 사본이 없는 큐로 받아들인다.
    /// 판을 올려야 옛 빌드가 이 파일을 깨진 것으로 보고 멈춘다. 그대로 두면 옛 빌드가 사본을 모르는 채 다시 저장하고,
    /// 다음에 열 때 어느 사진도 가리키지 않는 폴더로 보고 그린 파일을 지운다.
    static let storeVersion = 4

    /// 서버가 파일이 다르다고 답하면 사진 앱에서 다시 꺼내 올린다. 이 횟수만큼 다르면 그만 시도한다.
    static let maxMismatches = 3

    private let directory: URL
    private let library: any PhotoLibrarySource
    let server: any UploadServer
    private let onChange: @Sendable ([UploadItem]) -> Void
    private var loaded: [UploadItem]?
    /// "새 사진으로 저장"의 사본. `loaded`와 같은 파일에 저장한다(`UploadQueue+EditCopies.swift`).
    private(set) var copies: [EditCopy] = []
    /// 이번에 연 뒤로 받아 둔 받은 편지함 id.
    private var inboxId: Folder.ID?
    /// actor는 기다리는 동안 다른 호출을 받는다. 두 `run`이 같은 사진을 함께 올리지 않게 막는다.
    private var isRunning = false
    /// `run`이 지금 다루는 사진. 상태를 바꾸기 전에 사진 앱에서 꺼내는 동안에도 `waiting`이라, 되돌리기가 이것을 빼면
    /// `run`이 끝에 상태를 쓸 자리를 잃는다.
    private var current: UploadItem.ID?

    /// `directory`에 `queue.json`과 꺼낸 파일(`files/`)을 둔다. `onChange`는 단계가 바뀌어 저장할 때마다 불린다.
    init(
        directory: URL, library: any PhotoLibrarySource, server: any UploadServer,
        onChange: @escaping @Sendable ([UploadItem]) -> Void = { _ in }
    ) {
        self.directory = directory
        self.library = library
        self.server = server
        self.onChange = onChange
    }

    /// 이 서버의 큐 폴더. 앱의 Application Support 아래 `UploadQueues/<서버 주소의 해시>`이고, 사진 사본이 들어 있어 iCloud 백업에서 뺀다.
    /// 다른 서버의 큐는 이어 올리지 않는다. 기록할 폴더(받은 편지함 id)와 올림 확인이 그 서버의 것이라, 섞이면 엉뚱한 폴더로 가거나
    /// 이 서버에 없는 사진을 이미 넣은 것으로 봐 다시 넣지 못한다. 다른 서버의 폴더는 지우지 않아서, 그 서버 빌드로 돌아가면 이어 올린다.
    /// 서버를 가르기 전의 큐(`UploadQueue/`)는 그 주인 서버의 큐로 옮긴다(`directory(for:in:lastServer:)`).
    static func standardDirectory(for server: URL) throws -> URL {
        try directory(
            for: server, in: URL.applicationSupportDirectory,
            lastServer: LibraryCache.legacyQueueServer(LibraryCache.standardDirectory)
        )
    }

    /// 큐 폴더 안에 이 큐가 어느 서버의 것인지 적은 파일. 폴더 이름은 해시라, 남은 폴더를 사람이 볼 때 이것으로 안다.
    static let serverFileName = "server"

    /// 해시하기 전에 주소의 표기를 맞춘다. 스킴과 호스트는 대소문자를 가리지 않고, 끝의 `/`는 같은 Worker를 가리킨다.
    /// 포트, 경로, 쿼리는 그대로 둔다. 다른 서버일 수 있어 같은 값으로 묶지 않는다.
    static func serverName(_ text: String) -> String {
        guard var components = URLComponents(string: text), components.scheme != nil, components.host != nil else { return text }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        while components.path.hasSuffix("/") { components.path.removeLast() }
        return components.string ?? text
    }

    /// `root` 아래에서 `server`의 큐 폴더를 정해 만든다.
    ///
    /// 서버를 가르기 전의 큐 `root/UploadQueue/`가 남아 있으면 지우지 않고 통째로 옮긴다. 옮길 곳은 옛 큐 안의 `server` 파일로 정한다.
    /// 그 파일이 없으면 먼저 `lastServer`(옛 빌드가 사진 목록 캐시에 적은 마지막 서버)를 거기 적고, 적은 뒤에만 옮긴다.
    /// 이미 적혀 있으면 바꾸지 않아서, 옮기기가 실패해 다음 실행에서 다시 와도 같은 곳으로 간다.
    /// 적지 못하면 던지고 옮기지 않는다. 그 사이 캐시 표시가 이 서버로 바뀌어도 `LibraryCache.legacyQueueServer`가 nil을 줘서
    /// 다음 실행은 주인을 모르는 큐로 본다. 이 서버로 잘못 정하지 않는다.
    /// - 주인이 이 서버면 이 서버의 큐가 되어 그대로 이어 올린다(같은 서버의 빌드를 새로 깐 때).
    /// - 다른 서버면 그 서버의 폴더로 간다. 이 서버에서는 올리지 않는다(staging 앱을 지우지 않고 prod 앱으로 덮은 때).
    /// - 모르거나 옮길 자리에 이미 큐가 있으면 `legacy-<UUID>`로 옆에 둔다. 어느 서버로도 올리지 않는다.
    static func directory(for server: URL, in root: URL, lastServer: String?) throws -> URL {
        let fileManager = FileManager.default
        let legacy = root.appending(path: "UploadQueue", directoryHint: .isDirectory)
        let hasLegacy = fileManager.fileExists(atPath: legacy.path(percentEncoded: false))
        var owner: String?
        if hasLegacy {
            let ownerFile = legacy.appending(path: serverFileName)
            if let saved = try? String(contentsOf: ownerFile, encoding: .utf8) {
                owner = serverName(saved)
            } else if let lastServer {
                let name = serverName(lastServer)
                try Data(name.utf8).write(to: ownerFile, options: .atomic)
                owner = name
            }
        }

        let parent = root.appending(path: "UploadQueues", directoryHint: .isDirectory)
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = parent
        try excluded.setResourceValues(values)

        if hasLegacy {
            let owned = owner.map { folder(named: $0, in: parent) }
            let target = owned.flatMap { fileManager.fileExists(atPath: $0.path(percentEncoded: false)) ? nil : $0 }
                ?? parent.appending(path: "legacy-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
            // 같은 볼륨 안의 이름 바꾸기라 반쯤 옮겨진 채 남지 않는다. 실패하면 던져서 이번에는 어느 큐도 돌리지 않는다.
            // 주인을 적은 큐는 그 파일째 옮겨져 옮긴 곳의 `server`가 된다.
            try fileManager.moveItem(at: legacy, to: target)
        }

        let name = serverName(server.absoluteString)
        let mine = folder(named: name, in: parent)
        try fileManager.createDirectory(at: mine, withIntermediateDirectories: true)
        let marker = mine.appending(path: serverFileName)
        if let saved = try? String(contentsOf: marker, encoding: .utf8) {
            guard serverName(saved) == name else { throw QueueError.otherServer }
        } else {
            try Data(name.utf8).write(to: marker, options: .atomic)
        }
        return mine
    }

    private static func folder(named server: String, in parent: URL) -> URL {
        let hash = SHA256.hash(data: Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return parent.appending(path: hash, directoryHint: .isDirectory)
    }

    var items: [UploadItem] { loaded ?? [] }
    /// 연 뒤의 사진. 열기 전이면 nil이다.
    var loadedItems: [UploadItem]? { loaded }
    var summary: UploadSummary { UploadSummary(items) }

    private var storeURL: URL { directory.appending(path: "queue.json") }
    var filesURL: URL { directory.appending(path: "files", directoryHint: .isDirectory) }

    // MARK: 열기와 저장

    private struct Store: Codable {
        let version: Int
        let items: [UploadItem]
        /// 3판까지는 없다.
        var copies: [EditCopy]? = nil
    }

    /// 저장 파일을 읽는다. 없으면 빈 큐다. 어느 사진도 가리키지 않는 꺼낸 파일(꺼내다 앱이 꺼진 것)은 지운다.
    func open() throws {
        guard loaded == nil else { return }
        try FileManager.default.createDirectory(at: filesURL, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: storeURL.path) {
            guard let data = try? Data(contentsOf: storeURL),
                  let store = try? JSONDecoder().decode(Store.self, from: data)
            else { throw QueueError.storeDamaged }
            switch store.version {
            case Self.storeVersion:
                copies = store.copies ?? []
                loaded = store.items
            case 3:
                try save(store.items)
            case 1:
                // 바로 지금 판으로 남긴다. 아래에서 버린 사본 폴더가 지워진다.
                try save(Self.migrated(fromVersion2: Self.migrated(fromVersion1: store.items)))
            case 2:
                try save(Self.migrated(fromVersion2: store.items))
            default:
                throw QueueError.storeDamaged
            }
        } else {
            loaded = []
        }
        // 사본은 끝난 것도 넣는다. 끝나면 폴더를 이미 지웠고, 남아 있다면 지우다 실패한 것이라 다음에 치워도 늦지 않다.
        let used = Set(items.compactMap { $0.prepared?.folder } + copies.map(\.folder))
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: filesURL.path)) ?? [] where !used.contains(folder) {
            try? FileManager.default.removeItem(at: filesURL.appending(path: folder))
        }
    }

    private func save(_ items: [UploadItem]) throws {
        try save(items, copies: copies)
    }

    /// 사진과 사본을 한 파일에 같이 쓴다. 쓰지 못하면 들고 있는 값도 바꾸지 않는다.
    func save(_ items: [UploadItem], copies: [EditCopy]) throws {
        let data = try JSONEncoder().encode(Store(version: Self.storeVersion, items: items, copies: copies))
        try data.write(to: storeURL, options: .atomic)
        loaded = items
        self.copies = copies
        onChange(items)
    }

    /// 1판의 꺼낸 값에는 라이브 포토의 영상이 없다. 그대로 보내면 서버가 400으로 거절해, 꺼낸 단계만 버린다.
    /// 대기는 그대로, 실패는 실패로 두되 다시 시도할 때 사진 앱에서 다시 꺼낸다. 끝난 사진은 건드리지 않는다.
    static func migrated(fromVersion1 items: [UploadItem]) -> [UploadItem] {
        items.map { item in
            var item = item
            switch item.state {
            case .prepared: item.state = .waiting
            case let .failed(failure, .some): item.state = .failed(failure, prepared: nil)
            default: break
            }
            return item
        }
    }

    /// 2판은 RAW 짝을 원본 하나와 빼 둔 짝 파일로 꺼냈다. 그대로 보내면 RAW가 묶음 없이 혼자 기록되거나
    /// JPEG 없이 RAW만 원본이 되어, 꺼낸 단계만 버리고 다시 꺼낸다. 짝 파일이 없는 사진과 끝난 사진은 그대로 둔다.
    /// 2판으로 이미 기록을 마친 사진의 RAW는 다시 올릴 길이 없다. 2판은 실제로 올린 적이 없어 그런 사진이 없다.
    static func migrated(fromVersion2 items: [UploadItem]) -> [UploadItem] {
        items.map { item in
            var item = item
            switch item.state {
            case let .prepared(prepared) where prepared.leftOut.contains(.alternate): item.state = .waiting
            case let .failed(failure, prepared?) where prepared.leftOut.contains(.alternate): item.state = .failed(failure, prepared: nil)
            default: break
            }
            return item
        }
    }

    private func update(
        _ id: UploadItem.ID, mismatches: Int? = nil, bundleId: String? = nil, to state: UploadItem.State
    ) throws {
        guard var items = loaded, let index = items.firstIndex(where: { $0.id == id }) else { throw QueueError.notOpened }
        items[index].state = state
        if let mismatches { items[index].mismatches = mismatches }
        if let bundleId { items[index].bundleId = bundleId }
        try save(items)
    }

    // MARK: 넣기와 다시 시도

    /// 큐에 없는 사진만 뒤에 더한다. 이미 있는 사진은 상태와 롤 정보를 그대로 둔다. 더한 장 수를 돌려준다.
    /// `film`에 있는 사진은 필름 스캔으로 기록한다.
    @discardableResult
    func add(_ assets: [LibraryAsset], film: [LibraryAsset.ID: FilmScanInfo] = [:]) throws -> Int {
        guard let current = loaded else { throw QueueError.notOpened }
        var seen = Set(current.map(\.id))
        let added = assets.filter { seen.insert($0.id).inserted }.map {
            UploadItem(asset: $0, state: .waiting, film: film[$0.id])
        }
        if !added.isEmpty { try save(current + added) }
        return added.count
    }

    /// 실패한 것만 다시 올릴 차례로 돌린다. 꺼낸 파일이 바뀌었으면 사진 앱에서 다시 꺼낸다. 돌린 장 수를 돌려준다.
    @discardableResult
    func retryFailed() throws -> Int {
        guard var items = loaded else { throw QueueError.notOpened }
        var count = 0
        for index in items.indices {
            guard case let .failed(failure, prepared) = items[index].state else { continue }
            if failure == .fileChanged, let prepared {
                try? FileManager.default.removeItem(at: filesURL.appending(path: prepared.folder))
                items[index].state = .waiting
            } else {
                items[index].state = prepared.map { .prepared($0) } ?? .waiting
            }
            count += 1
        }
        if count > 0 { try save(items) }
        return count
    }

    /// 그만 시도한 사진(`keepsMismatching`, `recordedWithoutLiveVideo`, `recordedOutsideBundle`)을 처음부터 다시 올릴 차례로 돌린다.
    /// 서버에서 겹치던 사진을 지웠다면 이번에는 올라갈 수 있다. 다른 이유는 다시 해도 같아서 돌리지 않는다.
    @discardableResult
    func retryStopped(_ id: UploadItem.ID) throws -> Bool {
        guard var items = loaded else { throw QueueError.notOpened }
        guard let index = items.firstIndex(where: { $0.id == id }), items[index].canRetryStopped else { return false }
        items[index].state = .waiting
        items[index].mismatches = 0
        try save(items)
        return true
    }

    /// 올릴 수 없는 사진을 큐에서 치운다. 사진 앱의 사진은 그대로고, 큐에 없으니 다음에 새 사진으로 다시 센다.
    /// 다만 묶음의 한 장이 이미 서버에 있으면 새 사진 세기가 사진 앱 id로 빼서 다시 세지 않는다(`[UploadItem].stoppedExplanation`).
    /// 올리는 중이거나 기록된 사진은 치우지 않는다. 기록은 사진 앱에서 지워도 되는지의 근거다(15-I6).
    @discardableResult
    func remove(_ id: UploadItem.ID) throws -> Bool {
        guard var items = loaded else { throw QueueError.notOpened }
        guard let index = items.firstIndex(where: { $0.id == id }), case .notUploadable = items[index].state else { return false }
        items.remove(at: index)
        try save(items)
        return true
    }

    /// 방금 넣은 사진 중 아직 올리기 시작하지 않은 것(`waiting`)을 큐에서 뺀다. 뺀 장 수를 돌려준다.
    /// `run`이 지금 꺼내는 사진과 이미 꺼냈거나 올린 사진은 두고, 사진 앱의 사진은 건드리지 않는다.
    @discardableResult
    func cancel(_ ids: some Collection<UploadItem.ID>) throws -> Int {
        guard let items = loaded else { throw QueueError.notOpened }
        let ids = Set(ids)
        let kept = items.filter { item in
            !(ids.contains(item.id) && item.state == .waiting && item.id != current)
        }
        let count = items.count - kept.count
        if count > 0 { try save(kept) }
        return count
    }

    // MARK: 올리기

    /// 남은 사진을 차례로 올린다. 한 장이 실패해도 다음 장으로 넘어간다.
    /// `known`은 서버에 이미 있는 사진(휴지통은 빼고)이다. 같은 사진 앱 id나 같은 원본 해시면 꺼내지 않는다.
    /// 실행 중에는 `POST /photos`까지 성공한 사진만 `known`에 더한다. 꺼내기만 한 사진을 더하면, 그 사진이 실패했을 때
    /// 같은 바이트의 다른 사진이나 다시 시도한 그 사진이 서버에 없는데도 건너뛴 것으로 끝난다.
    /// 사진 앱에 접근할 수 없거나 취소되면 그 자리에서 멈추고, 그 사진은 다음에 이어서 한다.
    /// 이미 도는 중이면 바로 돌아온다. 도는 쪽이 새로 넣은 사진과 다시 시도로 돌린 사진까지 올린다.
    /// 사진 앱에서 꺼내다 실패하거나 서버에 닿지 못한 그때 `isInBackground`가 참이면 실패로 남기지 않고 그 사진만 미룬다.
    /// 미룬 사진은 이번 run에서 다시 잡지 않고, 남은 사진을 다 올린 뒤 `deferredToForeground`를 던진다.
    /// 도는 중에 앱이 앞뒤로 오가서, 시작할 때가 아니라 실패한 때의 상태로 정한다.
    func run(known: KnownOriginals, isInBackground: @escaping @Sendable () async -> Bool = { false }) async throws {
        guard loaded != nil else { throw QueueError.notOpened }
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        var known = known
        var deferred: Set<UploadItem.ID> = []
        var deferredCopies: Set<EditCopy.ID> = []
        let reader = LibraryReader(source: library, directory: filesURL)
        while true {
            try Task.checkCancellation()
            // 사본은 사용자가 방금 저장을 누른 것이라 남은 사진 앱의 사진보다 먼저 올린다. 사진마다 다시 보아 도는 중에 넣은 것도 끼어든다.
            if let copy = copies.first(where: { $0.isPending && !deferredCopies.contains($0.id) }) {
                if try await send(copy, isInBackground: isInBackground) == .deferred { deferredCopies.insert(copy.id) }
                continue
            }
            guard let item = items.first(where: { $0.isPending && !deferred.contains($0.id) }) else { break }
            current = item.id
            defer { current = nil }
            let outcome: Outcome
            switch item.state {
            case .waiting:
                outcome = try await prepare(item, reader: reader, known: known, isInBackground: isInBackground)
            case let .prepared(prepared):
                outcome = try await send(item, prepared, known: &known, isInBackground: isInBackground)
            default:
                outcome = .done
            }
            if outcome == .deferred { deferred.insert(item.id) }
        }
        if !deferred.isEmpty || !deferredCopies.isEmpty { throw QueueError.deferredToForeground }
    }

    /// 한 장을 한 단계 진행한 결과. `deferred`는 상태를 바꾸지 않고 다음 run으로 넘긴 것이다.
    enum Outcome { case done, deferred }

    private func prepare(
        _ item: UploadItem, reader: LibraryReader, known: KnownOriginals, isInBackground: @Sendable () async -> Bool
    ) async throws -> Outcome {
        let read: ReadAsset
        // `LibraryReader`는 읽은 사진을 `known`에 더한다. 서버에 기록되기 전이라 사본에 더하게 하고 버린다.
        // 묶음 번호가 있으면 RAW 짝을 꺼낸 적이 있다. JPEG만 기록된 뒤 다시 꺼내는 것일 수 있어, 이미 있다고 건너뛰면
        // RAW가 영영 올라가지 않는다. 이미 기록된 쪽은 `POST /photos`가 같은 번호인지 확인한다.
        var readerKnown = item.bundleId == nil ? known : KnownOriginals()
        do {
            switch try await reader.read(item.asset, known: &readerKnown) {
            case .alreadyImported:
                try update(item.id, to: .skipped(.alreadyImported))
                return .done
            case let .duplicate(duplicate):
                try update(item.id, to: .skipped(.duplicate(
                    sha256: duplicate.sha256, unreadCompanions: duplicate.unreadCompanions.map(\.role)
                )))
                return .done
            case let .read(asset):
                read = asset
            }
        } catch let error as LibraryReadError {
            switch error {
            case .noAccess: throw error
            case .assetGone: try update(item.id, to: .notUploadable(.assetGone))
            case .missingOriginal: try update(item.id, to: .notUploadable(.missingOriginal))
            case .multipleOriginals: try update(item.id, to: .notUploadable(.multipleOriginals))
            case .sameNamedResources: try update(item.id, to: .notUploadable(.sameNamedResources))
            }
            return .done
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if await isInBackground() { return .deferred }
            try update(item.id, to: .failed(.libraryUnreadable, prepared: nil))
            return .done
        }

        do {
            let thumbnails = try await Thumbnails.make(for: read)
            guard let small = thumbnails[.small], let large = thumbnails[.large] else { throw ThumbnailError.notWritten }
            let video = Self.liveVideo(in: read)
            // 번호는 처음 꺼낼 때 한 번 만들고 저장해 둔다. 다시 꺼내도 같은 번호라야 먼저 기록된 쪽과 묶인다.
            let bundleId = read.raw == nil ? nil : item.bundleId ?? UUID().uuidString
            var photo = Self.newPhoto(read)
            if let film = item.film { photo = photo.filmScan(film) }
            photo.bundleId = bundleId
            let prepared = PreparedUpload(
                folder: read.folder.lastPathComponent, original: read.original.url.lastPathComponent,
                thumbSmall: small.lastPathComponent, thumbLarge: large.lastPathComponent,
                photo: photo, leftOut: read.files.dropFirst().filter { $0 != video }.map(\.role),
                liveVideo: video?.url.lastPathComponent,
                raw: read.raw.map { PreparedRaw(file: $0.url.lastPathComponent, photo: Self.rawPhoto($0, pairedWith: photo)) }
            )
            try update(item.id, bundleId: bundleId, to: .prepared(prepared))
        } catch {
            try? FileManager.default.removeItem(at: read.folder)
            switch error {
            case is CancellationError: throw error
            case ThumbnailError.undecodable: try update(item.id, to: .notUploadable(.undecodable))
            default:
                if await isInBackground() { return .deferred }
                try update(item.id, to: .failed(.thumbnailNotWritten, prepared: nil))
            }
        }
        return .done
    }

    private func send(
        _ item: UploadItem, _ prepared: PreparedUpload, known: inout KnownOriginals, isInBackground: @Sendable () async -> Bool
    ) async throws -> Outcome {
        let folder = filesURL.appending(path: prepared.folder, directoryHint: .isDirectory)
        let files = ([prepared.original, prepared.thumbSmall, prepared.thumbLarge] + [prepared.liveVideo, prepared.raw?.file].compactMap(\.self))
            .map { folder.appending(path: $0) }
        // 꺼낸 파일이 없어졌으면 사진 앱에서 다시 꺼낸다.
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            try? FileManager.default.removeItem(at: folder)
            try update(item.id, to: .waiting)
            return .done
        }
        do {
            let file = { (name: String) in folder.appending(path: name) }
            // JPEG를 먼저 기록한다. RAW에서 멈추면 JPEG만 혼자 보이고, 다시 시도하면 같은 번호로 RAW가 붙는다.
            let picture = try await upload(
                prepared.photo, original: file(prepared.original), thumbSmall: file(prepared.thumbSmall),
                thumbLarge: file(prepared.thumbLarge), liveVideo: prepared.liveVideo.map(file)
            )
            var recorded = RecordedUpload(
                photoId: picture.photo.id, sha256: prepared.photo.sha256, wasDuplicate: picture.wasDuplicate,
                inTrash: picture.photo.deletedAt != nil, leftOut: prepared.leftOut
            )
            if let raw = prepared.raw {
                let rawRecord = try await upload(
                    raw.photo, original: file(raw.file), thumbSmall: file(prepared.thumbSmall),
                    thumbLarge: file(prepared.thumbLarge), liveVideo: nil
                )
                recorded.raw = RecordedRaw(photoId: rawRecord.photo.id, sha256: raw.photo.sha256, inTrash: rawRecord.photo.deletedAt != nil)
            }
            try update(item.id, to: .recorded(recorded))
            known.insert(assetId: item.id, hash: recorded.sha256)
            if let raw = recorded.raw { known.insert(assetId: item.id, hash: raw.sha256) }
            try? FileManager.default.removeItem(at: folder)
        } catch is CancellationError {
            throw CancellationError()
        } catch APIError.server(status: 409, code: "live_video_not_recorded") {
            try? FileManager.default.removeItem(at: folder)
            try update(item.id, to: .notUploadable(.recordedWithoutLiveVideo))
        } catch PhotoRepositoryError.liveVideoErased, APIError.server(status: 409, code: "live_video_erased") {
            // 다시 올려도 같아서 실패로 남기지 않는다. 기록된 것으로 보지 않으니 사진 앱의 라이브 포토도 지우지 않는다.
            try? FileManager.default.removeItem(at: folder)
            try update(item.id, to: .notUploadable(.liveVideoErased))
        } catch is OutsideBundle {
            try? FileManager.default.removeItem(at: folder)
            try update(item.id, to: .notUploadable(.recordedOutsideBundle))
        } catch APIError.server(status: 409, code: "bundle_mismatch") {
            try? FileManager.default.removeItem(at: folder)
            try update(item.id, to: .notUploadable(.bundleMismatch))
        } catch APIError.server(status: 401, _) {
            throw QueueError.signedOut
        } catch {
            let failure = Self.failure(error)
            // 뒤에서 깨어난 짧은 시간에 연결이 끊기면 사본과 꺼낸 단계를 그대로 두고 다음에 깰 때 다시 보낸다.
            // 실패로 남기면 사용자가 다시 시도를 누를 때까지 멈춘다.
            if failure == .unreachable, await isInBackground() { return .deferred }
            guard failure == .fileChanged else {
                try update(item.id, to: .failed(failure, prepared: prepared))
                return .done
            }
            // 다시 꺼내도 다르면 같은 실패가 끝없이 되풀이된다. 몇 번 뒤에는 이유를 남기고 그만둔다.
            let mismatches = item.mismatches + 1
            if mismatches >= Self.maxMismatches { try? FileManager.default.removeItem(at: folder) }
            try update(item.id, mismatches: mismatches, to: mismatches >= Self.maxMismatches
                ? .notUploadable(.keepsMismatching) : .failed(failure, prepared: prepared))
        }
        return .done
    }

    /// api/README "업로드"의 순서. 다시 요청하는 경우는 둘이고, 합쳐 두 번까지다.
    /// - 서명된 주소가 만료돼 403이면 주소를 다시 받아 남은 파일만 올린다.
    /// - `POST /photos`가 409 `upload_incomplete`면(기록 중에 같은 영상이 비워짐) `POST /uploads`부터 다시 해 없는 파일을 올린다.
    /// 묶음이면 기록된 사진의 번호가 보낸 번호와 같아야 성공이다. 이미 기록된 사진은 서버가 번호를 바꾸지 않고 200으로 답한다.
    func upload(
        _ photo: NewPhoto, original: URL, thumbSmall: URL, thumbLarge: URL, liveVideo: URL?
    ) async throws -> (photo: RecordedPhoto, wasDuplicate: Bool) {
        var wasDuplicate = false
        for attempt in 0..<3 {
            let isLast = attempt == 2
            let answer = try await server.requestUploads(
                sha256: photo.sha256, fileName: photo.fileName, liveVideoSha256: photo.liveVideo?.sha256
            )
            switch answer {
            case .exists:
                // 파일은 건너뛰되, R2의 원본(과 영상)이 폰의 것과 같은지는 아래 `POST /photos`가 확인한다.
                wasDuplicate = true
            case let .upload(signedOriginal, signedSmall, signedLarge, signedVideo):
                // 서버가 영상 주소를 줬는데 영상 파일이 없으면 보낼 수 없다. 원본은 마지막에 올린다.
                var expired = false
                puts: for (signed, url) in [
                    (signedSmall, thumbSmall), (signedLarge, thumbLarge), (signedVideo, liveVideo), (signedOriginal, original),
                ] {
                    guard let signed else { continue }
                    guard let url else { throw APIError.invalidResponse(status: 200) }
                    try Task.checkCancellation()
                    let status = try await server.put(signed, file: url)
                    // 412는 같은 키가 이미 있다는 뜻이라 성공이다. 키가 내용 해시라 덮어쓰지 않는다.
                    if (200..<300).contains(status) || status == 412 { continue }
                    if status == 403, !isLast {
                        expired = true
                        break puts
                    }
                    throw PutRejected(status: status)
                }
                if expired { continue }
            }
            let recorded: RecordedPhoto
            do {
                recorded = try await record(photo)
            } catch APIError.server(status: 409, code: "upload_incomplete") where !isLast {
                continue
            }
            guard recorded.sha256 == photo.sha256 else { throw APIError.invalidResponse(status: 200) }
            if let bundleId = photo.bundleId, recorded.bundleId != bundleId { throw OutsideBundle() }
            // 묶음은 서버의 번호가 이 큐가 만든 번호와 같을 때만 여기 온다. 그러니 이미 있던 것은 다시 시도하기 전에
            // 이 사진이 올린 반쪽이고, 따로 있던 중복이 아니다.
            return (recorded, wasDuplicate && photo.bundleId == nil)
        }
        // 마지막 차례는 `continue`하지 않고 던져서 여기 오지 않는다.
        throw APIError.invalidResponse(status: 0)
    }

    /// 고른 폴더에 기록한다. 고른 폴더를 그사이 지웠으면 받은 편지함에 넣는다. 실패로 남기면 다시 시도해도 같은 폴더라 계속 실패한다.
    /// 서버의 404는 `folder_ids`를 함께 줘서 `PhotoRepositoryError.folderNotFound`로 온다(`ServerError`). 옛 서버처럼 값 없이 오면 `APIError.server`다.
    private func record(_ photo: NewPhoto) async throws -> RecordedPhoto {
        guard let folderId = photo.folderId else { return try await server.record(photo, in: try await inboxFolderId()) }
        do {
            return try await server.record(photo, in: folderId)
        } catch PhotoRepositoryError.folderNotFound, APIError.server(status: 404, code: "folder_not_found") {
            return try await server.record(photo, in: try await inboxFolderId())
        }
    }

    private func inboxFolderId() async throws -> Folder.ID {
        if let inboxId { return inboxId }
        let id = try await server.inboxFolderId()
        inboxId = id
        return id
    }

    private struct PutRejected: Error { let status: Int }
    /// 기록된 사진의 묶음 번호가 보낸 것과 다르다(`NotUploadable.recordedOutsideBundle`).
    private struct OutsideBundle: Error {}

    static func failure(_ error: any Error) -> UploadFailure {
        switch error {
        case let error as PutRejected where error.status == 400: .fileChanged
        case let error as PutRejected: .rejected(status: error.status, code: "r2")
        case APIError.unreachable: .unreachable
        case APIError.server(status: 409, code: "original_mismatch"), APIError.server(status: 409, code: "live_video_mismatch"): .fileChanged
        case APIError.server(status: 409, code: "live_video_purging"): .purging
        case let APIError.server(status, code): .rejected(status: status, code: code)
        case let APIError.invalidResponse(status): .rejected(status: status, code: "invalid_response")
        case PhotoRepositoryError.photoPurging: .purging
        case let error as PhotoRepositoryError: .rejected(status: 0, code: "\(error)")
        default: .rejected(status: 0, code: "unknown")
        }
    }

    // MARK: 사진 정보

    /// 꺼낸 원본과 사진 앱의 정보로 `POST /photos`의 값을 만든다.
    /// 라이브 포토는 짧은 영상이 있을 때만 `live`로 기록한다. 서버는 영상 없는 `live`를 받지 않고,
    /// 사진 앱에 영상 파일이 없으면 폰에서 지워도 잃을 영상이 없어 사진으로 기록한다.
    static func newPhoto(_ read: ReadAsset, timeZone: TimeZone = .current, now: Date = .now) -> NewPhoto {
        let asset = read.asset
        let original = read.original
        let takenAt = asset.takenAt ?? now
        let type = UTType(original.uti)
        let isVideo = type?.conforms(to: .movie) == true
        let video = liveVideo(in: read)
        return NewPhoto(
            sha256: original.sha256, md5: original.md5,
            fileName: fileName(original.fileName, type: type),
            mime: type?.preferredMIMEType ?? "application/octet-stream",
            bytes: original.bytes, width: asset.width, height: asset.height,
            durationMs: isVideo ? asset.duration.map { Int($0 / .milliseconds(1)) } : nil,
            kind: video != nil ? .live : asset.kind == .live ? .photo : asset.kind,
            takenAtOriginal: Date(timeIntervalSince1970: takenAt.timeIntervalSince1970.rounded(.down)),
            tzOffset: (isVideo ? nil : exifOffset(Thumbnails.picture(in: read).url)) ?? timeZone.secondsFromGMT(for: takenAt) / 60,
            lat: asset.location?.lat, lng: asset.location?.lng, sourceAssetId: asset.id,
            liveVideo: video.map { NewPhoto.StoredFile(sha256: $0.sha256, bytes: $0.bytes, md5: $0.md5) }
        )
    }

    /// RAW 쪽 사진. 찍은 때, 위치, 크기, 시차는 같은 순간의 JPEG 것을 그대로 쓴다.
    static func rawPhoto(_ raw: ReadFile, pairedWith picture: NewPhoto) -> NewPhoto {
        let type = UTType(raw.uti)
        return NewPhoto(
            sha256: raw.sha256, md5: raw.md5, fileName: fileName(raw.fileName, type: type),
            mime: type?.preferredMIMEType ?? "application/octet-stream", bytes: raw.bytes,
            width: picture.width, height: picture.height, durationMs: nil, kind: .photo,
            takenAtOriginal: picture.takenAtOriginal, tzOffset: picture.tzOffset, lat: picture.lat, lng: picture.lng,
            sourceAssetId: picture.sourceAssetId, bundleId: picture.bundleId
        )
    }

    /// 라이브 포토의 짧은 영상. 원본이 사진일 때만 쓴다.
    static func liveVideo(in read: ReadAsset) -> ReadFile? {
        guard UTType(read.original.uti)?.conforms(to: .image) == true else { return nil }
        return read.files.first { $0.role == .pairedVideo }
    }

    /// 서버는 확장자로 저장 키를 정한다. 사진 앱의 이름에 확장자가 없으면 형식에서 붙인다.
    static func fileName(_ name: String, type: UTType?) -> String {
        guard (name as NSString).pathExtension.isEmpty, let ext = type?.preferredFilenameExtension else { return name }
        return "\(name).\(ext)"
    }

    /// EXIF의 `OffsetTimeOriginal`("+09:00"). 사진 앱은 찍은 곳의 시차를 주지 않는다.
    static func exifOffset(_ url: URL) -> Int? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any],
              let text = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
        else { return nil }
        return offsetMinutes(text)
    }

    static func offsetMinutes(_ text: String) -> Int? {
        let parts = text.dropFirst().split(separator: ":")
        guard let sign = text.first.flatMap({ $0 == "+" ? 1 : $0 == "-" ? -1 : nil }),
              parts.count == 2,
              // `Int`는 "+5"나 "-5"도 읽어서 "-+5:00"이 -5시간이 된다. 숫자만 받는다.
              parts.allSatisfy({ $0.allSatisfy { ("0"..."9").contains($0) } }),
              let hours = Int(parts[0]), let minutes = Int(parts[1]),
              // 곱하기 전에 시를 막는다. 아주 큰 시는 `hours * 60`에서 넘쳐 앱이 죽는다.
              (0...14).contains(hours), (0...59).contains(minutes)
        else { return nil }
        let offset = sign * (hours * 60 + minutes)
        // 서버가 받는 범위(-12:00 ~ +14:00).
        return (-12 * 60...14 * 60).contains(offset) ? offset : nil
    }
}

private extension UploadItem {
    var prepared: PreparedUpload? {
        switch state {
        case let .prepared(prepared): prepared
        case let .failed(_, prepared): prepared
        default: nil
        }
    }
}
