import Foundation

/// 설정 탭에서 고른 집 위치. 여행 폴더 추천에만 쓴다.
/// 집 주소는 개인 정보라 이 폰에만 두고 우리 서버로 보내지 않는다(소유자 결정 2026-12-22).
/// 고를 때의 검색과 이름 짓기는 Apple 지도 서비스에 묻는다(`HomeLocationForm`).
struct HomeLocation: Hashable, Sendable, Codable {
    let coordinate: Coordinate
    /// 설정 탭에 보여 줄 이름. "애월읍 · 제주"처럼 사진의 긴 장소 이름과 같은 모양이다.
    let name: String
}

/// 집 위치를 폰에 저장한다. 키 하나에 JSON으로 둔다.
struct HomeLocationStore {
    let defaults: UserDefaults

    static let key = "home.location"

    /// 지정하지 않았거나 읽을 수 없으면 nil이다. 그때는 여행 폴더를 추천하지 않는다.
    var home: HomeLocation? {
        defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(HomeLocation.self, from: $0) }
    }

    func save(_ home: HomeLocation) {
        defaults.set(try? JSONEncoder().encode(home), forKey: Self.key)
    }

    func clear() {
        defaults.removeObject(forKey: Self.key)
    }
}

extension HomeLocationStore {
    static var live: HomeLocationStore { HomeLocationStore(defaults: .standard) }
}
