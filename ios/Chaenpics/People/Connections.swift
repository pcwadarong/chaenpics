import Foundation

/// 연결 보기의 가운데나 이웃. 사람, 반려동물, 태그다.
struct Connection: Identifiable, Hashable, Sendable {
    let tag: Tag
    /// 이웃이면 가운데와 함께 나온 장 수, 가운데면 나온 장 수 전부다.
    let photoCount: Int

    var id: Tag.ID { tag.id }
    var name: String { tag.name }
}

/// 가운데가 나온 여행 하나. 1일차, 2일차 같은 하위 폴더의 사진도 이 여행으로 센다.
struct ConnectionTrip: Identifiable, Sendable {
    /// 여행 목록의 한 줄과 같은 값이다. 대표 사진과 순서가 여행 목록과 같다.
    let trip: Trip
    /// 가운데가 이 여행에서 나온 장 수.
    let photoCount: Int
    /// 여행 폴더와 그 하위 폴더.
    let folderIds: Set<Folder.ID>

    var id: Folder.ID { trip.id }
    var name: String { trip.card.folder.name }
}

/// 하나를 가운데 두고 같은 사진에 나온 이웃과 여행. 저장하지 않고 볼 때마다 센다.
struct Connections: Sendable {
    static let neighborLimit = 10

    let center: Connection
    /// 사람과 반려동물이 먼저, 남는 자리에 태그다. 각각 함께 나온 사진이 많은 것부터.
    let neighbors: [Connection]
    /// 최근 여행부터.
    let trips: [ConnectionTrip]
}

extension People {
    /// 합쳐서 없어진 사람처럼 더는 없으면 nil이다. `hiding`은 휴지통으로 보내는 중인 사진이다(`BatchSender`).
    func connections(of center: Tag.ID, hiding: Set<Photo.ID> = []) -> Connections? {
        guard let tag = tags.first(where: { $0.id == center }) else { return nil }
        let photos = photos(of: center, hiding: hiding)
        return Connections(
            center: Connection(tag: tag, photoCount: photos.count),
            neighbors: neighbors(of: center, in: photos),
            trips: trips(in: photos)
        )
    }

    /// 최근에 찍은 순서다. 이웃이나 여행을 골랐으면 모두에 드는 사진만 남는다.
    func photos(of center: Tag.ID, with neighbor: Tag.ID?, in trip: ConnectionTrip?, hiding: Set<Photo.ID> = []) -> [Photo] {
        photos(of: center, hiding: hiding).filter { photo in
            let hasNeighbor = neighbor.map { photoTags.contains(PhotoTag(photoId: photo.id, tagId: $0)) } ?? true
            let isInTrip = trip.map { $0.folderIds.contains(photo.folderId) } ?? true
            return hasNeighbor && isInTrip
        }
    }

    private func photos(of center: Tag.ID, hiding: Set<Photo.ID>) -> [Photo] {
        let photos = photos(of: center)
        return hiding.isEmpty ? photos : photos.filter { !hiding.contains($0.id) }
    }

    private func neighbors(of center: Tag.ID, in photos: [Photo]) -> [Connection] {
        let photoIds = Set(photos.map(\.id))
        var countByTag: [Tag.ID: Int] = [:]
        // 숨긴 사람은 인물 탭처럼 이웃에도 나오지 않는다.
        for photoTag in photoTags
        where photoTag.tagId != center && photoIds.contains(photoTag.photoId) && !isHidden(photoTag.tagId) {
            countByTag[photoTag.tagId, default: 0] += 1
        }
        // 폴더와 필름은 넣지 않는다. 사진이 많은 `간직`이나 `받은 편지함`이 자리를 차지해서다(소유자 결정, 2026-12-29).
        let group = { (tag: Tag) in tag.kind.isPerson ? 0 : 1 }
        let neighbors = tags
            .compactMap { tag in countByTag[tag.id].map { Connection(tag: tag, photoCount: $0) } }
            .sorted {
                (group($0.tag), $1.photoCount, $0.name, $0.id) < (group($1.tag), $0.photoCount, $1.name, $1.id)
            }
        return Array(neighbors.prefix(Connections.neighborLimit))
    }

    /// 여행 목록과 같은 기준(`FolderTree.isTrip`, `Trip`)으로 찾고 같은 순서로 놓는다.
    private func trips(in photos: [Photo]) -> [ConnectionTrip] {
        let tree = FolderTree(folders: folders, photos: self.photos)
        var tripByFolder: [Folder.ID: Folder] = [:]
        for trip in folders where tree.isTrip(trip) {
            for folder in [trip] + tree.descendants(of: trip) { tripByFolder[folder.id] = trip }
        }
        var countByTrip: [Folder.ID: Int] = [:]
        for photo in photos {
            if let trip = tripByFolder[photo.folderId] { countByTrip[trip.id, default: 0] += 1 }
        }
        let trips = countByTrip.keys.compactMap(tree.folder).map { folder in
            let photos = tree.allPhotos(in: folder)
            return Trip(card: tree.card(for: folder), period: TripPeriod(days: photos.map { $0.localDay(of: $0.takenAt) }))
        }
        return trips.recentFirst.map { trip in
            ConnectionTrip(
                trip: trip, photoCount: countByTrip[trip.id] ?? 0,
                folderIds: Set(([trip.card.folder] + tree.descendants(of: trip.card.folder)).map(\.id))
            )
        }
    }
}

extension Connection {
    /// 이웃 상자의 이름 아래에 적는 글.
    var countLabel: String { "함께 \(photoCount.countText)" }

    /// "바다, 함께 8장"
    var spokenSummary: String { "\(name), 함께 \(photoCount.photoCountText)" }
}
