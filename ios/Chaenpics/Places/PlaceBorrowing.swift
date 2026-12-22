import Foundation

/// 위치 없는 사진에 빌려 올 장소. 같은 날 위치가 있는 사진 한 장의 위치와 장소 이름이다.
struct BorrowedPlace: Hashable, Sendable {
    /// 장소를 빌려 주는 사진.
    let sourceId: Photo.ID
    let location: Coordinate
    let placeName: String?
    let placeDetail: String?
    /// 빌려 주는 사진을 찍은 곳의 시각. "14:30"
    let clock: String

    init(source: Photo, location: Coordinate) {
        sourceId = source.id
        self.location = location
        placeName = source.placeName
        placeDetail = source.placeDetail
        clock = source.takenAt.addingTimeInterval(TimeInterval(source.tzOffset * 60)).gmtClock
    }

    /// 화면에 보이는 이름. 아직 이름을 찾지 못한 사진이면 좌표다.
    var title: String {
        placeDetail ?? placeName ?? String(format: "%.4f, %.4f", location.lat, location.lng)
    }

    /// 같은 장소인지 가르는 값. 이름이 같으면 좌표가 조금 달라도 같은 곳으로 본다.
    fileprivate var key: String { title }

    /// 빌려 올 때 쓰는 값. 장소 이름도 함께 옮겨 바로 보이게 하고, 빌려 주는 사진에 이름이 없으면 비운다.
    /// 비운 이름은 위치가 생겼으니 이름 채우기(`PlaceFiller`)가 나중에 채운다.
    var edits: PhotoEdits {
        PhotoEdits(
            locationOverride: .set(location),
            placeDetail: placeDetail.map { .set($0) } ?? .clear,
            placeName: placeName.map { .set($0) } ?? .clear
        )
    }
}

/// 위치 없는 사진(필름 스캔 등)에 같은 날 사진의 장소를 제안하는 규칙.
enum PlaceBorrowing {
    /// 가장 가까운 사진과 찍은 시각의 차이가 이만큼 안쪽인 다른 장소가 있으면 하나로 정하지 않고 고르게 한다.
    static let tieMargin: TimeInterval = 10 * 60

    /// 제안할 장소. 가장 가까운 때에 찍은 사진의 장소가 먼저다.
    /// 하나면 그 장소를 제안하고, 둘 이상이면 갈린 것이라 사용자가 고른다. 위치가 있는 사진이나 같은 날 위치 있는 사진이 없으면 비어 있다.
    ///
    /// 같은 날은 사진마다 찍은 곳의 날짜(`Photo.localDay(of:)`)로 본다. 기기 시간대로 보면 다른 나라에서 열었을 때 후보가 바뀐다.
    /// `photos`에 휴지통 사진이 섞여 와도 빼고 본다.
    static func suggestions(for photo: Photo, among photos: [Photo]) -> [BorrowedPlace] {
        guard photo.location == nil else { return [] }
        let day = photo.localDay(of: photo.takenAt)
        let candidates = photos.compactMap { other -> (gap: TimeInterval, place: BorrowedPlace)? in
            let gap = abs(other.takenAt.timeIntervalSince(photo.takenAt))
            // 찍은 곳의 날이 같으면 시각 차이는 하루와 두 곳의 시차(최대 26시간)를 넘지 못한다. 날짜 글자를 만들기 전에 거른다.
            guard other.id != photo.id, other.deletedAt == nil, gap < 50 * 60 * 60, let location = other.location,
                  other.localDay(of: other.takenAt) == day else { return nil }
            return (gap, BorrowedPlace(source: other, location: location))
        }
        .sorted { ($0.gap, $0.place.sourceId) < ($1.gap, $1.place.sourceId) }
        guard let nearest = candidates.first else { return [] }
        var seen: Set<String> = []
        return candidates
            .prefix { $0.gap <= nearest.gap + tieMargin }
            .filter { seen.insert($0.place.key).inserted }
            .map(\.place)
    }
}
