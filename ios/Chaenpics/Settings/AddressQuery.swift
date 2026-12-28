import Foundation

/// 장소 검색어가 한글 주소일 때 쓰는 규칙. 애플 지도가 알아듣는 모양으로 다듬고, 결과가 친 주소와 같은 곳인지 본다.
/// 애플 지도는 "성남시 분당구 판교역로 146번길 20"처럼 시·구 뒤에서 "N번길"을 띄우면 번길을 버리고 "판교역로 20"을 주고,
/// "부산 해운대구 …"처럼 시·도를 줄여 쓰면 아무것도 찾지 못한다(2026-12-28 MKLocalSearch로 확인).
struct AddressQuery: Equatable {
    /// "판교역로146번길", "역삼동". 띄어쓰기가 없다.
    let street: String
    /// "20", "707-24"
    let number: String
    /// 길 이름 앞에 친 말. "성남시 분당구"면 ["성남시", "분당구"]
    let area: [String]
}

extension AddressQuery {
    /// 주소가 아니면 nil이다. 장소 이름("경복궁")이나 영어 주소는 다듬지 않고 그대로 찾는다.
    init?(_ text: String) {
        let query = Self.normalized(text)
        // 마지막 "길 이름 번지". 길 이름은 로·길(도로명)이나 동·리·가(지번)로 끝난다.
        let address = /(?<street>[가-힣][가-힣0-9]*(?:로|길|동|리|가)) (?<number>\d+(?:-\d+)?)(?= |$)/
        guard let match = query.matches(of: address).last else { return nil }
        street = String(match.output.street)
        number = String(match.output.number)
        area = query[..<match.range.lowerBound].split(separator: " ").map(String.init)
    }

    /// 띄어 쓴 "로 146번길", "로 94길", "로 5가길", "로 11번가길"을 길 이름에 붙인다. 주소 모양이 아니면 그대로다.
    static func normalized(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing(/([가-힣][가-힣0-9]*(?:로|길)) ?(\d+) ?(번길|번가길|[가나다라마바사아자차카타파하]?길)(?= |$)/) {
                "\($0.1)\($0.2)\($0.3)"
            }
    }

    /// 시·구를 빼고 길 이름과 번지만 남긴 검색어. 처음 검색이 맞지 않을 때 한 번 더 찾는 데 쓴다.
    var streetOnly: String { "\(street) \(number)" }

    /// 결과의 길 이름과 번지가 친 주소와 같은지. 애플 지도는 지번 주소의 동 이름도 길 이름 자리에 준다.
    func matches(street other: String?, number otherNumber: String?) -> Bool {
        isStreet(other) && otherNumber == number
    }

    /// 번지와 상관없이 같은 길인지.
    func isStreet(_ other: String?) -> Bool {
        other?.filter { !$0.isWhitespace } == street
    }

    /// 길 이름만으로 찾으면 다른 도시의 같은 주소도 나와서, 친 시·구가 주소에 많이 든 곳을 먼저 둔다.
    func ranked<T>(_ results: [T], address: (T) -> String?) -> [T] {
        let scores = results.map { result in area.count(where: { address(result)?.contains($0) ?? false }) }
        return results.indices
            .sorted { (scores[$0], -$0) > (scores[$1], -$1) }
            .map { results[$0] }
    }
}
