import Foundation
import Testing
@testable import Chaenpics

/// 날짜를 짐작한 사진의 시기 추천. 화면 없이 계산만 본다. 사람 이름은 가짜이고 장소는 공공 건물의 좌표다.
/// 날짜가 걸려 있어 `TEST_RUNNER_TZ=UTC`로도 돌린다.
struct DateSuggesterTests {
    /// 서울시청, 국립중앙박물관, 부산시청, 국립제주박물관, 대전시청.
    static let cityHall = Coordinate(lat: 37.5663, lng: 126.9779)
    static let museum = Coordinate(lat: 37.5240, lng: 126.9803)
    static let busanHall = Coordinate(lat: 35.1798, lng: 129.0750)
    static let jejuMuseum = Coordinate(lat: 33.5130, lng: 126.5480)
    static let daejeonHall = Coordinate(lat: 36.3504, lng: 127.3845)
    /// 헬싱키 대성당과 헬싱키 중앙도서관 오디. 북위 60도라 경도 한 칸이 550m쯤이다.
    static let helsinkiCathedral = Coordinate(lat: 60.1704, lng: 24.9522)
    static let helsinkiLibrary = Coordinate(lat: 60.1738, lng: 24.9380)

    /// 2024-01-01 00:00 KST부터 `day`일 뒤 `hour`시(찍은 곳 시각, 시차 +9).
    static func taken(day: Int, hour: Double = 12, tzOffset: Int = 540) -> Date {
        Date(timeIntervalSince1970: 1_704_067_200 + Double(day) * 86_400 + hour * 3_600 - Double(tzOffset) * 60)
    }

    /// `phone`은 폰 카메라로 찍은 HEIC, `saved`는 사진 앱에 있지만 찍은 표시가 없는 JPEG(메신저에서 받아 저장한 사진).
    enum Origin { case phone, saved, exif, guessed, unknown, film, edited }

    static func photo(
        _ id: String, day: Int, hour: Double = 12, tzOffset: Int = 540, at place: Coordinate? = nil, origin: Origin = .exif
    ) -> Photo {
        let takenAt = taken(day: day, hour: hour, tzOffset: tzOffset)
        let fromExif: Bool? = switch origin {
        case .exif, .edited: true
        case .guessed, .film: false
        case .phone, .saved, .unknown: nil
        }
        return Photo(
            id: id, folderId: "inbox", sha256: id, r2Key: "originals/\(id).jpg", thumbSmKey: "", thumbLgKey: "",
            mime: origin == .phone ? "image/heic" : "image/jpeg", bytes: 1, width: 4, height: 3, durationMs: nil, kind: origin == .film ? .filmScan : .photo,
            favorite: false, filmStock: nil, rollNo: nil, takenAtOriginal: takenAt,
            takenAtOverride: origin == .edited ? takenAt.addingTimeInterval(86_400) : nil, tzOffset: tzOffset,
            lat: place?.lat, lng: place?.lng, locationOverride: nil, placeName: nil, source: origin == .film ? .filmScan : .photoLibrary,
            sourceAssetId: origin == .phone || origin == .saved ? "asset-\(id)" : nil, fileName: "\(id).jpg", importedAt: takenAt, exifJson: nil, deletedAt: nil,
            takenAtFromExif: fromExif
        )
    }

    static let people: Set<Chaenpics.Tag.ID> = ["tag-garam", "tag-narae", "tag-dahye", "tag-partner"]

    static func index(_ photos: [Photo], tags: [PhotoTag] = [], faces: [Face] = [], vectors: [Photo.ID: Data] = [:]) -> DateEvidenceIndex {
        DateEvidenceIndex(photos: photos, photoTags: tags, faces: faces, peopleTags: people, vectors: vectors)
    }

    // MARK: 날짜가 확실한지

    @Test("받아 둔 값으로 가릴 때, 폰 앱과 EXIF는 확실, 필름 스캔과 수정 시각은 짐작, 고친 날짜와 서버가 값을 안 준 사진은 따로여야 한다")
    func certainty() {
        #expect(Self.photo("a", day: 0, origin: .phone).dateCertainty == .certain)
        #expect(Self.photo("b", day: 0, origin: .exif).dateCertainty == .certain)
        #expect(Self.photo("c", day: 0, origin: .guessed).dateCertainty == .guessed)
        #expect(Self.photo("d", day: 0, origin: .film).dateCertainty == .guessed)
        #expect(Self.photo("e", day: 0, origin: .edited).dateCertainty == .edited)
        #expect(Self.photo("f", day: 0, origin: .unknown).dateCertainty == .unknown)
        var bundled = Self.photo("g", day: 0, origin: .unknown)
        bundled = Photo(
            id: "g", folderId: "inbox", sha256: "g", r2Key: "", thumbSmKey: "", thumbLgKey: "", mime: "image/jpeg", bytes: 1, width: 1,
            height: 1, durationMs: nil, kind: .photo, favorite: false, filmStock: nil, rollNo: nil, takenAtOriginal: bundled.takenAtOriginal,
            takenAtOverride: nil, tzOffset: 540, lat: nil, lng: nil, locationOverride: nil, placeName: nil, source: .photoLibrary,
            sourceAssetId: "pc:bundle-1", fileName: "g.jpg", importedAt: .now, exifJson: nil, deletedAt: nil
        )
        #expect(bundled.dateCertainty == .unknown, "컴퓨터에서 올린 RAW 묶음의 id는 사진 앱 id가 아니다")
    }

