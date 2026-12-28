import Foundation

/// 설정 탭에서 고른 집 위치. 여행 폴더 추천에만 쓴다.
/// 집 주소는 개인 정보라 이 폰에만 두고 우리 서버로 보내지 않는다(소유자 결정 2026-12-22).
/// 고를 때의 검색과 이름 짓기는 Apple 지도 서비스에 묻는다(`HomeLocationForm`).
struct HomeLocation: Hashable, Sendable, Codable {
    let coordinate: Coordinate
    /// 설정 탭에 보여 줄 이름. "애월읍 · 제주"처럼 사진의 긴 장소 이름과 같은 모양이다.
    let name: String
}

/// 집처럼 자주 가는 곳(회사, 본가). 집과 같이 이 근처 사진은 여행으로 추천하지 않는다(소유자 허락 2026-12-28).
struct FrequentPlace: Hashable, Sendable, Codable, Identifiable {
    let id: UUID
    /// 사용자가 붙인 이름. 비었으면 장소 이름을 보인다.
    let label: String
    let location: HomeLocation

    var title: String { label.isEmpty ? location.name : label }
}

/// 집과 자주 가는 곳을 폰에 저장한다. 각각 키 하나에 JSON으로 둔다.
struct HomeLocationStore {
    let defaults: UserDefaults

    static let key = "home.location"
    static let placesKey = "home.frequentPlaces"

    /// 지정하지 않았거나 읽을 수 없으면 nil이다. 그때는 여행 폴더를 추천하지 않는다.
    var home: HomeLocation? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(HomeLocation.self, from: $0) }
    }

    /// 읽을 수 없으면 비어 있다.
    var places: [FrequentPlace] {
        defaults.data(forKey: Self.placesKey).flatMap { try? JSONDecoder().decode([FrequentPlace].self, from: $0) } ?? []
    }

    /// 여행 추천에서 집으로 보는 곳. 집을 정하지 않았으면 자주 가는 곳이 있어도 비어 있어, 여행을 추천하지 않는다.
    var homeCoordinates: [Coordinate] {
        guard let home else { return [] }
        return [home.coordinate] + places.map(\.location.coordinate)
    }

    func save(_ home: HomeLocation) {
        defaults.set(try? JSONEncoder().encode(home), forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }

    /// 같은 id가 있으면 그 자리에서 바꾸고, 없으면 끝에 더한다. 저장한 목록을 돌려준다.
    @discardableResult
    func save(_ place: FrequentPlace) -> [FrequentPlace] {
        var places = places
        if let index = places.firstIndex(where: { $0.id == place.id }) {
            places[index] = place
        } else {
            places.append(place)
        }
        return write(places)
    }

    @discardableResult
    func remove(_ id: FrequentPlace.ID) -> [FrequentPlace] {
        write(places.filter { $0.id != id })
    }

    private func write(_ places: [FrequentPlace]) -> [FrequentPlace] {
        defaults.set(try? JSONEncoder().encode(places), forKey: Self.placesKey)
        return places
    }
}

extension HomeLocationStore {
    static var live: HomeLocationStore { HomeLocationStore(defaults: .standard) }
}
