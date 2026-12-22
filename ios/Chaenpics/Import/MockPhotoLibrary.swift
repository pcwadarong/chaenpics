import Foundation
import ImageIO

/// 가짜 사진 앱. 실제 사진 대신 부르는 쪽이 만든 바이트를 원본으로 준다.
actor MockPhotoLibrary: PhotoLibrarySource {
    struct Item: Sendable {
        let asset: LibraryAsset
        let files: [(resource: LibraryResource, data: Data)]
    }

    private var items: [Item]
    /// 목록을 준 뒤에 더할 파일. 꺼내기 전에 사진 앱이 바뀐 것을 흉내 낸다.
    private var addedAfterListing: [LibraryAsset.ID: [(resource: LibraryResource, data: Data)]] = [:]
    private var state: LibraryAccess
    /// 확인창에서 사용자가 누를 답.
    private let answer: LibraryAccess
    private var unreadable: Set<Key> = []
    /// 원본을 꺼낸 순서. 이미 가져온 사진을 다시 읽지 않았는지 본다.
    private(set) var writes: [(id: LibraryAsset.ID, role: LibraryResource.Role)] = []
    /// 지우기 요청마다 넘어온 id. 지우면 안 되는 사진이 넘어오지 않았는지 본다.
    private(set) var eraseRequests: [[LibraryAsset.ID]] = []
    /// 사진 앱에서 고쳤거나 연속 촬영인 사진.
    private var cautions: [LibraryAsset.ID: LibraryCaution] = [:]
    /// iOS의 지우기 확인창에서 사용자가 누를 답.
    private var eraseAnswer = EraseAnswer.allow
    private var failsFilmScanReads = false

    enum EraseAnswer: Sendable {
        case allow
        /// 시스템 확인창에서 지우지 않기를 누른다.
        case decline
        /// 받아들였지만 이 사진은 남는다.
        case keep(Set<LibraryAsset.ID>)
        /// 사진 앱이 오류로 답하고 아무것도 지우지 않는다.
        case fail
    }

    private struct Key: Hashable {
        let id: LibraryAsset.ID
        let role: LibraryResource.Role
    }

    init(_ items: [Item], access: LibraryAccess = .authorized, answer: LibraryAccess = .authorized) {
        self.items = items
        state = access
        self.answer = answer
    }

    /// iCloud에서 받지 못한 것처럼 이 파일을 꺼내다 실패한다.
    func makeUnreadable(_ role: LibraryResource.Role, of id: LibraryAsset.ID) {
        unreadable.insert(Key(id: id, role: role))
    }

    /// `resources(of:)`가 목록을 돌려준 바로 뒤에 이 파일을 더한다.
    func add(_ file: (resource: LibraryResource, data: Data), afterListing id: LibraryAsset.ID) {
        addedAfterListing[id, default: []].append(file)
    }

    func answerErase(_ answer: EraseAnswer) { eraseAnswer = answer }

    /// 사진 앱에 새로 들어온 사진. 에어드롭으로 받은 것을 흉내 낸다.
    func append(_ item: Item) { items.append(item) }

    /// 켜면 필름 스캔 정보 읽기(`filmScanItems`)가 원본을 읽지 못한 것처럼 던진다.
    func failFilmScanReads(_ isFailing: Bool) { failsFilmScanReads = isFailing }

    func mark(_ id: LibraryAsset.ID, as caution: LibraryCaution?) { cautions[id] = caution }

    func access() -> LibraryAccess { state }

    func requestAccess() -> LibraryAccess {
        if state == .notDetermined { state = answer }
        return state
    }

    func assets(takenIn period: DateInterval) throws -> [LibraryAsset] {
        guard state.canRead else { throw LibraryReadError.noAccess }
        return items.map(\.asset).filter { $0.isTaken(in: period) }.sorted { $0.takenAt! < $1.takenAt! }
    }

    func assets(ids: [LibraryAsset.ID]) throws -> [LibraryAsset] {
        guard state.canRead else { throw LibraryReadError.noAccess }
        return ids.compactMap { id in items.first { $0.asset.id == id }?.asset }
    }

    func resources(of id: LibraryAsset.ID) throws -> [LibraryResource] {
        let listed = try item(id).files.map(\.resource)
        if let added = addedAfterListing.removeValue(forKey: id), let index = items.firstIndex(where: { $0.asset.id == id }) {
            items[index] = Item(asset: items[index].asset, files: items[index].files + added)
        }
        return listed
    }

    func write(_ resource: LibraryResource, of id: LibraryAsset.ID, to url: URL) throws {
        writes.append((id, resource.role))
        // `PhotoKitLibrary.write`와 같은 규칙으로 찾는다.
        let match = try PhotoKitLibrary.match(
            resource, in: try item(id).files, of: id, role: { $0.resource.role }, fileName: { $0.resource.fileName }
        )
        guard !unreadable.contains(Key(id: id, role: resource.role)) else { throw URLError(.notConnectedToInternet) }
        try match.data.write(to: url, options: .withoutOverwriting)
    }

    func deletionCautions(of ids: [LibraryAsset.ID]) throws -> [LibraryAsset.ID: LibraryCaution] {
        guard state.canRead else { throw LibraryReadError.noAccess }
        return items.filter { ids.contains($0.asset.id) }.reduce(into: [:]) { found, item in
            // `PhotoKitLibrary.caution`처럼 고친 사진과 연속 촬영을 먼저 알린다.
            let hasVideo = item.files.contains { $0.resource.role == .pairedVideo }
            found[item.asset.id] = cautions[item.asset.id] ?? (hasVideo ? .pairedVideo : nil)
        }
    }

    func filmScanItems(of assets: [LibraryAsset]) throws -> [FilmScanBatch.Item] {
        guard state.canRead else { throw LibraryReadError.noAccess }
        if failsFilmScanReads { throw LibraryReadError.missingOriginal(assets.first?.id ?? "") }
        return assets.compactMap { asset in
            guard let item = items.first(where: { $0.asset.id == asset.id }),
                  let original = item.files.first(where: { $0.resource.role == .original })
            else { return nil }
            return FilmScanBatch.Item(
                asset: item.asset, fileName: original.resource.fileName,
                original: CGImageSourceCreateWithData(original.data as CFData, nil)
            )
        }
    }

    private func remove(_ ids: [LibraryAsset.ID], keeping kept: Set<LibraryAsset.ID>) -> (erased: Int, remaining: Int) {
        let requested = Set(ids)
        let before = items.count
        items.removeAll { requested.contains($0.asset.id) && !kept.contains($0.asset.id) }
        return (before - items.count, items.count { requested.contains($0.asset.id) })
    }

    private func item(_ id: LibraryAsset.ID) throws -> Item {
        guard state.canRead else { throw LibraryReadError.noAccess }
        guard let item = items.first(where: { $0.asset.id == id }) else { throw LibraryReadError.assetGone(id) }
        return item
    }
}

extension MockPhotoLibrary: PhotoLibraryEraser {
    func erase(_ ids: [LibraryAsset.ID]) -> LibraryErasure {
        eraseRequests.append(ids)
        let (answer, kept): (LibraryErasure.Answer, Set<LibraryAsset.ID>) = switch eraseAnswer {
        case .allow: (.accepted, [])
        case let .keep(kept): (.accepted, kept)
        case .decline: (.declined, Set(ids))
        case .fail: (.failed, Set(ids))
        }
        let counts = remove(ids, keeping: kept)
        return LibraryErasure(answer: answer, erased: counts.erased, remaining: counts.remaining)
    }
}