    @Test("사진 앱에서 올린 사진일 때, 위치, HEIC, 라이브 포토, RAW 묶음 같은 찍은 표시가 있어야 확실하고 없으면 모름이어야 한다")
    func phoneLibraryNeedsShotSign() {
        // 메신저에서 받아 저장한 사진은 사진 앱의 시각이 저장한 때다.
        #expect(Self.photo("saved", day: 0, origin: .saved).dateCertainty == .unknown)
        #expect(Self.photo("located", day: 0, at: Self.cityHall, origin: .saved).dateCertainty == .certain)
        #expect(Self.photo("heic", day: 0, origin: .phone).dateCertainty == .certain)
        var live = Self.photo("live", day: 0, origin: .saved)
        live.kind = .live
        #expect(live.dateCertainty == .certain)
        var liveOff = Self.photo("live-off", day: 0, origin: .saved)
        liveOff.liveVideoOffAt = .now
        #expect(liveOff.dateCertainty == .certain)
        var paired = Self.photo("paired", day: 0, origin: .saved)
        paired.bundleId = "bundle-1"
        #expect(paired.dateCertainty == .certain)
        // 빌려 온 위치는 찍은 표시가 아니다.
        var borrowed = Self.photo("borrowed", day: 0, origin: .saved)
        borrowed.locationOverride = Self.cityHall
        #expect(borrowed.dateCertainty == .unknown)
    }

    @Test("스크린샷과 화면 기록일 때, 폰에서 찍었거나 EXIF가 있어도 근거로 쓰지 않아야 한다")
    func screenshotsAreNotEvidence() {
        for origin in [Origin.phone, .exif] {
            var shot = Self.photo("shot", day: 0, at: Self.cityHall, origin: origin)
            shot.kind = .screenshot
            #expect(shot.dateCertainty == .unknown)
            shot.kind = .screenRecording
            #expect(shot.dateCertainty == .unknown)
        }
    }

    @Test("서버 응답의 taken_at_from_exif를 읽을 때, 참과 거짓은 그대로이고 칸이 없으면 모름이어야 한다")
    func decodesFromExif() throws {
        let photo = Self.photo("a", day: 0, origin: .unknown)
        var json = try #require(try JSONSerialization.jsonObject(with: APIClient.encoder.encode(photo)) as? [String: Any])
        #expect(json["taken_at_from_exif"] == nil)
        let decode = { (json: [String: Any]) in try APIClient.decoder.decode(Photo.self, from: JSONSerialization.data(withJSONObject: json)) }
        #expect(try decode(json).takenAtFromExif == nil)
        json["taken_at_from_exif"] = true
        #expect(try decode(json).takenAtFromExif == true)
        json["taken_at_from_exif"] = false
        #expect(try decode(json).takenAtFromExif == false)
    }

    @Test("찍은 곳의 자정 근처일 때, 날 번호는 기기의 시간대가 아니라 찍은 곳의 달력을 따라야 한다")
    func localDayAcrossMidnight() {
        let lateSeoul = Self.photo("a", day: 10, hour: 23.9)
        let earlySeoul = Self.photo("b", day: 11, hour: 0.1)
        let paris = Self.photo("c", day: 10, hour: 23.9, tzOffset: 60)
        #expect(earlySeoul.localDayNumber - lateSeoul.localDayNumber == 1)
        #expect(paris.localDayNumber == lateSeoul.localDayNumber)
        #expect(lateSeoul.localDay(of: lateSeoul.takenAt) == "2024-01-11")
    }

    // MARK: 추천 규칙

    @Test("드물게 나오는 사람과 같은 동네가 함께 맞을 때, 그 확실한 사진의 날을 까닭과 함께 추천해야 한다")
    func suggestsByPersonAndPlace() throws {
        let photos = [
            Self.photo("trip-1", day: 40, at: Self.busanHall),
            Self.photo("trip-2", day: 41, at: Self.busanHall),
            Self.photo("other", day: 90, at: Self.cityHall),
            Self.photo("guess", day: 300, at: Self.busanHall, origin: .guessed),
        ]
        let tags = [PhotoTag(photoId: "trip-1", tagId: "tag-garam"), PhotoTag(photoId: "guess", tagId: "tag-garam")]
        let suggestions = try DateSuggester.suggestions(for: [photos[3]], in: Self.index(photos, tags: tags))
        #expect(suggestions.map(\.evidence.id) == ["trip-1"])
        #expect(suggestions.first?.reasons == [.person, .place])
    }

