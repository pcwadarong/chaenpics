import Foundation

/// 연결 보기에서 가운데나 이웃에 놓이는 것.
enum ConnectionNode: Hashable, Sendable {
    case tag(Tag.ID)
    case folder(Folder.ID)
    /// 롤은 id가 없어서 든 사진으로 찾는다. 몇 장을 버려도 남은 사진으로 같은 롤을 찾는다.
    case roll(Set<Photo.ID>)

    func isSame(as other: ConnectionNode) -> Bool {
        if case .roll(let ids) = self, case .roll(let otherIds) = other { return !ids.isDisjoint(with: otherIds) }
        return self == other
    }
}

struct Connection: Identifiable, Hashable, Sendable {
    let node: ConnectionNode
    let name: String
    /// 이웃이면 가운데와 함께 나온 장 수, 가운데면 나온 장 수 전부다.
    let photoCount: Int

    var id: ConnectionNode { node }
}

/// 하나를 가운데 두고 같은 사진에 나온 이웃. 저장하지 않고 볼 때마다 센다.
struct Connections: Sendable {
    static let neighborLimit = 6

    let center: Connection
    /// 함께 나온 사진이 많은 것부터.
    let neighbors: [Connection]
}

extension People {
    /// 합쳐서 없어진 사람처럼 더는 없으면 nil이다.
    func connections(of node: ConnectionNode) -> Connections? {
        guard let name = name(of: node) else { return nil }
        let photos = photos(of: node)
        return Connections(
            center: Connection(node: node, name: name, photoCount: photos.count),
            neighbors: Array(neighbors(of: node, in: photos).prefix(Connections.neighborLimit))
        )
    }

    /// 최근에 찍은 순서다. `neighbor`가 있으면 둘 다에 드는 사진만 남는다.
    func photos(of node: ConnectionNode, with neighbor: ConnectionNode? = nil) -> [Photo] {
        let photos = switch node {
        case .tag(let id): photos(of: id)
        // 사진마다 폴더가 하나라, 하위 폴더의 사진은 하위 폴더의 것으로만 센다.
        case .folder(let id): photos.filter { $0.folderId == id }
        case .roll: photos.filter { [ids = roll(of: node)?.photoIds ?? []] in ids.contains($0.id) }
        }
        guard let neighbor else { return photos }
        let neighborIds = Set(self.photos(of: neighbor).map(\.id))
        return photos.filter { neighborIds.contains($0.id) }
    }

    private func neighbors(of center: ConnectionNode, in photos: [Photo]) -> [Connection] {
        let photoIds = Set(photos.map(\.id))
        var countByNode: [ConnectionNode: Int] = [:]
        // 숨긴 사람은 인물 탭처럼 이웃에도 나오지 않는다.
        for photoTag in photoTags where photoIds.contains(photoTag.photoId) && !isHidden(photoTag.tagId) {
            countByNode[.tag(photoTag.tagId), default: 0] += 1
        }
        for photo in photos { countByNode[.folder(photo.folderId), default: 0] += 1 }
        for roll in rolls {
            let count = roll.photoIds.intersection(photoIds).count
            if count > 0 { countByNode[.roll(roll.photoIds)] = count }
        }

        return countByNode
            .compactMap { node, count -> Connection? in
                guard !node.isSame(as: center), let name = name(of: node) else { return nil }
                return Connection(node: node, name: name, photoCount: count)
            }
            .sorted { ($1.photoCount, order(of: $0.node), $0.name) < ($0.photoCount, order(of: $1.node), $1.name) }
    }

    /// 함께 나온 수가 같을 때 놓는 순서. 사람과 반려동물이 먼저다.
    private func order(of node: ConnectionNode) -> Int {
        switch node {
        case .tag(let id): tags.first { $0.id == id }?.kind.chipOrder ?? 0
        case .folder: 10
        case .roll: 11
        }
    }

    private func name(of node: ConnectionNode) -> String? {
        switch node {
        case .tag(let id): return tags.first { $0.id == id }?.name
        case .folder(let id):
            guard let folder = folders.first(where: { $0.id == id }) else { return nil }
            // "1일차"만으로는 어느 여행인지 알 수 없다. 맨 위 폴더는 시안처럼 뺀다.
            let path = FolderTree(folders: folders, photos: []).path(to: folder).map(\.name)
            return path.count > 1 ? path.dropFirst().joined(separator: " / ") : folder.name
        case .roll: return roll(of: node).map { "롤 \($0.rollNo)" }
        }
    }

    private func roll(of node: ConnectionNode) -> FilmRoll? { rolls.first { node.isSame(as: .roll($0.photoIds)) } }
}

extension Connection {
    /// 이름 아래에 적는 글. 시안처럼 폴더와 필름은 종류를 적는다.
    var countLabel: String {
        switch node {
        case .tag: "함께 \(photoCount.countText)"
        case .folder: "폴더 · \(photoCount.countText)"
        case .roll: "필름 · \(photoCount.countText)"
        }
    }

    /// "바다, 함께 8장", "간직 폴더, 함께 2장"
    var spokenSummary: String {
        let kind = switch node {
        case .tag: ""
        case .folder: " 폴더"
        case .roll: " 필름"
        }
        return "\(name)\(kind), 함께 \(photoCount.photoCountText)"
    }
}
