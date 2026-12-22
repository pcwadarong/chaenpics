import Foundation

/// 좌표로 찾은 주소에서 이름을 만드는 데 쓰는 칸. `CLPlacemark`의 같은 이름 칸을 옮긴 것이다.
/// 한국 주소는 subLocality가 읍·면·동("애월읍"), locality가 시("제주시"), administrativeArea가 시·도("제주특별자치도")다.
struct PlaceAddress: Hashable, Sendable {
    var countryCode: String?
    var administrativeArea: String?
    var locality: String?
    var subLocality: String?
}

/// 사진에 저장하는 장소 이름 두 개. `docs/PLAN.md`의 `place_name`, `place_detail`이다.
struct PlaceNames: Hashable, Sendable {
    /// 날짜 머리글과 검색 칩에 쓰는 짧은 이름. "애월"
    let short: String
    /// 지도에 쓰는 긴 이름. "애월읍 · 제주"
    let detail: String

    /// 이름이 될 칸이 하나도 없으면 nil이다.
    init?(_ address: PlaceAddress) {
        let parts = address.countryCode == "KR" ? Self.korean(address) : Self.abroad(address)
        guard let first = parts.first, let short = parts.short else { return nil }
        self.short = short
        // 시·도만 있는 주소("서울")는 같은 이름을 두 번 적지 않는다.
        detail = [first, parts.second].compactMap(\.self).reduce(into: [String]()) { names, name in
            if !names.contains(name) { names.append(name) }
        }.joined(separator: " · ")
    }

    private typealias Parts = (first: String?, second: String?, short: String?)

    /// 읍·면·동 · 시·도. 짧은 이름은 읍·면의 끝 글자를 떼고("애월읍" → "애월") 동은 그대로 둔다.
    /// 동은 떼면 다른 말이 되는 이름이 많다("여의도동" → "여의도", "소공동" → "소공").
    private static func korean(_ address: PlaceAddress) -> Parts {
        let town = (address.subLocality ?? address.locality).flatMap(nonEmpty)
        let province = address.administrativeArea.flatMap(nonEmpty).map { provinces[$0] ?? $0 }
        let short = town.map { name in
            guard name.count > 2, name.hasSuffix("읍") || name.hasSuffix("면") else { return name }
            return String(name.dropLast())
        }
        return (town ?? province, town == nil ? nil : province, short ?? province)
    }

    /// 동네 · 도시. 짧은 이름은 도시다. 파리의 "7e Arr."처럼 현지 말로 오는 동네 이름은 그대로 둔다.
    /// 도쿄처럼 locality가 도시 안의 구("지요다구")로 오면 도시는 한 단계 위(administrativeArea, "도쿄")다.
    /// 짧은 이름이 구가 되면 "도쿄"로 검색해도 나오지 않는다.
    private static func abroad(_ address: PlaceAddress) -> Parts {
        let neighborhood = address.subLocality.flatMap(nonEmpty)
        let locality = address.locality.flatMap(nonEmpty)
        let region = address.administrativeArea.flatMap(nonEmpty)
        let isWard = locality?.hasSuffix("구") == true && region != nil
        let city = isWard ? region : locality
        let first = neighborhood ?? locality ?? region
        let second = neighborhood != nil || isWard ? city : (city != nil ? region : nil)
        return (first, second, city ?? first)
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 긴 이름 뒤쪽에 오는 한국 시·도의 짧은 이름. 여행 폴더 추천이 한국과 외국을 가를 때 쓴다.
    static let koreanProvinces = Set(provinces.values)

    /// 시·도의 흔히 쓰는 짧은 이름. 바뀌기 전과 뒤의 이름을 모두 둔다. 없는 이름은 받은 그대로 쓴다.
    private static let provinces: [String: String] = [
        "서울특별시": "서울", "부산광역시": "부산", "대구광역시": "대구", "인천광역시": "인천",
        "광주광역시": "광주", "대전광역시": "대전", "울산광역시": "울산", "세종특별자치시": "세종",
        "경기도": "경기", "강원도": "강원", "강원특별자치도": "강원", "충청북도": "충북", "충청남도": "충남",
        "전라북도": "전북", "전북특별자치도": "전북", "전라남도": "전남", "경상북도": "경북", "경상남도": "경남",
        "제주특별자치도": "제주", "제주도": "제주",
    ]
}