    @Test("늘 같이 찍는 사람 하나만 맞을 때, 시기를 가르지 못해 추천하지 않아야 한다")
    func weakSingleReasonIsNotEnough() throws {
        var photos = (0..<40).map { Self.photo("daily-\($0)", day: $0 * 3) }
        photos.append(Self.photo("guess", day: 500, origin: .guessed))
        let tags = photos.map { PhotoTag(photoId: $0.id, tagId: "tag-partner") }
        #expect(try DateSuggester.suggestions(for: [photos.last!], in: Self.index(photos, tags: tags)).isEmpty)
    }

    @Test("자주 가는 곳에서 찍은 사진만 있을 때, 장소 하나로는 추천하지 않아야 한다")
    func frequentPlaceIsWeak() throws {
        var photos = (0..<30).map { Self.photo("home-\($0)", day: $0 * 5, at: Self.museum) }
        photos.append(Self.photo("guess", day: 400, at: Self.museum, origin: .guessed))
        #expect(try DateSuggester.suggestions(for: [photos.last!], in: Self.index(photos)).isEmpty)
    }

    @Test("짐작한 사진, 고친 날짜, 모르는 사진만 맞을 때, 그 사진들은 근거가 되지 않아야 한다")
    func onlyCertainPhotosAreEvidence() throws {
        let photos = [
            Self.photo("guessed-twin", day: 10, at: Self.jejuMuseum, origin: .guessed),
            Self.photo("edited-twin", day: 11, at: Self.jejuMuseum, origin: .edited),
            Self.photo("unknown-twin", day: 12, at: Self.jejuMuseum, origin: .unknown),
            Self.photo("guess", day: 300, at: Self.jejuMuseum, origin: .guessed),
        ]
        let tags = photos.map { PhotoTag(photoId: $0.id, tagId: "tag-narae") }
        #expect(try DateSuggester.suggestions(for: [photos[3]], in: Self.index(photos, tags: tags)).isEmpty)
    }

    @Test("고른 사진이 짐작한 사진이 아닐 때, 추천하지 않아야 한다")
    func onlyGuessedTargets() throws {
        let photos = [Self.photo("trip", day: 40, at: Self.busanHall), Self.photo("certain", day: 41, at: Self.busanHall)]
        let tags = photos.map { PhotoTag(photoId: $0.id, tagId: "tag-garam") }
        #expect(try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos, tags: tags)).isEmpty)
        let unknown = Self.photo("unknown", day: 41, at: Self.busanHall, origin: .unknown)
        #expect(try DateSuggester.suggestions(for: [unknown], in: Self.index(photos + [unknown], tags: tags)).isEmpty)
    }

