import MapKit

/// 지도에 보이는 범위의 사진을 칸마다 하나의 네모 핀으로 묶은 것.
///
/// - 칸은 세계 지도에 고정된 격자다. 지도를 옮기기만 하면 핀의 묶음은 그대로이고, 확대하면 칸이 작아져 다시 묶인다.
/// - 보이는 범위 밖의 사진은 어느 핀에도 세지 않는다. 그래서 핀의 장 수를 모두 더하면 `photoIds.count`와 같다.
/// - 휴지통에 있는 사진과 위치가 없는 사진은 넣지 않는다. 위치가 없는 사진은 `unlocatedCount`로만 센다.
struct PhotoPins: Sendable {
    let pins: [PhotoPin]
    /// 핀에 든 사진 전부. 지도 아래 그리드가 이 사진만 보여 준다.
    let photoIds: Set<Photo.ID>
    /// 위치가 없어 지도에 올리지 못한 사진 수. 보이는 범위와 상관없다.
    let unlocatedCount: Int

    /// - Parameters:
    ///   - photos: 검색 결과 사진. 순서는 핀 안의 `photoIds` 순서로 그대로 남는다.
    ///   - visible: 화면에 보이는 지도 범위.
    ///   - cellSize: 묶는 칸 한 변의 길이. `visible`과 같은 지도 단위(MKMapPoint)다.
    init(photos: [Photo], in visible: MKMapRect, cellSize: Double) {
        var unlocated = 0
        var members: [Cell: [(photo: Photo, point: MKMapPoint)]] = [:]
        var order: [Cell] = []
        for photo in photos where photo.deletedAt == nil {
            guard let location = photo.location else {
                unlocated += 1
                continue
            }
            guard let point = Self.point(location, in: visible) else { continue }
            let cell = Cell(x: Int((point.x / cellSize).rounded(.down)), y: Int((point.y / cellSize).rounded(.down)))
            if members[cell] == nil { order.append(cell) }
            members[cell, default: []].append((photo, point))
        }
        pins = order.map { cell in PhotoPin(cell: cell, members: members[cell] ?? []) }
        photoIds = Set(pins.flatMap(\.photoIds))
        unlocatedCount = unlocated
    }

    /// "지도 범위 12장". 검색과 전체 지도가 보이는 범위의 장 수를 같은 말로 적는다.
    static func rangeText(_ count: Int) -> String { "지도 범위 \(count.photoCountText)" }

    /// 아래 왼쪽에 적는 이름. 가장 많이 든 핀의 이름이다.
    var mainName: String? {
        pins.filter { $0.name != nil }.max { ($0.count, $1.id) < ($1.count, $0.id) }?.name
    }

    /// 보이는 범위 안이면 그 자리. 날짜변경선을 넘는 범위는 x가 세계 폭 밖(음수이거나 더 큼)일 수 있어 양쪽으로 한 바퀴 돌린 자리도 본다.
    private static func point(_ location: Coordinate, in visible: MKMapRect) -> MKMapPoint? {
        let point = MKMapPoint(CLLocationCoordinate2D(latitude: location.lat, longitude: location.lng))
        let world = MKMapSize.world.width
        return [point.x, point.x + world, point.x - world]
            .map { MKMapPoint(x: $0, y: point.y) }
            .first { visible.contains($0) }
    }

