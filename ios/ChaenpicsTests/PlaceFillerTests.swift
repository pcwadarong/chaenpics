import Foundation
import Testing
@testable import Chaenpics

/// 네트워크 없이 정해 둔 주소를 준다. 좌표는 목데이터의 공개된 장소(서울시청, 여의도)다.
private actor FakeLookup: PlaceLookup {
    enum Answer {
        case address(PlaceAddress?)
        case unavailable
        case failed
    }

    private var answers: [String: [Answer]]
    private(set) var asked: [String] = []
    /// 물을 때 같이 할 일. 묻는 사이에 네트워크가 끊기거나 사람이 이름을 고친 것을 흉내 낸다.
    private var onAsk: [String: @Sendable () async -> Void] = [:]

    init(_ answers: [String: [Answer]]) {
        self.answers = answers
    }

    func whenAsked(_ spot: String, _ action: @escaping @Sendable () async -> Void) {
        onAsk[spot] = action
    }

    func address(at coordinate: Coordinate) async throws -> PlaceAddress? {
        let spot = PlaceLookupMisses.Spot(coordinate).key
        asked.append(spot)
        await onAsk.removeValue(forKey: spot)?()
        guard var queue = answers[spot], !queue.isEmpty else { return nil }
        let answer = queue.removeFirst()
        answers[spot] = queue.isEmpty ? [answer] : queue
        switch answer {
        case .address(let address): return address
        case .unavailable: throw PlaceLookupUnavailable()
        case .failed: throw PlaceLookupFailed()
        }
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

private actor Sleeps {
    private(set) var all: [Duration] = []
    func add(_ duration: Duration) { all.append(duration) }
}

struct PlaceFillerTests {
    static let cityHall = "37.566,126.978"
    static let yeouido = "37.529,126.933"
    static let cityHallAddress = PlaceAddress(
        countryCode: "KR", administrativeArea: "서울특별시", locality: "서울특별시", subLocality: "태평로1가"
    )
    static let yeouidoAddress = PlaceAddress(
        countryCode: "KR", administrativeArea: "서울특별시", locality: "서울특별시", subLocality: "여의도동"
    )

    private let repository: MockPhotoRepository
    private let misses = PlaceLookupMisses(suiteName: "PlaceFillerTests-\(UUID())", key: "misses")
    private let online = Switch(true)
    private let sleeps = Sleeps()

    /// 이름이 빈 사진은 photo-02(서울시청)와, 여기서 이름을 지운 photo-03(여의도)이다.
    /// photo-09(여의도)는 짧은 이름만 남겨 긴 이름만 비게 한다.
    init() throws {
        var library = try MockLibrary.load()
        for index in library.photos.indices {
            switch library.photos[index].id {
            case "photo-03": library.photos[index].placeName = nil; library.photos[index].placeDetail = nil
            case "photo-09": library.photos[index].placeDetail = nil
            default: break
            }
        }
        repository = MockPhotoRepository(library: library)
    }

    private func filler(_ lookup: FakeLookup, batchSize: Int = 20, maxRefusals: Int = 5, maxFailures: Int = 5) -> PlaceFiller {
        let online = online, sleeps = sleeps
        return PlaceFiller(
            repository: repository, lookup: lookup, misses: misses, isOnline: { online.isOn },
            pacing: PlaceFiller.Pacing(batchSize: batchSize, maxRefusalsPerPhoto: maxRefusals, maxFailuresInRow: maxFailures),
            sleep: { await sleeps.add($0) }
        )
    }

    private func photo(_ id: Photo.ID) async throws -> Photo { try await repository.photo(id: id) }

    private var lookup: FakeLookup {
        FakeLookup([Self.cityHall: [.address(Self.cityHallAddress)], Self.yeouido: [.address(Self.yeouidoAddress)]])
    }

    @Test("이름이 빈 사진이 있을 때, 빈 칸만 채우고 이미 있는 이름은 그대로 두어야 한다")
    func fillsOnlyEmpty() async throws {
        let before = try await repository.allPhotos()
        let lookup = lookup
        #expect(await filler(lookup).run() == .finished)

        let cityHall = try await photo("photo-02"), yeouido = try await photo("photo-03"), shortOnly = try await photo("photo-09")
        #expect(cityHall.placeName == "태평로1가" && cityHall.placeDetail == "태평로1가 · 서울")
        #expect(yeouido.placeName == "여의도동" && yeouido.placeDetail == "여의도동 · 서울")
        #expect(shortOnly.placeName == "여의도" && shortOnly.placeDetail == "여의도동 · 서울")
        // 같은 자리는 한 번만 묻는다. photo-03과 photo-09는 같은 자리다.
        let asked = await lookup.asked
        #expect(asked.count == 2 && Set(asked) == [Self.cityHall, Self.yeouido])

        let changed: Set<Photo.ID> = ["photo-02", "photo-03", "photo-09"]
        let after = try await repository.allPhotos()
        #expect(before.filter { !changed.contains($0.id) } == after.filter { !changed.contains($0.id) })
    }

    @Test("이름을 채운 뒤에, 네트워크 없이 저장된 이름으로 검색되어야 한다")
    func searchesSavedName() async throws {
        #expect(await filler(lookup).run() == .finished)
        online.isOn = false

        let search = SearchLibrary(
            folders: try await repository.folders(), photos: try await repository.allPhotos(), tags: try await repository.tags(),
            photoTags: try await repository.photoTags(), memos: try await repository.memos(),
            dismissed: try await repository.dismissedSuggestions(), inboxId: try await repository.inboxFolderId()
        )
        let found = search.result(for: SearchQuery(text: "태평로1가", offMeanings: [], scopeId: nil))
        #expect(found.meanings.map(\.title) == ["장소 · 태평로1가"])
        #expect(Set(found.sections.flatMap(\.cells).map(\.id)) == ["photo-02"])
    }

    @Test("사람이 이름을 고친 뒤에 찾은 이름이 오면, 고친 이름을 덮지 않아야 한다")
    func keepsNameEditedMeanwhile() async throws {
        let lookup = lookup
        let repository = repository
        await lookup.whenAsked(Self.cityHall) {
            _ = try? await repository.editPhotos(["photo-02": PhotoEdits(placeName: .set("시청 앞"))], confirmedCount: nil)
        }
        #expect(await filler(lookup).run() == .finished)

        let photo = try await photo("photo-02")
        #expect(photo.placeName == "시청 앞" && photo.placeDetail == "태평로1가 · 서울")
    }

    @Test("한도에 걸렸을 때, 찾은 것은 저장하고 쉬었다가 같은 사진부터 다시 물어야 한다")
    func pausesWhenThrottled() async throws {
        let lookup = FakeLookup([
            Self.cityHall: [.address(Self.cityHallAddress)],
            Self.yeouido: [.unavailable, .unavailable, .address(Self.yeouidoAddress)],
        ])
        let filler = filler(lookup)
        #expect(await filler.run() == .finished)

        let pacing = PlaceFiller.Pacing()
        let pauses = await sleeps.all.filter { $0 != pacing.requestGap }
        #expect(pauses == [pacing.firstPause, pacing.firstPause * 2])
        #expect(await lookup.asked == [Self.cityHall, Self.yeouido, Self.yeouido, Self.yeouido])
        #expect(try await photo("photo-02").placeDetail == "태평로1가 · 서울")
        #expect(try await photo("photo-03").placeDetail == "여의도동 · 서울")
    }

    @Test("네트워크가 끊기면 쓰지 않고 멈추고, 다시 열었을 때 남은 사진부터 이어서 채워야 한다")
    func resumesAfterOffline() async throws {
        let online = online
        let first = lookup
        // photo-02가 가장 최근 사진이라 먼저 묻고 저장한다. 다음 자리를 물을 때 네트워크가 끊긴다.
        await first.whenAsked(Self.yeouido) { online.isOn = false }
        #expect(await filler(first, batchSize: 1).run() == .offline)
        #expect(try await photo("photo-02").placeDetail == "태평로1가 · 서울")
        #expect(try await photo("photo-03").placeDetail == nil)

        #expect(await filler(lookup).run() == .offline)

        online.isOn = true
        let second = lookup
        #expect(await filler(second).run() == .finished)
        #expect(await second.asked == [Self.yeouido])
        #expect(try await photo("photo-03").placeDetail == "여의도동 · 서울")
    }

    @Test("주소가 없다고 답한 자리는, 앱을 다시 열어도 다시 묻지 않아야 한다")
    func remembersMisses() async throws {
        let first = FakeLookup([Self.cityHall: [.address(nil)], Self.yeouido: [.address(Self.yeouidoAddress)]])
        #expect(await filler(first).run() == .finished)
        #expect(try await photo("photo-02").placeDetail == nil)

        let second = lookup
        #expect(await filler(second).run() == .finished)
        #expect(await second.asked.isEmpty)
        #expect(try await photo("photo-02").placeName == nil)
    }

    @Test("자리를 기억할 때, 위치가 바뀐 사진은 다시 묻는 대상이어야 한다")
    func missesFollowLocation() async throws {
        let photo = try await photo("photo-02")
        let moved = Coordinate(lat: 33.463, lng: 126.309)
        misses.insert(photo.id, at: moved)
        #expect(PlaceFiller.targets(in: [photo], misses: misses).map(\.id) == ["photo-02"])
        misses.insert(photo.id, at: try #require(photo.location))
        #expect(PlaceFiller.targets(in: [photo], misses: misses).isEmpty)
    }

    @Test("네트워크가 아닌 이유로 묻지 못했을 때, 그 사진만 이번에 건너뛰고 기억하지 않아야 한다")
    func skipsFailedLookup() async throws {
        let first = FakeLookup([Self.cityHall: [.failed], Self.yeouido: [.address(Self.yeouidoAddress)]])
        #expect(await filler(first).run() == .finished)
        #expect(try await photo("photo-02").placeDetail == nil)
        #expect(try await photo("photo-03").placeDetail == "여의도동 · 서울")
        let pacing = PlaceFiller.Pacing()
        #expect(await sleeps.all.allSatisfy { $0 == pacing.requestGap })

        let second = lookup
        #expect(await filler(second).run() == .finished)
        #expect(await second.asked == [Self.cityHall])
        #expect(try await photo("photo-02").placeDetail == "태평로1가 · 서울")
    }

    @Test("한 자리만 계속 거절당할 때, 상한을 넘으면 그 사진을 건너뛰고 다음 사진으로 가야 한다")
    func capsRefusalsPerPhoto() async throws {
        let lookup = FakeLookup([Self.cityHall: [.address(Self.cityHallAddress)], Self.yeouido: [.unavailable]])
        #expect(await filler(lookup, maxRefusals: 2).run() == .finished)
        // photo-03과 photo-09가 같은 자리라 사진마다 두 번씩 묻고 넘어간다.
        #expect(await lookup.asked == [Self.cityHall] + Array(repeating: Self.yeouido, count: 4))
        #expect(try await photo("photo-02").placeDetail == "태평로1가 · 서울")
        #expect(try await photo("photo-03").placeDetail == nil)
    }

    @Test("주소가 없다고 기억한 사진이 없어지면, 다음에 돌 때 그 기록을 지워야 한다")
    func forgetsMissesOfGonePhotos() async throws {
        misses.insert("photo-gone", at: Coordinate(lat: 33.0, lng: 126.0))
        let filler = filler(FakeLookup([Self.cityHall: [.address(nil)], Self.yeouido: [.address(Self.yeouidoAddress)]]))
        #expect(await filler.run() == .finished)
        #expect(misses.photoIds == ["photo-02"])
    }

    @Test("네트워크가 아닌 이유로 연달아 묻지 못할 때, 상한에 닿으면 남은 사진을 묻지 않고 이번 실행을 끝내야 한다")
    func stopsAfterFailuresInRow() async throws {
        let lookup = FakeLookup([Self.cityHall: [.failed], Self.yeouido: [.failed]])
        #expect(await filler(lookup, maxFailures: 2).run() == .finished)
        // photo-09는 photo-03과 같은 자리라 상한이 없으면 한 번 더 묻는다.
        #expect(await lookup.asked == [Self.cityHall, Self.yeouido])
    }

    @Test("주소 없음 기록을 남길 때, 좌표 대신 이 기기의 키로 만든 값만 남고 옛 기록은 지워져야 한다")
    func missesKeepOnlyKeyedDigest() throws {
        let suite = "PlaceLookupMissesTests-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.set(["photo-02": "37.566,126.978"], forKey: "placeLookupMisses")
        let spot = PlaceLookupMisses.Spot(Coordinate(lat: 37.5663, lng: 126.9779))
        let mine = PlaceLookupMisses(suiteName: suite, key: "placeLookupMisses.v2")
        let other = PlaceLookupMisses(suiteName: suite, key: "other")
        #expect(mine.digest(of: spot) != other.digest(of: spot))

        mine.removeLegacy()
        mine.insert("photo-02", at: Coordinate(lat: 37.5663, lng: 126.9779))
        #expect(defaults.object(forKey: "placeLookupMisses") == nil)
        let stored = try #require(defaults.dictionary(forKey: "placeLookupMisses.v2") as? [String: String])
        #expect(stored == ["photo-02": mine.digest(of: spot)])
        // 값은 기기마다 무작위인 16진 문자열이라 "37" 같은 짧은 숫자는 우연히 들어간다.
        // 좌표가 그대로 남았는지는 점이 있는 좌표 글자("37.566")와 16진 문자열 여부로 본다.
        let value = try #require(stored["photo-02"])
        #expect(!value.contains(spot.key))
        #expect(!value.contains("37.566") && !value.contains("126.978"))
        #expect(value.count == 32 && value.allSatisfy(\.isHexDigit))
        #expect(mine.contains("photo-02", at: Coordinate(lat: 37.5663, lng: 126.9779)))
    }
}