    @Test("벡터가 없는 사진일 때, 사람과 장소만으로 추천하고 벡터가 있으면 닮은 장면도 까닭이 되어야 한다")
    func sceneNeedsVectors() throws {
        let photos = [Self.photo("trip", day: 40, at: Self.daejeonHall), Self.photo("guess", day: 300, at: Self.daejeonHall, origin: .guessed)]
        let tags = photos.map { PhotoTag(photoId: $0.id, tagId: "tag-dahye") }
        let without = try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos, tags: tags))
        #expect(without.first?.reasons == [.person, .place])

        var random = SeededRandom(seed: 1)
        let base = random.unitVector()
        let vectors = ["trip": FeaturePrintAnalyzer.encode(base), "guess": FeaturePrintAnalyzer.encode(random.near(base, spread: 0.1))]
        let with = try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos, tags: tags, vectors: vectors))
        #expect(with.first?.reasons == [.person, .place, .scene])
    }

    @Test("거의 같은 사진 하나만 확실할 때, 장면만으로도 추천해야 한다")
    func sameSceneAlone() throws {
        var random = SeededRandom(seed: 2)
        let base = random.unitVector()
        let photos = [Self.photo("original", day: 70), Self.photo("copy", day: 600, origin: .guessed), Self.photo("far", day: 80)]
        let vectors = [
            "original": FeaturePrintAnalyzer.encode(base), "copy": FeaturePrintAnalyzer.encode(random.near(base, spread: 0.05)),
            "far": FeaturePrintAnalyzer.encode(random.unitVector()),
        ]
        let suggestions = try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos, vectors: vectors))
        #expect(suggestions.map(\.evidence.id) == ["original"] && suggestions.first?.reasons == [.scene])
    }

    @Test("비슷한 세기의 시기가 넷 이상일 때, 시기를 가르지 못한 것으로 보고 추천하지 않아야 한다")
    func ambiguousPeriods() throws {
        // 네 사람이 각자 다른 날 한 번씩 나왔고, 짐작한 사진에는 넷이 다 나왔다. 시기마다 1점이라 어느 날인지 가를 수 없다.
        let friends = Self.people.sorted()
        var photos = friends.indices.map { Self.photo("visit-\($0)", day: $0 * 30) }
        photos.append(Self.photo("guess", day: 400, origin: .guessed))
        let tags = friends.enumerated().flatMap { i, tag in
            [PhotoTag(photoId: "visit-\(i)", tagId: tag), PhotoTag(photoId: "guess", tagId: tag)]
        }
        #expect(friends.count > DateSuggester.maxSuggestions)
        #expect(try DateSuggester.suggestions(for: [photos.last!], in: Self.index(photos, tags: tags)).isEmpty)
        let three = tags.filter { $0.tagId != friends[0] }
        #expect(try DateSuggester.suggestions(for: [photos.last!], in: Self.index(photos, tags: three)).count == 3)
    }

    @Test("시기가 셋 이하로 갈릴 때, 점수 순으로 많아야 셋까지 추천해야 한다")
    func upToThree() throws {
        let photos = [
            Self.photo("spring", day: 90, at: Self.jejuMuseum), Self.photo("summer", day: 180, at: Self.jejuMuseum),
            Self.photo("summer-2", day: 181, at: Self.jejuMuseum), Self.photo("guess", day: 400, at: Self.jejuMuseum, origin: .guessed),
        ]
        let tags = photos.map { PhotoTag(photoId: $0.id, tagId: "tag-narae") }
        let suggestions = try DateSuggester.suggestions(for: [photos[3]], in: Self.index(photos, tags: tags))
        #expect(suggestions.count == 2)
        #expect(suggestions.first.map { ["summer", "summer-2"].contains($0.evidence.id) } == true, "이틀에 걸친 여름이 더 세다")
        #expect(suggestions.last?.evidence.id == "spring")
    }

    @Test("이름 붙인 얼굴만 있을 때도, 그 사람이 나온 사진으로 보아야 한다")
    func facesCountAsPeople() throws {
        let photos = [Self.photo("trip", day: 40, at: Self.busanHall), Self.photo("guess", day: 300, at: Self.busanHall, origin: .guessed)]
        let faces = photos.map { Face(id: "face-\($0.id)", photoId: $0.id, tagId: "tag-garam", embedding: nil) }
        let suggestions = try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos, faces: faces))
        #expect(suggestions.first?.reasons == [.person, .place])
    }

    // MARK: 여러 장

    @Test("여러 장이 같은 시기를 가리킬 때, 그 시기를 추천하고 근거가 없는 사진은 막지 않아야 한다")
    func severalAgree() throws {
        let photos = [
            Self.photo("trip", day: 40, at: Self.busanHall), Self.photo("trip-2", day: 41, at: Self.busanHall),
            Self.photo("g1", day: 300, at: Self.busanHall, origin: .guessed), Self.photo("g2", day: 300, origin: .guessed),
            Self.photo("g3", day: 301, at: Self.busanHall, origin: .guessed),
        ]
        let tags = ["trip", "g1", "g3"].map { PhotoTag(photoId: $0, tagId: "tag-garam") }
        let suggestions = try DateSuggester.suggestions(for: Array(photos[2...]), in: Self.index(photos, tags: tags))
        #expect(suggestions.map(\.evidence.id) == ["trip"])
    }

    @Test("여러 장이 서로 다른 시기로 보일 때, 추천하지 않아야 한다")
    func severalDisagree() throws {
        let photos = [
            Self.photo("busan", day: 40, at: Self.busanHall), Self.photo("jeju", day: 200, at: Self.jejuMuseum),
            Self.photo("g1", day: 300, at: Self.busanHall, origin: .guessed), Self.photo("g2", day: 300, at: Self.jejuMuseum, origin: .guessed),
        ]
        let tags = [
            PhotoTag(photoId: "busan", tagId: "tag-garam"), PhotoTag(photoId: "g1", tagId: "tag-garam"),
            PhotoTag(photoId: "jeju", tagId: "tag-narae"), PhotoTag(photoId: "g2", tagId: "tag-narae"),
        ]
        let index = Self.index(photos, tags: tags)
        #expect(try DateSuggester.suggestions(for: [photos[2]], in: index).map(\.evidence.id) == ["busan"])
        #expect(try DateSuggester.suggestions(for: [photos[2], photos[3]], in: index).isEmpty)
        #expect(try DateSuggester.suggestions(for: [photos[2], photos[0]], in: index).isEmpty, "확실한 사진이 섞이면 추천하지 않는다")
    }

    @Test("여러 장이 이틀씩 이어진 날(0, 2, 4, 6일)을 가리킬 때, 모두에 맞는 시기가 없으니 추천하지 않아야 한다")
    func chainedDaysDoNotAgree() throws {
        let people = ["tag-garam", "tag-narae", "tag-dahye", "tag-partner"]
        let certain = people.indices.map { Self.photo("c\($0)", day: $0 * 2) }
        let guessed = people.indices.map { Self.photo("g\($0)", day: 300, origin: .guessed) }
        let tags = people.enumerated().flatMap { i, tag in
            [PhotoTag(photoId: "c\(i)", tagId: tag), PhotoTag(photoId: "g\(i)", tagId: tag)]
        }
        let index = Self.index(certain + guessed, tags: tags)
        #expect(try DateSuggester.suggestions(for: [guessed[0]], in: index).map(\.evidence.id) == ["c0"])
        #expect(try !DateSuggester.suggestions(for: Array(guessed.prefix(2)), in: index).isEmpty, "이틀 차이는 같은 때로 본다")
        #expect(try DateSuggester.suggestions(for: Array(guessed.prefix(3)), in: index).isEmpty, "0일과 4일은 같은 때가 아니다")
        #expect(try DateSuggester.suggestions(for: guessed, in: index).isEmpty)
    }

    @Test("여러 장 가운데 한 장이 시기를 가르지 못할 때, 다른 장에 근거가 있어도 추천하지 않아야 한다")
    func ambiguousTargetBlocksAll() throws {
        var random = SeededRandom(seed: 21)
        let scene = FeaturePrintAnalyzer.encode(random.unitVector())
        // look은 거의 같은 사진이 멀리 떨어진 네 날에 있어 시기를 가르지 못한다.
        let lookalikes = [10, 50, 90, 130].map { Self.photo("same-\($0)", day: $0) }
        let photos = lookalikes + [
            Self.photo("garam", day: 200),
            Self.photo("clear", day: 300, origin: .guessed), Self.photo("look", day: 300, origin: .guessed),
            Self.photo("blank", day: 300, origin: .guessed),
        ]
        let vectors = Dictionary(uniqueKeysWithValues: (lookalikes.map(\.id) + ["look"]).map { ($0, scene) })
        let tags = ["garam", "clear"].map { PhotoTag(photoId: $0, tagId: "tag-garam") }
        let index = Self.index(photos, tags: tags, vectors: vectors)
        let clear = photos[5], look = photos[6], blank = photos[7]
        #expect(try DateSuggester.suggestions(for: [clear], in: index).map(\.evidence.id) == ["garam"])
        #expect(try DateSuggester.suggestions(for: [look], in: index).isEmpty)
        #expect(try DateSuggester.suggestions(for: [clear, blank], in: index).map(\.evidence.id) == ["garam"], "근거가 없는 장은 건너뛴다")
        #expect(try DateSuggester.suggestions(for: [clear, look], in: index).isEmpty)
    }

    @Test("여러 장의 공통 구간이 좁을 때, 구간 안의 근거를 보이고 같은 근거를 두 줄로 보이지 않아야 한다")
    func evidenceInsideSharedWindow() throws {
        var random = SeededRandom(seed: 22)
        let scene = FeaturePrintAnalyzer.encode(random.unitVector())
        // a의 시기는 0~2일. 0일(가람, 부산시청)이 2일(닮은 장면)보다 세지만 b는 2일에만 맞는다.
        let photos = [
            Self.photo("day0", day: 0, at: Self.busanHall), Self.photo("day2", day: 2),
            Self.photo("a", day: 300, at: Self.busanHall, origin: .guessed), Self.photo("b", day: 300, origin: .guessed),
        ]
        let tags = [
            PhotoTag(photoId: "day0", tagId: "tag-garam"), PhotoTag(photoId: "a", tagId: "tag-garam"),
            PhotoTag(photoId: "day2", tagId: "tag-narae"), PhotoTag(photoId: "b", tagId: "tag-narae"),
        ]
        let index = Self.index(photos, tags: tags, vectors: ["day2": scene, "a": scene])
        #expect(try DateSuggester.suggestions(for: [photos[2]], in: index).map(\.evidence.id) == ["day0"])
        #expect(try DateSuggester.suggestions(for: [photos[2], photos[3]], in: index).map(\.evidence.id) == ["day2"])

        // c의 2일 근거가 d의 0일, 4일 두 시기와 모두 겹친다.
        let more = [
            Self.photo("mid", day: 2, at: Self.jejuMuseum), Self.photo("first", day: 0), Self.photo("last", day: 4),
            Self.photo("c", day: 300, at: Self.jejuMuseum, origin: .guessed), Self.photo("d", day: 300, origin: .guessed),
        ]
        let moreTags = [
            PhotoTag(photoId: "mid", tagId: "tag-garam"), PhotoTag(photoId: "c", tagId: "tag-garam"),
            PhotoTag(photoId: "first", tagId: "tag-narae"), PhotoTag(photoId: "d", tagId: "tag-narae"),
            PhotoTag(photoId: "last", tagId: "tag-dahye"), PhotoTag(photoId: "d", tagId: "tag-dahye"),
        ]
        let moreIndex = Self.index(more, tags: moreTags)
        #expect(try DateSuggester.suggestions(for: [more[4]], in: moreIndex).map(\.evidence.id).sorted() == ["first", "last"])
        #expect(try DateSuggester.suggestions(for: [more[3], more[4]], in: moreIndex).map(\.evidence.id) == ["mid"])
    }

    @Test("위도가 높은 곳일 때, 경도로 두 칸 떨어졌어도 1km 안이면 가까운 장소로 보아야 한다")
    func longitudeNeighborsFollowLatitude() throws {
        let library = Self.helsinkiLibrary, cathedral = Self.helsinkiCathedral
        #expect(library.distance(to: cathedral) < DateSuggester.nearDistance)
        #expect(abs(DateEvidenceIndex.PlaceCell(library).lng - DateEvidenceIndex.PlaceCell(cathedral).lng) == 2)
        let photos = [Self.photo("library", day: 5, at: library), Self.photo("scan", day: 300, at: cathedral, origin: .guessed)]
        let suggestions = try DateSuggester.suggestions(for: [photos[1]], in: Self.index(photos))
        #expect(suggestions.map(\.evidence.id) == ["library"])
        #expect(suggestions.first?.reasons == [.place])
    }

    @Test("작업이 취소됐을 때, 계산을 멈추고 취소를 던져야 한다")
    func cancellation() async throws {
        let photos = (0..<3_000).map { Self.photo("p\($0)", day: $0) } + [Self.photo("guess", day: 9_000, origin: .guessed)]
        let index = Self.index(photos)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try DateSuggester.suggestions(for: [photos.last!], in: index)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test("4바이트 경계에 놓이지 않은 벡터일 때도, 거리는 배열로 푼 값과 같아야 한다")
    func unalignedVectors() {
        var random = SeededRandom(seed: 3)
        let a = random.unitVector(), b = random.unitVector()
        let shifted = (Data([0]) + FeaturePrintAnalyzer.encode(a)).dropFirst()
        let expected = FeaturePrintAnalyzer.distance(a, b)
        #expect(abs(DateSuggester.featureDistance(shifted, FeaturePrintAnalyzer.encode(b)) - expected) < 1e-5)
    }

    // MARK: 정확도와 시간

    @Test("가짜 라이브러리에서 확실한 사진의 날짜를 가렸을 때, 추천은 대부분 맞고 틀린 추천은 드물어야 한다")
    func accuracyOnFakeLibrary() throws {
        let fake = FakeLibrary.make(days: 365, events: 30, seed: 7)
        let result = try DateSuggestionAccuracy.measure(
            photos: fake.photos, photoTags: fake.tags, faces: [], peopleTags: fake.people, vectors: fake.vectors, hiding: fake.hidden
        )
        print("date-suggest accuracy:", result, "events hidden:", fake.hiddenEvents, "daily hidden:", fake.hidden.count - fake.hiddenEvents)
        #expect(result.tried == fake.hidden.count)
        #expect(Double(result.wrong) <= Double(result.suggested) * 0.1, "틀린 추천은 추천의 10% 이하")
        #expect(result.anyRight >= fake.hiddenEvents * 7 / 10, "행사 사진의 70% 이상은 맞는 시기가 나온다")
    }

    @Test("사진 1만 3천 장, 벡터 768개일 때, 앱과 같은 길(500장씩 장부 읽기)로 한 장과 스무 장을 추천하는 시간과 메모리를 잰다")
    func timing() async throws {
        var random = SeededRandom(seed: 11)
        let count = 13_000
        let places = [Self.cityHall, Self.museum, Self.busanHall, Self.jejuMuseum, Self.daejeonHall]
        let photos = (0..<count).map { i in
            Self.photo("p\(i)", day: i / 10, at: i % 3 == 0 ? nil : places[i % places.count], origin: i % 50 == 0 ? .guessed : .exif)
        }
        let tags = photos.enumerated().compactMap { i, photo in i % 4 == 0 ? PhotoTag(photoId: photo.id, tagId: "tag-partner") : nil }
        let rows = photos.map { (photoId: $0.id, result: FeaturePrintAnalyzer.encode(random.unitVector())) }
        let ledgerFile = FileManager.default.temporaryDirectory.appending(path: "date-suggest-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: ledgerFile) }
        let ledger = AnalysisLedger(file: ledgerFile)
        try await ledger.record(rows, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        let guessed = photos.filter { $0.dateCertainty == .guessed }

        let clock = ContinuousClock()
        let before = Self.footprint()
        var peak = before
        // 시트가 하는 대로 확실한 사진과 대상의 벡터만 읽는다.
        func open(_ targets: [Photo]) async throws -> (read: Duration, index: Duration, suggest: Duration, vectors: Int) {
            let wanted = photos.filter { $0.dateCertainty == .certain }.map(\.id) + targets.map(\.id)
            var vectors: [Photo.ID: Data] = [:]
            let read = try await clock.measure { vectors = try await DateSuggestionLoader.vectors(of: wanted, in: ledger) }
            var index: DateEvidenceIndex?
            let build = clock.measure { index = Self.index(photos, tags: tags, vectors: vectors) }
            let suggest = try clock.measure { _ = try DateSuggester.suggestions(for: targets, in: index!) }
            peak = max(peak, Self.footprint())
            return (read, build, suggest, vectors.count)
        }
        let one = try await open([guessed[0]])
        let twenty = try await open(Array(guessed.prefix(20)))
        let thirty = try await open(Array(guessed.prefix(DateSuggestionLoader.maxTargets)))
        print("date-suggest timing: one \(one), twenty \(twenty), thirty \(thirty)")
        print("date-suggest memory: before \(before / 1_048_576)MB, peak \(peak / 1_048_576)MB")
        #expect(one.vectors == count - guessed.count + 1)
        #expect(thirty.read + thirty.index + thirty.suggest < .seconds(5), "시뮬레이터에서 1초 안쪽이어야 하는 계산이라 넉넉히 둔다")
    }

    /// 이 프로세스가 쓰는 메모리(phys_footprint, 바이트). Xcode 메모리 막대와 같은 값이다.
    static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    // MARK: 따로 모아 견주기

    @Test("사람, 장소, 장면으로 후보를 모아 견줄 때, 확실한 사진 모두와 하나씩 견준 것과 근거, 점수, 거리가 같아야 한다")
    func matchesPlainComparison() throws {
        var random = SeededRandom(seed: 23)
        let places = [Self.cityHall, Self.museum, Self.busanHall, Self.helsinkiCathedral, Self.helsinkiLibrary]
        let names = Array(Self.people)
        let bases = (0..<6).map { _ in random.unitVector() }
        var photos: [Photo] = []
        var tags: [PhotoTag] = []
        var vectors: [Photo.ID: Data] = [:]
        for index in 0..<400 {
            let place = Int.random(in: 0..<3, using: &random) == 0 ? nil : places.randomElement(using: &random)
            let photo = Self.photo("p\(index)", day: Int.random(in: 0..<300, using: &random), at: place, origin: index < 40 ? .guessed : .exif)
            photos.append(photo)
            if Bool.random(using: &random) { tags.append(PhotoTag(photoId: photo.id, tagId: names.randomElement(using: &random)!)) }
            // 장면의 경계(0.3, 0.45) 둘레에 고루 놓이게 퍼뜨린다. 몇 장은 길이가 다른 벡터다.
            if index % 50 == 7 {
                vectors[photo.id] = FeaturePrintAnalyzer.encode(random.unitVector(count: 512))
            } else if index % 9 != 0 {
                let spread = Float.random(in: 0.1...0.7, using: &random)
                vectors[photo.id] = FeaturePrintAnalyzer.encode(random.near(bases.randomElement(using: &random)!, spread: spread))
            }
        }
        let index = Self.index(photos, tags: tags, vectors: vectors)
        var compared = 0
        let batched = try DateSuggester.sceneMatches(for: Array(photos.prefix(40)), in: index)
        for target in photos.prefix(40) {
            let fast = try DateSuggester.evidence(for: target, in: index).map(Self.summary)
            let plain = Self.plainEvidence(for: target, in: index).map(Self.summary)
            let together = try DateSuggester.evidence(for: target, in: index, scenes: batched[target.id]).map(Self.summary)
            #expect(fast == plain, "\(target.id)")
            #expect(together == plain, "여러 장을 한 번에 견줘도 같아야 한다 \(target.id)")
            compared += plain.filter { $0.reasons.contains(.scene) }.count
        }
        #expect(compared > 20, "닮은 장면이 충분히 섞여야 견줘 볼 수 있다")
    }

    private struct EvidenceSummary: Equatable {
        let id: Photo.ID
        let reasons: [DateSuggestionReason]
        let score: Double
        let sceneDistance: Double
    }

    private static func summary(_ evidence: DateSuggester.Evidence) -> EvidenceSummary {
        EvidenceSummary(id: evidence.evidence.id, reasons: evidence.reasons, score: evidence.score, sceneDistance: evidence.sceneDistance)
    }

    /// 후보를 모으기 전의 방법 그대로. 확실한 사진마다 세 가지를 모두 견준다.
    private static func plainEvidence(for target: Photo, in index: DateEvidenceIndex) -> [DateSuggester.Evidence] {
        let targetPeople = index.people[target.id] ?? []
        let targetVector = index.vectors[target.id]
        let nearby: Set<Int> = target.location.map { location in
            Set(index.certainNear(location).filter {
                index.certain[$0].location.map { $0.distance(to: location) <= DateSuggester.nearDistance } == true
            })
        } ?? []
        var found: [DateSuggester.Evidence] = []
        for (position, photo) in index.certain.enumerated() {
            var reasons: [DateSuggestionReason] = []
            var score = 0.0
            var distance = Double.infinity
            let shared = targetPeople.intersection(index.people[photo.id] ?? [])
            if let rarest = shared.map({ DateSuggester.rarity(days: index.personDays[$0] ?? 1) }).max() {
                reasons.append(.person)
                score += rarest
            }
            if nearby.contains(position), let location = photo.location {
                reasons.append(.place)
                score += DateSuggester.rarity(days: index.placeDays[DateEvidenceIndex.PlaceCell(location)] ?? 1)
            }
            if let targetVector, let vector = index.vectors[photo.id] {
                distance = DateSuggester.featureDistance(targetVector, vector)
                if distance <= DateSuggester.sceneDistance {
                    reasons.append(.scene)
                    score += distance <= DateSuggester.sameSceneDistance ? 1 : 0.5
                }
            }
            if !reasons.isEmpty {
                found.append(DateSuggester.Evidence(evidence: photo, reasons: reasons, score: score, sceneDistance: distance))
            }
        }
        return found
    }
}

/// 재현되는 난수. 시험이 돌 때마다 같은 가짜 데이터를 만든다.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func unitVector(count: Int = 768) -> [Float] {
        normalized((0..<count).map { _ in Float.random(in: -1...1, using: &self) })
    }

    /// `base` 가까이의 길이 1인 벡터. 두 벡터의 거리는 대략 `spread`다.
    mutating func near(_ base: [Float], spread: Float) -> [Float] {
        let noise = unitVector(count: base.count)
        return normalized(zip(base, noise).map { $0 + spread * $1 })
    }

    private func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return vector.map { $0 / length }
    }
}

