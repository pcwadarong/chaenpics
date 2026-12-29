import Foundation
import MapKit
import Testing
@testable import Chaenpics

/// 지도에 사진을 네모 핀으로 묶는 규칙.
struct PhotoPinsTests {
    private let template: Photo

    init() throws {
        template = try #require(MockLibrary.load().photos.first { $0.id == "photo-29" })
    }

    /// 목데이터 사진에서 id와 위치, 이름만 바꾼다.
    private func photo(
        _ id: Photo.ID, lat: Double?, lng: Double?, name: String? = nil, detail: String? = nil,
        takenAt: String = "2026-10-02T05:00:00Z", trashed: Bool = false
    ) throws -> Photo {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
        var json = try #require(JSONSerialization.jsonObject(with: encoder.encode(template)) as? [String: Any])
        json.merge([
            "id": id, "lat": lat ?? NSNull(), "lng": lng ?? NSNull(), "locationOverride": NSNull(),
            "placeName": name ?? NSNull(), "placeDetail": detail ?? NSNull(), "takenAtOriginal": takenAt,
            "takenAtOverride": NSNull(), "deletedAt": trashed ? "2026-10-05T00:00:00Z" : NSNull(),
        ]) { $1 }
        return try decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }

    /// 위도와 경도로 정한 범위.
    private func rect(south: Double, west: Double, north: Double, east: Double) -> MKMapRect {
        let topLeft = MKMapPoint(CLLocationCoordinate2D(latitude: north, longitude: west))
        let bottomRight = MKMapPoint(CLLocationCoordinate2D(latitude: south, longitude: east))
        return MKMapRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    private func point(_ photo: Photo) -> MKMapPoint {
        MKMapPoint(CLLocationCoordinate2D(latitude: photo.location!.lat, longitude: photo.location!.lng))
    }

    private let jeju = (south: 33.1, west: 126.1, north: 33.6, east: 127.0)

    @Test("범위 안과 밖에 사진이 흩어져 있을 때, 핀의 장 수를 모두 더하면 범위 안의 사진 수와 같고 한 사진이 두 핀에 들지 않아야 한다")
    func pinCountsMatchVisiblePhotos() throws {
        // 정해진 순서로 흩어 놓는다. 일부는 범위 밖(북쪽 육지)에 있다.
        var seed: UInt64 = 7
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let photos = try (0..<300).map { index in
            try photo("p\(index)", lat: 33.0 + next() * 1.5, lng: 126.0 + next() * 1.2)
        }
        let visible = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let inside = photos.filter { photo in
            let location = try! #require(photo.location)
            return (jeju.south...jeju.north).contains(location.lat) && (jeju.west...jeju.east).contains(location.lng)
        }
        #expect(inside.count > 0 && inside.count < photos.count)

        for cellSize in [visible.width / 40, visible.width / 6, visible.width * 2] {
            let pins = PhotoPins(photos: photos, in: visible, cellSize: cellSize)
            let pinned = pins.pins.flatMap(\.photoIds)
            #expect(pinned.count == inside.count)
            #expect(Set(pinned) == Set(inside.map(\.id)))
            #expect(pins.photoIds.count == pinned.count)
        }
        // 칸이 화면보다 크면 하나로 묶이고, 작아지면 여러 핀으로 나뉜다.
        #expect(PhotoPins(photos: photos, in: visible, cellSize: visible.width * 2).pins.map(\.count) == [inside.count])
        #expect(PhotoPins(photos: photos, in: visible, cellSize: visible.width / 40).pins.count > 10)
    }

    @Test("범위만 바꿨을 때, 새 범위 안의 사진만 다시 세야 한다")
    func recountsWhenRangeChanges() throws {
        let aewol = try (0..<5).map { try photo("aewol-\($0)", lat: 33.463, lng: 126.309, name: "애월", detail: "애월읍 · 제주") }
        let seogwipo = try (0..<3).map { try photo("seogwipo-\($0)", lat: 33.2541, lng: 126.5601, name: "서귀포") }
        let photos = aewol + seogwipo

        let both = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let west = rect(south: 33.3, west: 126.1, north: 33.6, east: 126.4)
        let pins = PhotoPins(photos: photos, in: both, cellSize: both.width / 6)
        #expect(pins.pins.map(\.count).sorted() == [3, 5])
        let westPins = PhotoPins(photos: photos, in: west, cellSize: west.width / 6)
        #expect(westPins.pins.map(\.count) == [5])
        #expect(westPins.photoIds == Set(aewol.map(\.id)))
    }

    @Test("휴지통 사진과 위치 없는 사진이 섞였을 때, 핀에는 넣지 않고 위치 없는 사진만 따로 세야 한다")
    func leavesOutTrashedAndUnlocated() throws {
        let photos = try [
            photo("kept", lat: 33.463, lng: 126.309),
            photo("trashed", lat: 33.463, lng: 126.309, trashed: true),
            photo("film", lat: nil, lng: nil),
            photo("trashed-film", lat: nil, lng: nil, trashed: true),
        ]
        let visible = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let pins = PhotoPins(photos: photos, in: visible, cellSize: visible.width)
        #expect(pins.pins.map(\.photoIds) == [["kept"]])
        #expect(pins.unlocatedCount == 1)
        #expect(PhotoPins.fittingRect(for: [photos[1]]) == nil)
    }

    @Test("사진이 지도 폭 안에 있으면 모두 담고, 지도 폭보다 멀리 흩어지면 가장 많이 모인 곳을 담아야 한다")
    func fitsAllOrDensest() throws {
        // 서울시청, 부산역, 도쿄역. 경도 13도 안이다.
        let near = try [
            photo("seoul", lat: 37.5663, lng: 126.9779), photo("busan", lat: 35.1151, lng: 129.0422),
            photo("tokyo", lat: 35.6812, lng: 139.7671),
        ]
        let nearRect = try #require(PhotoPins.fittingRect(for: near))
        #expect(near.allSatisfy { nearRect.contains(point($0)) })

        // 에펠탑 한 장이 더해지면 경도 90도를 넘는다. 사진이 많은 한국과 일본을 담는다.
        let far = try near + [photo("paris", lat: 48.8584, lng: 2.2945)]
        let farRect = try #require(PhotoPins.fittingRect(for: far))
        #expect(near.allSatisfy { farRect.contains(point($0)) })
        #expect(!farRect.contains(point(far[3])))
        #expect(farRect.width <= PhotoPins.maximumFittingWidth)
    }

    @Test("사진이 같은 경도에서 위아래로만 멀리 흩어졌을 때, 가장 많이 모인 곳을 담아야 한다")
    func fitsDensestWhenOnlyTall() throws {
        let korea = try [
            photo("seoul", lat: 37.5663, lng: 126.9779), photo("busan", lat: 35.1151, lng: 129.0422),
            photo("jeju", lat: 33.5104, lng: 126.4914),
        ]
        // 장보고과학기지. 경도는 37도 차이라 가로로는 지도 폭 안이지만 세로로는 지도 폭보다 멀다.
        let station = try photo("jangbogo", lat: -74.6236, lng: 164.2283)
        let rect = try #require(PhotoPins.fittingRect(for: korea + [station]))
        #expect(korea.allSatisfy { rect.contains(point($0)) })
        #expect(!rect.contains(point(station)))
        #expect(rect.height <= PhotoPins.maximumFittingWidth * 1.4)
    }

    @Test("사진이 날짜변경선 양쪽에 있을 때, 지구를 한 바퀴 도는 범위가 아니라 선을 건너는 좁은 범위로 담아야 한다")
    func fitsAcrossDateLine() throws {
        // 피지 난디 공항, 사모아 아피아 항구.
        let photos = try [photo("nadi", lat: -17.7554, lng: 177.4431), photo("apia", lat: -13.8333, lng: -171.7667)]
        let rect = try #require(PhotoPins.fittingRect(for: photos))
        let world = MKMapSize.world.width
        #expect(photos.allSatisfy { rect.contains(point($0)) || rect.contains(MKMapPoint(x: point($0).x + world, y: point($0).y)) })
        #expect(rect.width < world / 10)
        #expect(rect.spans180thMeridian)
    }

    @Test("사진끼리 경도 90도 안이지만 넓히면 90도를 넘을 때, 모두 담고 세로로 긴 폰 지도에도 다 들어가야 한다")
    func judgesSpreadBeforePadding() throws {
        // 서울시청, 부산역과 아부다비 셰이크 자이드 모스크. 경도 75도쯤이라 넓히면(×1.4) 100도가 넘는다.
        let photos = try [
            photo("seoul", lat: 37.5663, lng: 126.9779), photo("busan", lat: 35.1151, lng: 129.0422),
            photo("abudhabi", lat: 24.4128, lng: 54.4750),
        ]
        let rect = try #require(PhotoPins.fittingRect(for: photos))
        #expect(photos.allSatisfy { rect.contains(point($0)) })
        #expect(rect.width > PhotoPins.maximumFittingWidth)
        // 한국과 파리를 넓혀 담을 때 지도는 극 너머가 필요해 핀 없는 가운데만 보였다.
        // 폭을 맞춘 iPhone 16 Pro 지도(402×700pt쯤)의 세로가 세계 높이 안이면 범위가 그대로 보인다.
        let widest = PhotoPins.maximumFittingWidth * 1.4
        #expect(widest / 402 * 700 < MKMapSize.world.height)
    }

    @Test("핀에 든 사진의 이름이 섞였을 때, 긴 이름이 있으면 긴 이름을, 없으면 짧은 이름을 가장 많은 것으로 붙여야 한다")
    func namesPinWithLongNameFirst() throws {
        let visible = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let mixed = try [
            photo("a", lat: 33.463, lng: 126.309, name: "애월", detail: "애월읍 · 제주"),
            photo("b", lat: 33.463, lng: 126.309, name: "애월", detail: "애월읍 · 제주"),
            photo("c", lat: 33.463, lng: 126.309, name: "협재"),
            photo("d", lat: 33.463, lng: 126.309),
        ]
        #expect(PhotoPins(photos: mixed, in: visible, cellSize: visible.width).pins.map(\.name) == ["애월읍 · 제주"])
        let shortOnly = try [photo("e", lat: 33.463, lng: 126.309, name: "애월")]
        #expect(PhotoPins(photos: shortOnly, in: visible, cellSize: visible.width).mainName == "애월")
        let nameless = try [photo("f", lat: 33.463, lng: 126.309)]
        let pin = try #require(PhotoPins(photos: nameless, in: visible, cellSize: visible.width).pins.first)
        #expect(pin.name == nil)
        #expect(PhotoMap<Int, Int>.spokenName(of: pin) == "사진 1장")
    }

    @Test("핀을 누를 때, 한 자리에서 찍은 사진은 바로 열고 떨어진 사진은 확대해야 하며 대표는 가장 최근 사진이고 그 사진부터 열어야 한다")
    func pinTapAndCover() throws {
        let visible = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let samePlace = try [
            photo("old", lat: 33.463, lng: 126.309, takenAt: "2026-10-01T05:00:00Z"),
            photo("new", lat: 33.4631, lng: 126.3091, takenAt: "2026-10-03T05:00:00Z"),
        ]
        let together = try #require(PhotoPins(photos: samePlace, in: visible, cellSize: visible.width).pins.first)
        #expect(together.isOnePlace)
        #expect(together.coverId == "new")
        #expect(together.photoIds == ["old", "new"])

        // 누르면 핀에 보이는 대표 사진부터 열고, 넘겨 보는 순서는 핀 안의 순서 그대로다.
        #expect(FolderRoute.photo(in: together, from: "지도") == .photo("new", in: ["old", "new"], from: "지도"))

        let apart = try samePlace + [photo("far", lat: 33.2541, lng: 126.5601)]
        let spread = try #require(PhotoPins(photos: apart, in: visible, cellSize: visible.width * 2).pins.first)
        #expect(!spread.isOnePlace)
    }

    @Test("날짜변경선을 넘는 범위일 때, 선 건너편의 사진도 범위 안으로 세야 한다")
    func countsAcrossDateLine() throws {
        let photos = try [photo("fiji", lat: -17.7, lng: 178.0), photo("samoa", lat: -13.8, lng: -172.0)]
        let west = MKMapPoint(CLLocationCoordinate2D(latitude: -5, longitude: 170))
        let east = MKMapPoint(CLLocationCoordinate2D(latitude: -25, longitude: -165))
        let visible = MKMapRect(
            x: west.x, y: west.y, width: east.x + MKMapSize.world.width - west.x, height: east.y - west.y
        )
        #expect(visible.spans180thMeridian)
        #expect(PhotoPins(photos: photos, in: visible, cellSize: visible.width / 6).photoIds == ["fiji", "samoa"])
    }

    @Test("범위가 날짜변경선을 넘어 왼쪽 끝이 음수일 때, 선 건너편의 사진도 범위 안으로 세야 한다")
    func countsWithNegativeOrigin() throws {
        let photos = try [photo("fiji", lat: -17.7, lng: 178.0), photo("samoa", lat: -13.8, lng: -172.0)]
        let fiji = MKMapPoint(CLLocationCoordinate2D(latitude: -17.7, longitude: 178.0))
        let samoa = MKMapPoint(CLLocationCoordinate2D(latitude: -13.8, longitude: -172.0))
        // 지도가 서쪽 끝(음수 x)에서 시작해 피지는 한 바퀴 앞의 자리(x - world)에 있다.
        let origin = fiji.x - MKMapSize.world.width - 1_000_000
        let visible = MKMapRect(x: origin, y: min(fiji.y, samoa.y) - 1_000_000, width: samoa.x - origin + 1_000_000,
                                height: abs(fiji.y - samoa.y) + 2_000_000)
        #expect(visible.minX < 0)
        #expect(PhotoPins(photos: photos, in: visible, cellSize: visible.width / 6).photoIds == ["fiji", "samoa"])
    }

    @Test("위치를 고치거나 휴지통에 보냈을 때, 다시 읽지 않아도 지도의 핀과 폴더 홈의 지도 칸 수에 바로 반영돼야 한다")
    @MainActor
    func mapFollowsEdits() async throws {
        let base = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: base)
        let home = FolderHomeModel(repository: base, editor: editor)
        let map = Loader(editor: editor) { try await base.allPhotos() }
        await home.loader.load()
        await map.load()
        let before = try #require(home.loader.value?.locatedCount)
        // photo-05는 위치가 없던 사진이다. 경복궁으로 고친다.
        #expect(PhotoPins(photos: map.value ?? [], in: .world, cellSize: MKMapSize.world.width).photoIds.contains("photo-05") == false)
        try await editor.save(PhotoEdits(locationOverride: .set(Coordinate(lat: 37.5796, lng: 126.9770))), for: "photo-05")
        home.loader.applySavedEdits()
        map.applySavedEdits()
        #expect(home.loader.value?.locatedCount == before + 1)
        #expect(PhotoPins(photos: map.value ?? [], in: .world, cellSize: MKMapSize.world.width).photoIds.contains("photo-05"))

        // 휴지통으로 간 사진은 목록에서 빠진다(`[Photo].apply`).
        var photos = try #require(map.value)
        photos.apply([.trashed(["photo-05"])])
        #expect(PhotoPins(photos: photos, in: .world, cellSize: MKMapSize.world.width).photoIds.contains("photo-05") == false)
    }

