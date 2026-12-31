import Foundation

/// 위치 없는 사진에 넣을 장소. 같은 날 위치가 있는 사진 한 장의 위치와 장소 이름이거나, 지도에서 직접 고른 자리다.
struct BorrowedPlace: Hashable, Sendable {
    /// 장소를 빌려 주는 사진. 지도에서 직접 고른 자리면 nil이다.
    let sourceId: Photo.ID?
    let location: Coordinate
    /// 지도에서 고른 자리에 주소가 없으면(바다 한가운데) 둘 다 nil이다. 빌려 온 장소는 늘 둘 다 있다.
    let placeName: String?
    let placeDetail: String?
    /// 빌려 주는 사진을 찍은 곳의 시각. "14:30". 지도에서 고른 자리면 nil이다.
    private(set) var clock: String?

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

    /// 지도에서 고른 자리. 이름은 이름 채우기와 같은 규칙(`PlaceNames`)으로 지은 것이다.
    /// 주소가 없는 자리라 `names`가 nil이면 좌표만 넣는다. 채우기도 그 자리를 묻고 주소가 없으면 비워 두어서, 뒤에 이름 칸이 바뀌지 않는다.
    init(picked location: Coordinate, names: PlaceNames?) {
        sourceId = nil
        self.location = location
        placeName = names?.short
        placeDetail = names?.detail
        clock = nil
    }

    /// 화면에 보이는 이름. "애월읍 · 제주"
    var title: String { placeDetail ?? "고른 위치" }

    /// 같은 장소인지 가르는 값. 이름이 같으면 좌표가 조금 달라도 같은 곳으로 본다.
    fileprivate var key: String { placeDetail ?? "" }

    /// 넣을 때 쓰는 값. 장소 이름도 함께 옮겨 바로 보이게 한다. 이름이 없으면 이름 칸은 건드리지 않는다.
    var edits: PhotoEdits {
        PhotoEdits(locationOverride: .set(location), placeDetail: placeDetail.map { .set($0) }, placeName: placeName.map { .set($0) })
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
        .sorted { ($0.gap, $0.place.sourceId ?? "") < ($1.gap, $1.place.sourceId ?? "") }
        guard let nearest = candidates.first else { return [] }
        var seen: Set<String> = []
        return candidates
            .prefix { $0.gap <= nearest.gap + tieMargin }
            .filter { seen.insert($0.place.key).inserted }
            .map(\.place)
    }

    /// 고른 사진 여러 장에 함께 권할 장소. 위치 없는 사진마다 `suggestions(for:among:)`를 구해, 모든 사진의 후보에 있는 장소만 남긴다.
    /// 한 장이라도 후보가 없거나 서로 겹치는 장소가 없으면(날짜가 다른 사진들) 비어 있다. 억지로 하나를 고르지 않는다.
    /// 순서는 첫 사진의 것이다. 빌려 주는 사진이 사진마다 다르면 시각을 빼서, 한 사진의 시각을 모두의 것처럼 보이지 않는다.
    /// 같은 이름인데 사진마다의 후보 자리가 `sameNameSpread`보다 멀면 같은 곳이 아니다.
    /// 고른 사진이 모두 같은 날이면 그 자리들을 시각과 함께 따로 보여 고르게 하고(후보가 갈리면 고르게 하는 규칙), 날짜가 다르면 권하지 않는다.
    static func suggestions(forAll targets: [Photo], among photos: [Photo]) -> [BorrowedPlace] {
        let missing = targets.filter { $0.location == nil }
        // 빌려 줄 수 있는 사진만 먼저 추려 사진마다 전체를 다시 훑지 않는다.
        let lenders = photos.filter { $0.deletedAt == nil && BorrowedPlace(source: $0) != nil }
        guard let first = missing.first else { return [] }
        let firstPlaces = suggestions(for: first, among: lenders)
        guard !firstPlaces.isEmpty else { return [] }
        let others = missing.dropFirst().map { photo in
            Dictionary(suggestions(for: photo, among: lenders).map { ($0.key, $0) }) { first, _ in first }
        }
        let isOneDay = Set(missing.map { $0.localDay(of: $0.takenAt) }).count == 1
        return firstPlaces.flatMap { place -> [BorrowedPlace] in
            let candidates = others.compactMap { $0[place.key] }
            guard candidates.count == others.count else { return [] }
            if !isOneDay {
                let all = [place] + candidates
                let isNear = all.allSatisfy { one in all.allSatisfy { one.location.distance(to: $0.location) <= sameNameSpread } }
                guard isNear else { return [] }
                return candidates.contains { $0.sourceId != place.sourceId } ? [place.withoutClock] : [place]
            }
            // 가까운 후보는 한 줄로 묶고, 묶인 줄의 빌려 주는 사진이 여럿이면 시각을 뺀다.
            var spots = [place]
            for other in candidates {
                if let index = spots.firstIndex(where: { $0.location.distance(to: other.location) <= sameNameSpread }) {
                    if spots[index].sourceId != other.sourceId { spots[index] = spots[index].withoutClock }
                } else if !spots.contains(other) {
                    spots.append(other)
                }
            }
            return spots
        }
    }

    /// 같은 이름의 후보가 이만큼 안쪽에 모여 있어야 같은 곳으로 본다(m). 데스크 결정(PR 282 리뷰).
    static let sameNameSpread: Double = 500
}

private extension BorrowedPlace {
    /// 사진마다 빌려 주는 사진이 다를 때. 위치는 첫 사진의 것을 쓴다(같은 이름이고 `sameNameSpread` 안쪽이면 같은 곳으로 본다).
    var withoutClock: BorrowedPlace {
        var place = self
        place.clock = nil
        return place
    }
}
