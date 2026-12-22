import Testing
@testable import Chaenpics

/// 주소 칸은 공개된 장소(시청, 관광지)를 `CLGeocoder`로 물어 받은 값이다. 2026-12-22에 ko_KR로 확인했다.
struct PlaceNamesTests {
    private func korea(_ province: String, _ city: String?, _ town: String?) -> PlaceAddress {
        PlaceAddress(countryCode: "KR", administrativeArea: province, locality: city, subLocality: town)
    }

    @Test("한국 주소를 받았을 때, 읍·면·동 · 시·도로 적고 짧은 이름은 읍·면만 끝 글자를 떼야 한다", arguments: [
        ("제주특별자치도", "제주시", "애월읍", "애월읍 · 제주", "애월"),
        ("제주특별자치도", "제주시", "한림읍", "한림읍 · 제주", "한림"),
        ("서울특별시", "서울특별시", "여의도동", "여의도동 · 서울", "여의도동"),
        ("서울특별시", "서울특별시", "태평로1가", "태평로1가 · 서울", "태평로1가"),
        ("경상북도", "경주시", "인왕동", "인왕동 · 경북", "인왕동"),
        ("강원특별자치도", "양양군", "남면", "남면 · 강원", "남면"),
    ])
    func korean(province: String, city: String, town: String, detail: String, short: String) throws {
        let names = try #require(PlaceNames(korea(province, city, town)))
        #expect(names.detail == detail)
        #expect(names.short == short)
    }

    @Test("한국 주소에 읍·면·동이 없을 때, 시를 쓰고, 시·도만 있으면 한 번만 적어야 한다")
    func koreanWithoutTown() throws {
        let city = try #require(PlaceNames(korea("제주특별자치도", "서귀포시", nil)))
        #expect(city.detail == "서귀포시 · 제주" && city.short == "서귀포시")
        let province = try #require(PlaceNames(PlaceAddress(countryCode: "KR", administrativeArea: "부산광역시")))
        #expect(province.detail == "부산" && province.short == "부산")
    }

    @Test("해외 주소를 받았을 때, 동네 · 도시로 적고 짧은 이름은 도시여야 한다", arguments: [
        (PlaceAddress(countryCode: "FR", administrativeArea: "일드프랑스", locality: "파리", subLocality: "7e Arr."), "7e Arr. · 파리", "파리"),
        (PlaceAddress(countryCode: "US", administrativeArea: "NY", locality: "뉴욕", subLocality: "맨해튼"), "맨해튼 · 뉴욕", "뉴욕"),
        // locality가 도시 안의 구면 도시는 한 단계 위다. "도쿄"로 찾아야 나온다.
        (PlaceAddress(countryCode: "JP", administrativeArea: "도쿄", locality: "지요다구", subLocality: "마루노우치"), "마루노우치 · 도쿄", "도쿄"),
        (PlaceAddress(countryCode: "JP", administrativeArea: "도쿄", locality: "지요다구"), "지요다구 · 도쿄", "도쿄"),
    ])
    func abroad(address: PlaceAddress, detail: String, short: String) throws {
        let names = try #require(PlaceNames(address))
        #expect(names.detail == detail)
        #expect(names.short == short)
    }

    @Test("이름이 될 칸이 비었을 때, 이름을 만들지 않아야 한다")
    func empty() {
        #expect(PlaceNames(PlaceAddress(countryCode: "KR")) == nil)
        #expect(PlaceNames(PlaceAddress(countryCode: "FR", locality: "  ")) == nil)
    }
}
