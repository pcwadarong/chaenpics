import Testing
@testable import Chaenpics

/// 한글 주소 검색어를 다듬고 결과를 거르는 규칙. 애플 지도에 묻지 않고 가짜 검색으로 본다. 주소는 공개 건물의 것이다.
struct AddressQueryTests {
    @Test("길 이름과 N번길·N길을 띄어 썼을 때, 붙여야 한다")
    func gluesSideStreet() {
        #expect(AddressQuery.normalized("성남시 분당구 판교역로 146번길 20") == "성남시 분당구 판교역로146번길 20")
        #expect(AddressQuery.normalized("판교역로 146 번길 20") == "판교역로146번길 20")
        #expect(AddressQuery.normalized("서울 강남구 강남대로 94길 9") == "서울 강남구 강남대로94길 9")
        // 숫자 뒤에 가·나·다가 붙은 길과 "번가길"도 붙인다. 번지에 "-"가 있어도 된다.
        #expect(AddressQuery.normalized("종로구 자하문로 5가길 10") == "종로구 자하문로5가길 10")
        #expect(AddressQuery.normalized("올림픽로 35다길 42") == "올림픽로35다길 42")
        #expect(AddressQuery.normalized("을지로 11번가길 3") == "을지로11번가길 3")
        #expect(AddressQuery.normalized("판교역로 146번길 20-1") == "판교역로146번길 20-1")
        #expect(AddressQuery.normalized("  테헤란로   152 ") == "테헤란로 152")
        // 길 이름 뒤 번지는 그대로 둔다. "길동"처럼 길로 시작하는 낱말에 붙이지 않는다.
        #expect(AddressQuery.normalized("마포구 와우산로 94") == "마포구 와우산로 94")
        #expect(AddressQuery.normalized("천호대로 12 길동") == "천호대로 12 길동")
    }

    @Test("주소를 쳤을 때, 길 이름과 번지와 앞에 친 시·구를 읽어야 한다")
    func readsAddress() throws {
        let road = try #require(AddressQuery("성남시 분당구 판교역로 146번길 20"))
        #expect(road == AddressQuery(street: "판교역로146번길", number: "20", area: ["성남시", "분당구"]))
        #expect(road.streetOnly == "판교역로146번길 20")
        let lot = try #require(AddressQuery("강남구 역삼동 737-1"))
        #expect(lot == AddressQuery(street: "역삼동", number: "737-1", area: ["강남구"]))
        #expect(AddressQuery("종로1가 12")?.street == "종로1가")
        #expect(AddressQuery("자하문로 5가길 10") == AddressQuery(street: "자하문로5가길", number: "10", area: []))
        #expect(AddressQuery("송파구 올림픽로 35다길 42")?.streetOnly == "올림픽로35다길 42")
        #expect(AddressQuery("을지로 11번가길 3")?.street == "을지로11번가길")
        #expect(AddressQuery("성남시 판교역로 146번길 20-1")?.number == "20-1")
    }

    @Test("장소 이름이나 영어 주소를 쳤을 때, 주소로 읽지 않아야 한다")
    func leavesNamesAlone() {
        for text in ["경복궁", "강남역 스타벅스", "20 Pangyoyeok-ro 146beon-gil", "롯데월드타워 123층", ""] {
            #expect(AddressQuery(text) == nil, "\(text)")
        }
    }

    @Test("결과의 길 이름과 번지가 친 것과 같을 때만, 같은 곳으로 봐야 한다")
    func matchesStreetAndNumber() throws {
        let address = try #require(AddressQuery("판교역로146번길 20"))
        #expect(address.matches(street: "판교역로146번길", number: "20"))
        #expect(address.matches(street: "판교역로 146번길", number: "20"))
        #expect(!address.matches(street: "판교역로", number: "20"))
        #expect(!address.matches(street: "판교역로146번길", number: "21"))
        #expect(!address.matches(street: nil, number: nil))
    }
}

/// 주소 검색을 몇 번, 어떤 말로 묻고 무엇을 보여 주는지.
struct AddressSearchTests {
    typealias Place = HomeLocationForm.Place

    private static func place(_ street: String, _ number: String, in city: String = "성남시 분당구") -> Place {
        Place(title: "\(street) \(number)", subtitle: "대한민국 \(city) \(street) \(number)",
              coordinate: Coordinate(lat: 10, lng: 10), street: street, number: number)
    }

