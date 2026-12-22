import Foundation

/// 위치 없는 사진에 빌려 올 장소. 같은 날 위치가 있는 사진 한 장의 위치와 장소 이름이다.
struct BorrowedPlace: Hashable, Sendable {
    /// 장소를 빌려 주는 사진.
    let sourceId: Photo.ID
    let location: Coordinate
    let placeName: String
    let placeDetail: String
    /// 빌려 주는 사진을 찍은 곳의 시각. "14:30"
    let clock: String

    /// 위치와 두 장소 이름이 모두 있는 사진만 빌려 준다. 없으면 nil이다.
    ///
    /// 이름이 하나라도 비면 빌려 간 사진도 그 칸이 비고, 이름 채우기(`PlaceFiller`)가 나중에 채운다.
    /// 서버는 변경이 쓴 칸이 그 뒤에 달라졌으면 되돌리기를 `changed_later`로 거절해서(api/src/changes.ts `UNDO_STATUS`),
    /// 사용자가 손대지 않았는데도 되돌릴 수 없게 된다. 채우기는 두 칸 중 하나만 비어도 움직이므로 둘 다 있어야 한다.
    init?(source: Photo) {
        guard let location = source.location, let placeName = source.placeName, let placeDetail = source.placeDetail
        else { return nil }
        sourceId = source.id
        self.location = location
        self.placeName = placeName
        self.placeDetail = placeDetail
        clock = source.takenAt.addingTimeInterval(TimeInterval(source.tzOffset * 60)).gmtClock
    }

    /// 화면에 보이는 이름. "애월읍 · 제주"
    var title: String { placeDetail }

    /// 같은 장소인지 가르는 값. 이름이 같으면 좌표가 조금 달라도 같은 곳으로 본다.
    fileprivate var key: String { placeDetail }

    /// 빌려 올 때 쓰는 값. 장소 이름도 함께 옮겨 바로 보이게 한다.
    var edits: PhotoEdits {
        PhotoEdits(locationOverride: .set(location), placeDetail: .set(placeDetail), placeName: .set(placeName))
    }
}

/// 위치 없는 사진(필름 스캔 등)에 같은 날 사진의 장소를 제안하는 규칙.
enum PlaceBorrowing {
    /// 가장 가까운 사진과 찍은 시각의 차이가 이만큼 안쪽인 다른 장소가 있으면 하나로 정하지 않고 고르게 한다.
    static let tieMargin: TimeInterval = 10 * 60

    /// 제안할 장소. 가장 가까운 때에 찍은 사진의 장소가 먼저다.
    /// 하나면 그 장소를 제안하고, 둘 이상이면 갈린 것이라 사용자가 고른다. 위치가 있는 사진이거나, 같은 날 위치와 장소 이름이 모두 있는 사진이 없으면 비어 있다.
    ///
    /// 같은 날은 사진마다 찍은 곳의 날짜(`Photo.localDay(of:)`)로 본다. 기기 시간대로 보면 다른 나라에서 열었을 때 후보가 바뀐다.
    /// `photos`에 휴지통 사진이 섞여 와도 빼고 본다.
    static func suggestions(for photo: Photo, among photos: [Photo]) -> [BorrowedPlace] {
        guard photo.location == nil else { return [] }
        let day = photo.localDay(of: photo.takenAt)
        let candidates = photos.compactMap { other -> (gap: TimeInterval, place: BorrowedPlace)? in
            let gap = abs(other.takenAt.timeIntervalSince(photo.takenAt))
            // 찍은 곳의 날이 같으면 시각 차이는 하루와 두 곳의 시차(최대 26시간)를 넘지 못한다. 날짜 글자를 만들기 전에 거른다.
            guard other.id != photo.id, other.deletedAt == nil, gap < 50 * 60 * 60, let place = BorrowedPlace(source: other),
                  other.localDay(of: other.takenAt) == day else { return nil }
            return (gap, place)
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
