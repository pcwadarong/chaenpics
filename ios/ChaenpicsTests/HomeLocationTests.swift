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

    @Test("예전에 저장한 집이 있을 때, 그대로 읽고 자주 가는 곳은 비어 있어야 한다")
    func readsOldHome() throws {
        let old = #"{"coordinate":{"lat":10,"lng":10},"name":"가나동 · 가상시"}"#
        defaults.set(Data(old.utf8), forKey: "home.location")
        let store = HomeLocationStore(defaults: defaults)
        #expect(store.home == HomeLocation(coordinate: AwayTrip.home, name: "가나동 · 가상시"))
        #expect(store.places.isEmpty)
        #expect(store.homeCoordinates == [AwayTrip.home])
    }

    @Test("자주 가는 곳을 더하고 바꾸고 지울 때, 순서를 지키며 폰에 남아야 하고 집이 없으면 추천에 쓰지 않아야 한다")
    func storesFrequentPlaces() {
        let store = HomeLocationStore(defaults: defaults)
        let office = FrequentPlace(id: UUID(), label: "회사", location: HomeLocation(coordinate: AwayTrip.far, name: "다라동 · 가상시"))
        let parents = FrequentPlace(id: UUID(), label: "", location: HomeLocation(coordinate: AwayTrip.near, name: "마바동 · 가상도"))
        #expect(store.save(office) == [office])
        #expect(store.save(parents) == [office, parents])
        #expect(parents.title == "마바동 · 가상도" && office.title == "회사")
        // 집을 정하지 않았으면 자주 가는 곳만으로는 여행을 가르지 않는다.
        #expect(store.homeCoordinates.isEmpty)

        let moved = FrequentPlace(id: office.id, label: "새 회사", location: parents.location)
        store.save(moved)
        store.save(HomeLocation(coordinate: AwayTrip.home, name: "가나동 · 가상시"))
        let reread = HomeLocationStore(defaults: defaults)
        #expect(reread.places == [moved, parents])
        #expect(reread.homeCoordinates == [AwayTrip.home, AwayTrip.near, AwayTrip.near])
        #expect(store.remove(office.id) == [parents])
        #expect(HomeLocationStore(defaults: defaults).places == [parents])
    }

    @Test("자주 가는 곳을 고를 때, 시트가 이름 칸을 두고 앞뒤 빈칸을 빼야 한다")
    func frequentPlaceLabel() {
        let home = HomeLocationForm(home: nil, lookup: FixedLookup(address: nil), search: { _, _ in [] })
        #expect(home.isHome && home.trimmedLabel.isEmpty)
        let place = HomeLocationForm(home: nil, label: "  회사 ", lookup: FixedLookup(address: nil), search: { _, _ in [] })
        #expect(!place.isHome && place.trimmedLabel == "회사")
    }

    @Test("지도 가운데를 집으로 정할 때, 주소가 있으면 긴 장소 이름으로, 없으면 검색한 이름이나 고른 위치로 불러야 한다")
    func namesPickedPlace() async {
        let address = PlaceAddress(countryCode: "KR", administrativeArea: "제주특별자치도", locality: "제주시", subLocality: "애월읍")
        let named = HomeLocationForm(home: nil, lookup: FixedLookup(address: address), search: { _, _ in [] })
        named.search.moved(to: AwayTrip.far)
        #expect(await named.makeHome() == HomeLocation(coordinate: AwayTrip.far, name: "애월읍 · 제주"))

        let place = PlaceSearch.Place(title: "가상 공원", subtitle: nil, coordinate: AwayTrip.near)
        let offline = HomeLocationForm(
            home: nil, lookup: FixedLookup(address: nil, error: PlaceLookupUnavailable()), search: { _, _ in [place] }
        )
        offline.search.query = "가상"
        await offline.search.runSearch()
        #expect(offline.search.results == [place])
        offline.search.pick(place)
        #expect(offline.search.results.isEmpty && offline.search.center == AwayTrip.near)
        #expect(await offline.makeHome().name == "가상 공원")
        // 지도를 다른 곳으로 움직이면 검색한 이름을 쓰지 않는다.
        offline.search.moved(to: AwayTrip.far)
        #expect(await offline.makeHome() == HomeLocation(coordinate: AwayTrip.far, name: "고른 위치"))
    }

    @Test("검색이 실패하거나 결과가 없을 때, 그렇게 알려야 한다")
    func searchMessages() async {
        struct Offline: Error {}
        let empty = HomeLocationForm(home: nil, lookup: FixedLookup(address: nil), search: { _, _ in [] })
        #expect(!empty.search.canSearch)
        empty.search.query = "  없는 곳 "
        await empty.search.runSearch()
        #expect(empty.search.searchMessage == "찾는 곳이 없어요")
        empty.search.query = "다시"
        #expect(empty.search.searchMessage == nil)

        let failing = HomeLocationForm(home: nil, lookup: FixedLookup(address: nil), search: { _, _ in throw Offline() })
        failing.search.query = "가상"
        await failing.search.runSearch()
        #expect(failing.search.searchMessage == "찾지 못했어요. 인터넷 연결을 확인해 주세요")
    }
}
