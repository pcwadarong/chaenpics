import Foundation
import Testing
@testable import Chaenpics

/// 집 위치를 폰에 저장하고, 지도에서 고른 자리에 이름을 붙이는지. 좌표와 이름은 모두 가짜다.
@MainActor
struct HomeLocationTests {
    private struct FixedLookup: PlaceLookup {
        let address: PlaceAddress?
        var error: (any Error)?
        func address(at coordinate: Coordinate) async throws -> PlaceAddress? {
            if let error { throw error }
            return address
        }
    }

    private let defaults: UserDefaults

    init() throws {
        defaults = try #require(UserDefaults(suiteName: "HomeLocationTests-\(UUID().uuidString)"))
    }

    @Test("집 위치를 저장하고 지웠을 때, 다시 읽으면 같은 값이었다가 없어야 한다")
    func storesOnPhone() {
        let store = HomeLocationStore(defaults: defaults)
        #expect(store.home == nil)
        let home = HomeLocation(coordinate: AwayTrip.home, name: "가나동 · 가상시")
        store.save(home)
        #expect(HomeLocationStore(defaults: defaults).home == home)
        store.clear()
        #expect(store.home == nil)
    }

    @Test("지도 가운데를 집으로 정할 때, 주소가 있으면 긴 장소 이름으로, 없으면 검색한 이름이나 고른 위치로 불러야 한다")
    func namesPickedPlace() async {
        let address = PlaceAddress(countryCode: "KR", administrativeArea: "제주특별자치도", locality: "제주시", subLocality: "애월읍")
        let named = HomeLocationForm(home: nil, lookup: FixedLookup(address: address), search: { _, _ in [] })
        named.moved(to: AwayTrip.far)
        #expect(await named.makeHome() == HomeLocation(coordinate: AwayTrip.far, name: "애월읍 · 제주"))

        let place = HomeLocationForm.Place(title: "가상 공원", subtitle: nil, coordinate: AwayTrip.near)
        let offline = HomeLocationForm(
            home: nil, lookup: FixedLookup(address: nil, error: PlaceLookupUnavailable()), search: { _, _ in [place] }
        )
        offline.query = "가상"
        await offline.runSearch()
        #expect(offline.results == [place])
        offline.pick(place)
        #expect(offline.results.isEmpty && offline.center == AwayTrip.near)
        #expect(await offline.makeHome().name == "가상 공원")
        // 지도를 다른 곳으로 움직이면 검색한 이름을 쓰지 않는다.
        offline.moved(to: AwayTrip.far)
        #expect(await offline.makeHome() == HomeLocation(coordinate: AwayTrip.far, name: "고른 위치"))
    }

    @Test("검색이 실패하거나 결과가 없을 때, 그렇게 알려야 한다")
    func searchMessages() async {
        struct Offline: Error {}
        let empty = HomeLocationForm(home: nil, lookup: FixedLookup(address: nil), search: { _, _ in [] })
        #expect(!empty.canSearch)
        empty.query = "  없는 곳 "
        await empty.runSearch()
        #expect(empty.searchMessage == "찾는 곳이 없어요")
        empty.query = "다시"
        #expect(empty.searchMessage == nil)

        let failing = HomeLocationForm(home: nil, lookup: FixedLookup(address: nil), search: { _, _ in throw Offline() })
        failing.query = "가상"
        await failing.runSearch()
        #expect(failing.searchMessage == "찾지 못했어요. 인터넷 연결을 확인해 주세요")
    }
}
