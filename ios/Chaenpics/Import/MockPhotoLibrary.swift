import Foundation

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

    private func item(_ id: LibraryAsset.ID) throws -> Item {
        guard state.canRead else { throw LibraryReadError.noAccess }
        guard let item = items.first(where: { $0.asset.id == id }) else { throw LibraryReadError.assetGone(id) }
        return item
    }
}