    /// 사진이 모두 들어오는 범위. 한 곳에서만 찍었어도 동네가 보이게 최소 크기를 둔다.
    /// 사진끼리 가로나 세로로 `maximumFittingWidth`(경도 90도)보다 멀리 흩어져 있으면 사진이 가장 많이 모인 곳을 담는다.
    /// 멀다는 판단은 넓히기 전의 범위로 하고, 둘레 여유(×1.4)는 돌려줄 범위에만 둔다.
    static func fittingRect(for photos: [Photo]) -> MKMapRect? {
        let points = nearestAcrossDateline(
            photos.filter { $0.deletedAt == nil }.compactMap(\.location)
                .map { MKMapPoint(CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lng)) }
        )
        guard let all = bounds(of: points) else { return nil }
        guard all.width > maximumFittingWidth || all.height > maximumFittingWidth else {
            return all.padded(minimumMeters: minimumSpanMeters)
        }
        // 지도 폭의 4분의 1 칸으로 나눠 가장 많이 든 칸의 가운데에서, 지도 폭 안에 드는 사진만 담는다.
        let cell = maximumFittingWidth / 4
        let cells = Dictionary(grouping: points) { Cell(x: Int(($0.x / cell).rounded(.down)), y: Int(($0.y / cell).rounded(.down))) }
        guard let densest = cells.max(by: { ($0.value.count, $1.key.x, $1.key.y) < ($1.value.count, $0.key.x, $0.key.y) })?.value
        else { return all }
        let center = MKMapPoint(
            x: densest.map(\.x).reduce(0, +) / Double(densest.count), y: densest.map(\.y).reduce(0, +) / Double(densest.count)
        )
        let half = maximumFittingWidth / 2
        let window = MKMapRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2)
        return (bounds(of: points.filter { window.contains($0) }) ?? all).padded(minimumMeters: minimumSpanMeters)
    }

    /// 날짜변경선 양쪽(피지와 사모아)은 서쪽 끝과 동쪽 끝이라 그대로 두면 지구 한 바퀴만큼 떨어진다.
    /// 서반구의 점을 한 바퀴 돌려 동쪽에 붙인 쪽이 더 좁으면 그쪽을 쓴다. 지도의 묶기도 같은 까닭으로 한 바퀴 돌린 자리를 본다.
    private static func nearestAcrossDateline(_ points: [MKMapPoint]) -> [MKMapPoint] {
        let world = MKMapSize.world.width
        let wrapped = points.map { $0.x < world / 2 ? MKMapPoint(x: $0.x + world, y: $0.y) : $0 }
        guard let plain = bounds(of: points), let turned = bounds(of: wrapped), turned.width < plain.width else { return points }
        return wrapped
    }

    private static func bounds(of points: [MKMapPoint]) -> MKMapRect? {
        guard let first = points.first else { return nil }
        return points.dropFirst().reduce(MKMapRect(origin: first, size: MKMapSize())) {
            $0.union(MKMapRect(origin: $1, size: MKMapSize()))
        }
    }

    /// 사진이 모두 한 자리에 있어도 이만큼은 보인다.
    static let minimumSpanMeters: Double = 2_000
    /// 한 범위에 담는 사진끼리의 가장 먼 거리. 경도 90도이고, 넓히면(×1.4) 126도까지 보인다.
    /// 납작한 지도는 극 너머를 보이지 못해, 세로로 긴 폰 화면에서는 너무 넓게 멀어지지 못한다(iPhone 16 Pro 시뮬레이터에서 한국과 파리를 맞추면 그 사이의 중동만 보였다).
    static let maximumFittingWidth = MKMapSize.world.width / 4

    struct Cell: Hashable, Sendable {
        let x: Int
        let y: Int
    }
}

/// 한 칸에 든 사진. 화면에서는 대표 사진 한 장과 장 수로 보인다.
struct PhotoPin: Identifiable, Sendable {
    let id: String
    /// 든 사진 자리의 가운데.
    let coordinate: CLLocationCoordinate2D
    /// 검색 결과의 순서 그대로다.
    let photoIds: [Photo.ID]
    /// 가장 최근에 찍은 사진.
    let coverId: Photo.ID
    /// 대표 사진의 편집. 핀에도 편집한 모습을 보인다.
    let coverEditJson: String?
    /// 든 사진에 가장 많이 쓰인 이름. 긴 이름(`placeDetail`)이 있으면 그것을, 없으면 짧은 이름을 쓴다.
    let name: String?
    /// 든 사진이 모두 들어오는 범위.
    let bounds: MKMapRect

    var count: Int { photoIds.count }

    fileprivate init(cell: PhotoPins.Cell, members: [(photo: Photo, point: MKMapPoint)]) {
        id = "\(cell.x):\(cell.y)"
        let x = members.map(\.point.x).reduce(0, +) / Double(members.count)
        let y = members.map(\.point.y).reduce(0, +) / Double(members.count)
        coordinate = MKMapPoint(x: x, y: y).coordinate
        photoIds = members.map(\.photo.id)
        let cover = members.map(\.photo).max { ($0.takenAt, $1.id) < ($1.takenAt, $0.id) }
        coverId = cover?.id ?? ""
        coverEditJson = cover?.editJson
        let names = Dictionary(grouping: members.compactMap { $0.photo.placeDetail ?? $0.photo.placeName }) { $0 }
        // 같은 수면 가나다순으로 앞인 이름이라 지도를 다시 그려도 바뀌지 않는다.
        name = names.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
        bounds = members.dropFirst().reduce(MKMapRect(origin: members[0].point, size: MKMapSize())) {
            $0.union(MKMapRect(origin: $1.point, size: MKMapSize()))
        }
    }

    /// 확대해도 더 나뉘지 않을 만큼 붙어 있는지. 그러면 누를 때 확대하지 않고 사진을 연다.
    var isOnePlace: Bool {
        let metersPerPoint = 1 / MKMapPointsPerMeterAtLatitude(coordinate.latitude)
        return max(bounds.width, bounds.height) * metersPerPoint < Self.onePlaceMeters
    }

    private static let onePlaceMeters: Double = 100
}

extension MKMapRect {
    /// 둘레에 여유를 두고, 한 변이 `minimumMeters`보다 짧으면 그만큼 넓힌다.
    func padded(minimumMeters: Double) -> MKMapRect {
        let minimum = minimumMeters * MKMapPointsPerMeterAtLatitude(MKMapPoint(x: midX, y: midY).coordinate.latitude)
        let width = max(size.width * 1.4, minimum)
        let height = max(size.height * 1.4, minimum)
        return MKMapRect(x: midX - width / 2, y: midY - height / 2, width: width, height: height)
    }
}