/// 날마다 집(박물관)에서 짝꿍과 찍은 사진과, 가끔 다른 공공 건물에 처음 보는 사람과 간 행사가 섞인 가짜 라이브러리.
/// 행사마다 한 장, 날마다 찍은 사진 몇 장의 날짜를 가린다.
struct FakeLibrary {
    let photos: [Photo]
    let tags: [PhotoTag]
    let vectors: [Photo.ID: Data]
    let people: Set<Chaenpics.Tag.ID>
    let hidden: Set<Photo.ID>
    let hiddenEvents: Int

    static func make(days: Int, events: Int, seed: UInt64) -> FakeLibrary {
        var random = SeededRandom(seed: seed)
        let places = [
            DateSuggesterTests.cityHall, DateSuggesterTests.busanHall, DateSuggesterTests.jejuMuseum, DateSuggesterTests.daejeonHall,
            Coordinate(lat: 35.8714, lng: 128.6014), // 대구시청
            Coordinate(lat: 35.1595, lng: 126.8526), // 광주시청
        ]
        var photos: [Photo] = []
        var tags: [PhotoTag] = []
        var vectors: [Photo.ID: Data] = [:]
        var people: Set<Chaenpics.Tag.ID> = ["tag-partner"]
        var hidden: Set<Photo.ID> = []
        let home = DateSuggesterTests.museum
        for day in 0..<days {
            for shot in 0..<2 {
                let id = "daily-\(day)-\(shot)"
                photos.append(DateSuggesterTests.photo(id, day: day, hour: 9 + Double(shot) * 10, at: home))
                tags.append(PhotoTag(photoId: id, tagId: "tag-partner"))
                vectors[id] = FeaturePrintAnalyzer.encode(random.unitVector())
                if day % 37 == 0, shot == 0 { hidden.insert(id) }
            }
        }
        for event in 0..<events {
            let day = event * (days / events) + 3
            let guest = "tag-guest-\(event)"
            people.insert(guest)
            let place = places[event % places.count]
            let scene = random.unitVector()
            for shot in 0..<6 {
                let id = "event-\(event)-\(shot)"
                let spot = Coordinate(lat: place.lat + Double(shot) * 0.001, lng: place.lng)
                photos.append(DateSuggesterTests.photo(id, day: day + shot / 4, hour: 10 + Double(shot), at: shot == 5 ? nil : spot))
                if shot % 2 == 0 { tags.append(PhotoTag(photoId: id, tagId: guest)) }
                if shot % 3 == 0 { tags.append(PhotoTag(photoId: id, tagId: "tag-partner")) }
                vectors[id] = FeaturePrintAnalyzer.encode(random.near(scene, spread: 0.15))
            }
            // 사람이 안 나온 장을 가린다. 장소와 장면으로 찾아야 한다. 세 번에 한 번은 위치도 없는 장이다.
            hidden.insert(event % 3 == 0 ? "event-\(event)-5" : "event-\(event)-1")
        }
        let hiddenEvents = hidden.filter { $0.hasPrefix("event-") }.count
        return FakeLibrary(photos: photos, tags: tags, vectors: vectors, people: people, hidden: hidden, hiddenEvents: hiddenEvents)
    }
}