    /// 묻는 말마다 정해 둔 결과를 주고, 물은 말을 적어 둔다.
    private final class FakeMap: @unchecked Sendable {
        var answers: [String: [Place]]
        private(set) var asked: [String] = []
        init(_ answers: [String: [Place]]) { self.answers = answers }
        func search(_ query: String) -> [Place] {
            asked.append(query)
            return answers[query] ?? []
        }
    }

    @Test("띄어 쓴 번길 주소를 찾을 때, 붙여서 한 번 묻고 맞는 곳만 보여야 한다")
    func gluedFirst() async throws {
        let right = Self.place("판교역로146번길", "20")
        let map = FakeMap(["성남시 분당구 판교역로146번길 20": [Self.place("판교역로", "20"), right]])
        #expect(try await HomeLocationForm.find("성남시 분당구 판교역로 146번길 20", using: map.search) == [right])
        #expect(map.asked == ["성남시 분당구 판교역로146번길 20"])
    }

    @Test("처음 결과가 다른 번지뿐일 때, 시·구를 빼고 한 번 더 묻고 친 시·구가 든 곳을 먼저 보여야 한다")
    func retriesWithStreetOnly() async throws {
        let busan = Self.place("해운대해변로", "264", in: "부산광역시 해운대구")
        let elsewhere = Self.place("해운대해변로", "264", in: "가상시 가상구")
        let map = FakeMap([
            "부산 해운대구 해운대해변로 264": [Self.place("해운대해변로", "263")],
            "해운대해변로 264": [elsewhere, busan],
        ])
        #expect(try await HomeLocationForm.find("부산 해운대구 해운대해변로 264", using: map.search) == [busan, elsewhere])
        #expect(map.asked.count == 2)
    }

    @Test("두 번 물어도 맞는 번지가 없을 때, 엉뚱한 곳 대신 빈 결과를 줘야 한다")
    func emptyWhenNoMatch() async throws {
        let map = FakeMap(["강남구 역삼동 737": [Self.place("역삼동", "707-24")], "역삼동 737": [Self.place("논현로72길", "7")]])
        #expect(try await HomeLocationForm.find("강남구 역삼동 737", using: map.search).isEmpty)
        #expect(map.asked == ["강남구 역삼동 737", "역삼동 737"])

        // 길 이름과 번지만 쳤으면 다시 물을 말이 같아 한 번만 묻는다.
        let once = FakeMap([:])
        #expect(try await HomeLocationForm.find("테헤란로 152", using: once.search).isEmpty)
        #expect(once.asked.count == 1)
    }

    @Test("번지까지 맞는 곳이 없고 그 길 자체가 결과에 있을 때, 다른 번지 대신 그 길만 보여야 한다")
    func wholeStreetWhenNoNumber() async throws {
        let street = Place(title: "자하문로5가길", subtitle: "대한민국 서울특별시 종로구 자하문로5가길",
                           coordinate: Coordinate(lat: 10, lng: 10), street: "자하문로5가길", number: nil)
        let map = FakeMap(["종로구 자하문로5가길 10": [Self.place("자하문로5가길", "12"), street]])
        #expect(try await HomeLocationForm.find("종로구 자하문로 5가길 10", using: map.search) == [street])
        #expect(map.asked == ["종로구 자하문로5가길 10", "자하문로5가길 10"])
    }

    @Test("한글로 친 외국 주소처럼 결과에 한글 길 이름이 없을 때, 거르지 않고 처음 결과를 보여야 한다")
    func foreignAddressShown() async throws {
        let avenue = Place(title: "Avenue des Champs-Élysées 101", subtitle: nil, coordinate: Coordinate(lat: 10, lng: 10),
                           street: "Avenue des Champs-Élysées", number: "101")
        let map = FakeMap(["샹젤리제 거리 101": [avenue]])
        #expect(try await HomeLocationForm.find("샹젤리제 거리 101", using: map.search) == [avenue])
        #expect(map.asked == ["샹젤리제 거리 101"])
    }

    @Test("장소 이름이나 영어 주소를 찾을 때, 고치거나 거르지 않고 한 번만 물어야 한다")
    func namesPassThrough() async throws {
        let palace = Place(title: "경복궁", subtitle: nil, coordinate: Coordinate(lat: 10, lng: 10))
        let map = FakeMap(["경복궁": [palace], "20 Pangyoyeok-ro 146beon-gil": [palace]])
        #expect(try await HomeLocationForm.find("경복궁", using: map.search) == [palace])
        #expect(try await HomeLocationForm.find("20 Pangyoyeok-ro 146beon-gil", using: map.search) == [palace])
        #expect(map.asked == ["경복궁", "20 Pangyoyeok-ro 146beon-gil"])
    }
}