    @Test("위치 고치기를 되돌리거나 휴지통에서 꺼냈을 때, 다시 읽지 않아도 지도의 핀과 폴더 홈의 지도 칸 수가 따라와야 한다")
    @MainActor
    func mapFollowsRevertAndRestore() async throws {
        let base = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: base)
        let home = FolderHomeModel(repository: base, editor: editor)
        let map = Loader(editor: editor) { try await base.allPhotos() }
        await home.loader.load()
        await map.load()
        let before = try #require(home.loader.value?.locatedCount)
        func pinned(_ id: Photo.ID) -> Bool {
            PhotoPins(photos: map.value ?? [], in: .world, cellSize: MKMapSize.world.width).photoIds.contains(id)
        }

        // photo-05는 위치가 없던 사진이다. 경복궁으로 고쳤다가 되돌린다.
        try await editor.save(PhotoEdits(locationOverride: .set(Coordinate(lat: 37.5796, lng: 126.9770))), for: "photo-05")
        try await editor.save(PhotoEdits(locationOverride: .clear), for: "photo-05")
        home.loader.applySavedEdits()
        map.applySavedEdits()
        #expect(home.loader.value?.locatedCount == before)
        #expect(!pinned("photo-05"))

        // photo-29는 위치가 있는 사진이다. 휴지통에 보냈다가 꺼낸다.
        let located = try #require(map.value?.first { $0.id == "photo-29" })
        #expect(await BatchForm(target: BatchTarget(action: .trash, photos: [located]), editor: editor).save())
        home.loader.applySavedEdits()
        map.applySavedEdits()
        #expect(home.loader.value?.locatedCount == before - 1)
        #expect(!pinned("photo-29"))
        let trashed = try #require(try await base.trashedPhotos().first { $0.photo.id == "photo-29" }?.photo)
        #expect(await BatchForm(target: BatchTarget(action: .restore, photos: [trashed]), editor: editor).save())
        home.loader.applySavedEdits()
        map.applySavedEdits()
        #expect(home.loader.value?.locatedCount == before)
        #expect(pinned("photo-29"))
    }

    @Test("검색어가 바뀌었을 때, 앞 검색어로 묶은 핀은 그리지 않고 같은 검색어에서 다시 묶는 동안에만 옛 핀을 둬야 한다")
    func dropsPinsOfOtherFraming() throws {
        let visible = rect(south: jeju.south, west: jeju.west, north: jeju.north, east: jeju.east)
        let pins = PhotoPins(photos: [try photo("aewol", lat: 33.463, lng: 126.309)], in: visible, cellSize: visible.width)
        // "애월"을 찾아 묶은 핀. 판은 검색어와 고친 횟수다.
        let shown = ShownPins(version: "애월#0", pins: pins)
        typealias Map = PhotoMap<String, String>
        // 같은 검색어에서 사진을 고쳐 다시 묶는 중이면 옛 핀을 둔다. 비우면 깜빡인다.
        #expect(Map.drawnPins(shown, version: "애월#1", framing: "애월", pinsFraming: "애월")?.photoIds == ["aewol"])
        // 다른 검색어로 바뀌었으면 옛 핀을 버린다. 누르면 지금 결과에 없는 사진이 열린다.
        #expect(Map.drawnPins(shown, version: "협재#1", framing: "협재", pinsFraming: "애월") == nil)
        // 위치 있는 사진이 없는 검색어를 거쳐 지도가 새로 생겼으면, 이 지도가 묶은 핀이 아니라 버린다.
        #expect(Map.drawnPins(shown, version: "협재#1", framing: "협재", pinsFraming: nil) == nil)
        // 지금 판으로 묶은 핀은 그대로 그린다.
        #expect(Map.drawnPins(shown, version: "애월#0", framing: "애월", pinsFraming: nil)?.photoIds == ["aewol"])
    }

    @Test("1만 장에 위치가 흩어져 있을 때, 묶기와 처음 범위 계산이 화면을 끄는 동안 끝날 만큼 빨라야 한다")
    func groupsTenThousandQuickly() throws {
        var library = try MockLibrary.load()
        try library.addCopies(10_000)
        let photos = library.photos
        let clock = ContinuousClock()
        var fitting: MKMapRect?
        let fittingTime = clock.measure { fitting = PhotoPins.fittingRect(for: photos) }
        let all = try #require(fitting)
        // 폰 폭 402pt에 64pt 칸이다.
        let wholeTime = clock.measure { _ = PhotoPins(photos: photos, in: all, cellSize: all.width * 64 / 402) }
        let seoul = rect(south: 37.45, west: 126.85, north: 37.7, east: 127.1)
        var zoomed: PhotoPins?
        let zoomedTime = clock.measure { zoomed = PhotoPins(photos: photos, in: seoul, cellSize: seoul.width * 64 / 402) }
        print("지도 1만 장: 처음 범위 \(fittingTime), 전체 묶기 \(wholeTime), 서울 확대 묶기 \(zoomedTime), 서울 핀 \(zoomed?.pins.count ?? 0)개")
        // 서울시청 둘레에 흩은 2,000장은 모두 서울 범위 안이다.
        #expect((zoomed?.photoIds.count ?? 0) >= 2_000)
        #expect(fittingTime < .seconds(1) && wholeTime < .seconds(1) && zoomedTime < .seconds(1))
    }
}

