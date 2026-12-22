import Foundation
import MapKit
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

private extension SearchLibrary {
    init(_ library: MockLibrary) {
        self.init(
            folders: library.folders, photos: library.photos.filter { $0.deletedAt == nil }, tags: library.tags,
            photoTags: library.photoTags, memos: library.memos, dismissed: library.dismissedSuggestions,
            inboxId: "folder-inbox"
        )
    }

    func find(_ text: String, in scopeId: Folder.ID? = nil, off: Set<SearchMeaning.ID> = []) -> SearchResult {
        result(for: SearchQuery(text: text, offMeanings: off, scopeId: scopeId))
    }

    func suggestedNames(for text: String) -> [String] { suggestions(for: words(in: text)).map(\.name) }
}

private extension SearchResult {
    var photoIds: Set<Photo.ID> { Set(sections.flatMap(\.cells).map(\.id)) }
    var titles: [String] { meanings.map(\.title) }
}

private extension MemoExcerpt {
    var text: String { runs.map(\.text).joined() }
    var matches: [String] { runs.filter(\.isMatch).map(\.text) }
}

private func memo(_ body: String, on target: AttachmentOwner, id: Memo.ID = "memo-new") -> Memo {
    let (kind, targetId): (Memo.TargetKind, String) = switch target {
    case .photo(let id): (.photo, id)
    case .day(let day): (.day, day)
    }
    return Memo(id: id, targetKind: kind, targetId: targetId, body: body, updatedAt: .now)
}

/// 검색어를 칩으로 바꾸고 사진과 메모를 찾는 규칙.
struct SearchLibraryTests {
    private var library: MockLibrary

    init() throws { library = try .load() }

    /// 태그를 더하고 사진에 붙인다.
    private mutating func add(_ name: String, _ kind: Chaenpics.Tag.Kind, id: Chaenpics.Tag.ID, to photoIds: [Photo.ID]) {
        library.tags.append(Chaenpics.Tag(id: id, kind: kind, name: name, status: .fixed))
        library.photoTags += photoIds.map { PhotoTag(photoId: $0, tagId: id) }
    }

    @Test("장소와 반려동물을 같이 썼을 때, 칩이 둘이고 둘 다 맞는 사진만 나와야 한다")
    func placeAndPet() {
        let result = SearchLibrary(library).find("애월 콩이")
        #expect(result.titles == ["장소 · 애월", "반려동물 · 콩이"])
        #expect(result.photoIds == ["photo-32", "photo-34", "photo-35", "photo-40"])
        #expect(result.memos.map(\.entry.photo?.id) == ["photo-40"])
        #expect(SearchLibrary(library).find("  콩이   애월 ").photoIds == result.photoIds)
    }

    @Test("한글의 저장 방식과 대소문자가 달라도, 같은 이름과 메모로 찾아야 한다")
    func normalization() {
        let search = SearchLibrary(library)
        let decomposed = "애월 콩이".decomposedStringWithCanonicalMapping
        #expect(Array(decomposed.unicodeScalars) != Array("애월 콩이".unicodeScalars))
        #expect(search.find(decomposed).photoIds == search.find("애월 콩이").photoIds)
        #expect(search.find("딸기".decomposedStringWithCanonicalMapping).memos.count == 1)

        let films = search.find("PORTRA")
        #expect(films.titles == ["필름 · Portra 400"])
        #expect(!films.photoIds.isEmpty && films.photoIds == search.find("portra 400").photoIds)
    }

    @Test("강조할 자리는, 자모가 풀렸거나 소문자의 길이가 다른 글자가 섞여도 원래 글과 맞아야 한다")
    func highlight() {
        let body = "İ☕️👨‍👩‍👧 " + "콩이와 Cafe".decomposedStringWithCanonicalMapping + "\nCAFÉ 콩이"
        let excerpt = MemoExcerpt(body: body, keys: ["콩이", "cafe"])
        #expect(excerpt.matches == ["콩이", "Cafe", "콩이"])
        #expect(excerpt.text == body.replacingOccurrences(of: "\n", with: " "))
        // 원래 글의 유니코드까지 그대로다.
        #expect(Array(excerpt.matches[0].unicodeScalars) == Array("콩이".decomposedStringWithCanonicalMapping.unicodeScalars))

        let long = MemoExcerpt(body: String(repeating: "가", count: 200) + "콩이", keys: ["콩이"])
        #expect(long.matches == ["콩이"])
        #expect(long.text.hasPrefix("…") && long.text.count == 15)
    }

    @Test("번호로 나뉜 같은 이름과 더 긴 이름의 사람이 있을 때, 서로 섞이지 않고 비슷한 이름으로만 권해야 한다")
    mutating func numberedNames() {
        add("이나무", .person, id: "a", to: ["photo-1"])
        add("이나무(2)", .person, id: "b", to: ["photo-2"])
        add("이나무 회사", .topic, id: "c", to: ["photo-3"])
        let ids = library.photos.filter { $0.deletedAt == nil }.prefix(3).map(\.id)
        library.photoTags = zip(ids, ["a", "b", "c"]).map { PhotoTag(photoId: $0, tagId: $1) }
        let search = SearchLibrary(library)

        #expect(search.find("이나무").photoIds == [ids[0]])
        #expect(search.find("이나무(2)").photoIds == [ids[1]])
        #expect(search.find("이나무 회사").photoIds == [ids[2]])
        #expect(search.suggestedNames(for: "이나무") == ["이나무(2)", "이나무 회사"])
    }

    @Test("칩으로 거른 결과를 지도로 볼 때, 핀과 지도 아래 그리드가 그 결과의 위치 있는 사진과 같아야 한다")
    mutating func mapUsesSameResult() {
        add("애월", .topic, id: "tag-aewol", to: ["photo-1", "photo-55"])
        let search = SearchLibrary(library)
        let tag = SearchMeaning.ID(keys: ["애월"], kinds: [.tag])
        let results = [search.find("제주"), search.find("애월"), search.find("애월", off: [tag]), search.find("애월 콩이")]
        #expect(results[2].photoCount < results[1].photoCount)

        for result in results {
            #expect(Set(result.photos.map(\.id)) == result.photoIds)
            let located = Set(result.photos.filter { $0.location != nil }.map(\.id))
            let pins = PhotoPins(photos: result.photos, in: .world, cellSize: MKMapSize.world.width / 50)
            #expect(pins.photoIds == located)
            #expect(pins.unlocatedCount == result.photoCount - located.count)
            #expect(Set(result.sections(onlyIn: pins.photoIds).flatMap(\.cells).map(\.id)) == located)
        }
        // "애월 콩이"의 필름 사진은 바꾼 위치로 지도에 오른다.
        #expect(PhotoPins(photos: results[3].photos, in: .world, cellSize: 1).photoIds.contains("photo-40"))
    }

    @Test("지도로 보다가 검색어를 바꿨을 때, 다시 묶기 전의 옛 핀으로 장 수를 세지 않고 장 수가 늘 그리드와 같아야 한다")
    mutating func mapGridIgnoresPinsOfOtherQuery() {
        add("서류", .topic, id: "tag-papers", to: ["photo-05", "photo-07", "photo-31"])
        let search = SearchLibrary(library)
        typealias Version = SearchScreen.MapVersion
        func pinned(_ text: String, editCount: Int = 0) -> ShownPins<Version> {
            let photos = search.find(text).photos
            return ShownPins(
                version: Version(query: SearchQuery(text: text), editCount: editCount),
                pins: PhotoPins(photos: photos, in: .world, cellSize: MKMapSize.world.width / 50)
            )
        }
        func grid(_ text: String, shown: ShownPins<Version>?, editCount: Int = 0) -> SearchMapGrid {
            SearchMapGrid(
                result: search.find(text), shown: shown, version: Version(query: SearchQuery(text: text), editCount: editCount)
            )
        }

        // 위치 있는 사진이 없는 결과로 바뀌면 지도가 사라져 다시 묶지 않는다. 옛 핀이 남으면 안 된다.
        let unlocated = grid("서류", shown: pinned("애월"))
        #expect(!unlocated.hasLocatedPhotos)
        #expect(unlocated.photoCount == 0 && unlocated.sections.isEmpty)
        #expect(unlocated.unlocatedCount == 3)

        // 칩을 좁히면 다시 묶을 때까지 비워 둔다. 옛 핀 수에는 새 결과에 없는 사진도 들어 있다.
        let narrowed = grid("애월 콩이", shown: pinned("애월"))
        #expect(narrowed.photoCount == 0 && narrowed.sections.isEmpty)

        // 같은 검색어에서 사진만 고쳤으면 옛 핀을 쓴다. 비우면 고르던 사진이 풀린다.
        let edited = grid("애월 콩이", shown: pinned("애월 콩이"), editCount: 1)
        #expect(edited.photoCount == 4)
        for value in [unlocated, narrowed, edited] {
            #expect(value.photoCount == value.sections.flatMap(\.cells).count)
        }
        #expect(grid("애월 콩이", shown: nil).unlocatedCount == 0)
    }

    @Test("한 낱말이 여러 뜻일 때, 어느 쪽이든 맞으면 나오고 칩을 끄면 그 뜻만 빠져야 한다")
    mutating func severalMeanings() {
        add("애월", .topic, id: "tag-aewol", to: ["photo-1", "photo-55"])
        let search = SearchLibrary(library)
        let places = Set(library.photos.filter { $0.placeName == "애월" && $0.deletedAt == nil }.map(\.id))
        let both = search.find("애월")
        #expect(both.titles == ["장소 · 애월", "태그 · 애월"])
        #expect(both.photoIds.isSuperset(of: places) && both.photoIds.contains("photo-55"))

        let place = SearchMeaning.ID(keys: ["애월"], kinds: [.place]), tag = SearchMeaning.ID(keys: ["애월"], kinds: [.tag])
        #expect(search.find("애월", off: [tag]).photoIds == places)
        // 모두 끈 낱말은 조건에서 빠진다.
        #expect(search.find("애월 콩이", off: [place, tag]).photoIds == search.find("콩이").photoIds)
        #expect(!search.find("애월", off: [place, tag]).hasFilters)
    }

    private func folder(_ name: String, id: Folder.ID, in parentId: Folder.ID? = nil) -> Folder {
        Folder(id: id, parentId: parentId, name: name, sortOrder: 9, coverPhotoId: nil, offlinePinned: false, updatedAt: .now)
    }

    private mutating func move(_ photoId: Photo.ID, to folderId: Folder.ID) throws {
        let index = try #require(library.photos.firstIndex { $0.id == photoId })
        library.photos[index].folderId = folderId
    }

    @Test("띄어 쓴 말이 통째로도, 나눠서도 이름일 때, 둘 다 찾고 칩으로 하나씩 끌 수 있어야 한다")
    mutating func wholeAndSplit() throws {
        let split = SearchLibrary(library).find("애월 콩이")
        library.folders.append(folder("애월 콩이", id: "folder-both"))
        #expect(SearchLibrary(library).find("애월 콩이").photoIds == split.photoIds)
        try move("photo-01", to: "folder-both")

        let search = SearchLibrary(library)
        let result = search.find("애월 콩이")
        #expect(result.titles == ["폴더 · 애월 콩이", "장소 · 애월 + 반려동물 · 콩이"])
        #expect(result.photoIds == split.photoIds.union(["photo-01"]))
        // 나눠 읽은 말도 메모에서 찾고 강조한다.
        #expect(result.memos.map(\.id) == split.memos.map(\.id))
        #expect(result.memos.first?.excerpt.matches == ["애월", "콩이"])
        #expect(search.suggestedNames(for: "애월 콩이") == [])

        let ids = result.meanings.map(\.id)
        try #require(ids.count == 2)
        #expect(search.find("애월 콩이", off: [ids[0]]).photoIds == split.photoIds)
        let whole = search.find("애월 콩이", off: [ids[1]])
        #expect(whole.photoIds == ["photo-01"])
        #expect(whole.memos.isEmpty)
        #expect(!search.find("애월 콩이", off: Set(ids)).hasFilters)
        // 다른 말과 함께 써도 같다.
        #expect(search.find("엄마 애월 콩이").photoIds == search.find("엄마 콩이 애월").photoIds)
    }

    @Test("나눠 읽은 뜻으로 하루 메모를 찾을 때, 메모에 없는 말은 그날 사진이 채워야 한다")
    mutating func splitDayMemo() {
        library.folders.append(folder("애월 콩이", id: "folder-both"))
        library.memos = [memo("콩이가 신났다", on: .day("2026-10-02"))]
        #expect(SearchLibrary(library).find("애월 콩이").memos.map(\.keys) == [["콩이"]])
        library.memos = [memo("콩이가 신났다", on: .day("2026-12-18"))]
        #expect(SearchLibrary(library).find("애월 콩이").memos.isEmpty)
    }

    @Test("나눈 말 중에 이름이 아닌 말이 있거나 함께 맞는 사진이 있을 수 없을 때, 통째로만 봐야 한다")
    mutating func wholeOnly() {
        add("콩이 생일날", .occasion, id: "tag-party", to: ["photo-01"])
        library.folders.append(folder("2026.10 부산", id: "folder-busan"))
        library.folders.append(folder("2025.05 제주", id: "folder-old-jeju"))
        library.folders.append(folder("애월 파리", id: "folder-places"))
        let search = SearchLibrary(library)
        #expect(search.find("콩이 생일날").titles == ["태그 · 콩이 생일날"])
        #expect(search.find("콩이 생일날").photoIds == ["photo-01"])
        #expect(search.find("2026.10 제주").titles == ["폴더 · 2026.10 제주"])
        #expect(search.find("애월 파리").titles == ["폴더 · 애월 파리"])
        #expect(search.find("portra 400").titles == ["필름 · Portra 400"])
    }

    @Test("통째로도 나눠서도 결과가 없을 때, 나눈 말을 하나씩 뺀 것도 바꿔볼 것으로 알려야 한다")
    mutating func splitRelaxations() {
        library.folders.append(folder("파리 콩이", id: "folder-empty"))
        let search = SearchLibrary(library)
        #expect(search.find("파리 콩이").relaxations.map(\.title) == [
            "‘파리’ 빼고 찾기 · \(search.find("콩이").photoCount.photoCountText)",
            "‘콩이’ 빼고 찾기 · \(search.find("파리").photoCount.photoCountText)",
        ])
    }

    @Test("이름이 똑같은 폴더가 있어도, 그 말이 들어간 폴더까지 함께 찾아야 한다")
    mutating func exactAndPartial() throws {
        let photoIds = SearchLibrary(library).find("제주").photoIds
        library.folders.append(folder("제주", id: "folder-plain"))
        #expect(SearchLibrary(library).find("제주").photoIds == photoIds)
        #expect(SearchLibrary(library).find("제주").titles == ["폴더 · 제주 2곳"])

        let film = try #require(library.photos.first { $0.filmStock == "Portra 400" })
        library.photos.append(try film.changing(id: "photo-portra", ["filmStock": "Portra"]))
        let films = SearchLibrary(library).find("portra")
        #expect(films.titles == ["필름 · portra 2종"])
        #expect(films.photoIds.isSuperset(of: [film.id, "photo-portra"]))
    }

    @Test("괄호 번호 앞을 띄어 썼을 때도, 그 번호의 이름만 찾아야 한다")
    mutating func spacedNumber() {
        add("이나무", .person, id: "a", to: ["photo-01"])
        add("이나무(2)", .person, id: "b", to: ["photo-02"])
        library.folders.append(folder("부산 (2)", id: "folder-busan"))
        let search = SearchLibrary(library)
        #expect(search.find("이나무 (2)").titles == ["사람 · 이나무(2)"])
        #expect(search.find("이나무 (2)").photoIds == ["photo-02"])
        #expect(search.suggestedNames(for: "이나무 (2)") == ["이나무"])
        #expect(search.find("부산(2)").titles == ["폴더 · 부산 (2)"])
        #expect(search.find("부산").titles == ["폴더 · 부산 (2)"])
    }

    @Test("폴더 이름으로 찾거나 폴더 안에서 찾을 때, 하위 폴더까지 나오고 다른 폴더의 사진은 없어야 한다")
    mutating func folders() {
        let search = SearchLibrary(library)
        let jeju: Set = ["folder-jeju", "folder-jeju-day1", "folder-jeju-day2"]
        let photos = Set(library.photos.filter { jeju.contains($0.folderId) && $0.deletedAt == nil }.map(\.id))
        #expect(search.find("제주").titles == ["폴더 · 2026.10 제주"])
        #expect(search.find("제주").photoIds == photos)
        #expect(search.find("여행 콩이").photoIds.isSuperset(of: search.find("제주 콩이").photoIds))

        let scoped = search.find("콩이", in: "folder-jeju")
        #expect(scoped.photoIds == search.find("콩이").photoIds.intersection(photos))
        #expect(!scoped.photoIds.isEmpty && scoped.photoCount < search.find("콩이").photoCount)

        // 이름이 같은 다른 여행의 폴더는 범위에 섞이지 않는다.
        library.folders.append(folder("1일차", id: "folder-other"))
        #expect(SearchLibrary(library).find("1일차").titles == ["폴더 · 1일차 2곳"])
    }

    @Test("휴지통에 있는 사진은, 사진으로도 메모로도 권하는 이름으로도 나오지 않아야 한다")
    mutating func trashed() throws {
        let kongi = SearchLibrary(library).find("콩이").photoIds
        var search = SearchLibrary(library)
        search.apply([.trashed(kongi)])
        #expect(search.find("콩이").isEmpty)
        #expect(search.suggestedNames(for: "콩") == [])

        search.apply([.restored(library.photos.filter { $0.id == "photo-40" })])
        #expect(search.find("콩이").photoIds == ["photo-40"])
        #expect(search.find("콩이").memos.count == 1)
    }

    @Test("숨긴 사람은, 권하지 않지만 이름을 다 쓰면 숨김 표시와 함께 사진이 나와야 한다")
    mutating func hiddenPerson() {
        #expect(SearchLibrary(library).suggestedNames(for: "지").contains("지민"))
        library.dismissedSuggestions.append(.init(kind: .hiddenPerson, targetId: "tag-jimin", dismissedAt: .now))
        let search = SearchLibrary(library)
        #expect(!search.suggestedNames(for: "지").contains("지민"))
        #expect(search.find("지민").titles == ["사람 · 지민 · 숨김"])
        #expect(search.find("지민").photoCount == 2)
    }

    @Test("사진 메모와 하루 메모에서 찾을 때, 메모에 없는 낱말은 사진 한 장이 모두 채워야 한다")
    mutating func memos() throws {
        library.memos = [memo("콩이가 신났다", on: .day("2026-10-02"))]
        let search = SearchLibrary(library)
        let hits = search.find("애월 콩이").memos
        #expect(hits.map(\.entry.caption) == ["그날 메모 · 2026.10.02"])
        #expect(hits.first?.keys == ["콩이"])
        // 그날 파리 사진은 없다.
        #expect(search.find("파리 콩이").memos.isEmpty)
        #expect(search.find("콩이", in: "folder-jeju").memos.count == 1)
        #expect(search.find("콩이", in: "folder-keep").memos.isEmpty)

        // 이름이 아닌 말은 메모에서만 찾고, 사진은 그 메모가 달린 것만 나온다.
        library.memos = [memo("신났다", on: .photo("photo-32"))]
        let words = SearchLibrary(library).find("신났다 콩이")
        #expect(words.photoIds == ["photo-32"])
        #expect(words.memos.map(\.entry.day) == [nil])
    }

    @Test("결과가 없을 때, 하나만 바꿔서 찾을 수 있는 것을 장 수와 함께 알려야 한다")
    func relaxations() throws {
        let search = SearchLibrary(library)
        let result = search.find("파리 콩이")
        #expect(result.isEmpty)
        #expect(result.relaxations.map(\.title) == [
            "‘파리’ 빼고 찾기 · \(search.find("콩이").photoCount.photoCountText)",
            "‘콩이’ 빼고 찾기 · \(search.find("파리").photoCount.photoCountText)",
        ])
        #expect(result.relaxations.map(\.change) == [.drop("파리", text: "콩이"), .drop("콩이", text: "파리")])

        let scoped = search.find("파리", in: "folder-jeju")
        #expect(scoped.relaxations.map(\.change) == [.leaveFolder])
        #expect(search.find("없는말").relaxations.isEmpty)
        // 바꿔볼 것은 결과가 있으면 보이지 않는다.
        #expect(search.find("콩이").relaxations.isEmpty)
        #expect(search.suggestedNames(for: "콩이랑") == ["콩이"])
    }

    @Test("찍은 곳의 시차가 다른 사진이 섞였을 때, 머리글은 날짜별 보기와 같아야 한다")
    func localDays() throws {
        let paris = try #require(library.photos.first { $0.placeName == "파리" && $0.deletedAt == nil })
        // UTC로는 하루 전이고 파리에서는 이미 다음 날이다.
        let midnight = try Date("2026-05-01T22:30:00Z", strategy: .iso8601)
        var search = SearchLibrary(library)
        search.apply([.photo(paris.id, PhotoEdits(takenAtOverride: .set(midnight)))])
        let section = search.find("파리").sections.first { $0.cells.contains { $0.id == paris.id } }
        #expect(paris.tzOffset == 120)
        #expect(section?.header?.day == "2026.05.02 토")
    }

    @Test("다른 화면에서 바꾼 태그, 이름, 폴더, 메모는, 다시 읽지 않아도 결과에 들어가야 한다")
    func savedEdits() {
        var search = SearchLibrary(library)
        search.apply([
            .tags("photo-32", ["tag-kongi": false]),
            .photo("photo-34", PhotoEdits(folderId: "folder-keep")),
            .memos(.photo("photo-40"), []),
        ])
        #expect(search.find("애월 콩이").photoIds == ["photo-34", "photo-35", "photo-40"])
        #expect(search.find("애월 콩이").memos.isEmpty)
        #expect(!search.find("콩이", in: "folder-jeju").photoIds.contains("photo-34"))

        search.apply([.newTag(Chaenpics.Tag(id: "tag-kongi", kind: .pet, name: "보리", status: .fixed))])
        #expect(search.find("콩이").meanings.isEmpty)
        #expect(search.find("애월 보리").photoCount == 3)
    }
}

/// 검색 화면이 상태에 따라 무엇을 보여주는지. 입력과 키보드는 `FolderUITests`에서 본다.
@MainActor
struct SearchScreenTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    private func screen(
        _ text: String, in folderId: Folder.ID? = nil, repository: any PhotoRepository, editor: PhotoEditor? = nil,
        open: @escaping (FolderRoute) -> Void = { _ in }
    ) throws -> HostedScreen {
        try HostedScreen(SearchScreen(
            scope: library.folders.first { $0.id == folderId }, text: text, repository: repository,
            editor: editor ?? PhotoEditor(repository: repository), open: open
        ))
    }

    @Test("칩을 끄고 조건을 바꿀 때, 저장소를 다시 읽지 않고 결과가 바뀌어야 한다", .timeLimit(.minutes(1)))
    func chipsWithoutReading() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let screen = try screen("파리 콩이", repository: repository)
        try await screen.find("맞는 사진과 메모가 없어요")
        let reads = await repository.photoReads.count
        try await screen.tap("장소 · 파리")
        try await screen.find("사진 14장")
        #expect(screen.element("장소 · 파리")?.isSelected == false)
        try await screen.tap("장소 · 파리")
        try await screen.tap("‘파리’ 빼고 찾기 · 14장")
        try await screen.find("사진 14장")
        #expect(!screen.exists("장소 · 파리"))
        #expect(await repository.photoReads.count == reads)
    }

    @Test("읽지 못했을 때, 결과가 없다고 하지 않고 다시 시도하게 해야 한다", .timeLimit(.minutes(1)))
    func failure() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), step: { $0 == 1 ? .fail : .normal })
        let screen = try screen("애월 콩이", repository: repository)
        try await screen.find("사진을 불러오지 못해서 찾을 수 없어요")
        #expect(!screen.exists("맞는 사진과 메모가 없어요"))
        try await screen.tap("다시 시도")
        try await screen.find("사진 4장")
    }

    @Test("폴더 안에서 찾을 때, 범위를 풀면 모든 폴더에서 찾아야 한다", .timeLimit(.minutes(1)))
    func scope() async throws {
        let screen = try screen("파리", in: "folder-jeju", repository: MockPhotoRepository(library: library))
        try await screen.find("이 폴더와 하위 폴더에는 맞는 사진과 메모가 없어요")
        #expect(screen.element("2026.10 제주 안에서만 찾기")?.isSelected == true)
        let count = SearchLibrary(library).find("파리").photoCount.photoCountText
        try await screen.tap("모든 폴더에서 찾기 · \(count)")
        try await screen.find("사진 \(count)")
        #expect(screen.element("2026.10 제주 안에서만 찾기")?.isSelected == false)
    }

    @Test("사진을 고른 뒤 다른 곳에서 그 사진이 결과에서 빠졌을 때, 고른 것에서도 빠지고 결과가 없어지면 고르기가 끝나야 한다", .timeLimit(.minutes(1)))
    func selectionFollowsResult() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try screen("애월 콩이", repository: repository, editor: editor)
        try await screen.tap("선택")
        // 메모 카드에도 날짜가 있지만 고르는 동안에는 꺼져 있다.
        for cell in screen.elements where cell.isEnabled && cell.accessibilityLabel?.contains(", 2026.10.") == true {
            #expect(cell.accessibilityActivate())
        }
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix("4장 선택") == true } }
        editor.record([.tags("photo-32", ["tag-kongi": false])])
        try await screen.find("사진 3장")
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix("3장 선택") == true } }

        // 결과가 모두 없어지면 고르기도 끝난다.
        try await screen.tap("장소 · 애월")
        try await screen.tap("반려동물 · 콩이")
        try await screen.find("꺼 둔 칩을 누르면 다시 찾아요")
        try await waitUntil { !screen.exists("고른 사진 삭제") }
    }

    @Test("사진을 고른 뒤 하루 메모만 남았을 때, 고르기가 끝나고 메모를 열 수 있어야 한다", .timeLimit(.minutes(1)))
    func selectionEndsWithDayMemo() async throws {
        var library = library
        library.memos = [memo("파리에서 만난 콩이 닮은 개", on: .day("2026-10-02"))]
        let screen = try screen("파리 콩이", repository: MockPhotoRepository(library: library))
        try await screen.tap("반려동물 · 콩이")
        try await screen.tap("선택")
        try await screen.find("고른 사진 삭제")
        try await screen.tap("반려동물 · 콩이")
        try await screen.find("메모에만 있고, 모두 맞는 사진은 없어요")
        try await waitUntil { !screen.exists("고른 사진 삭제") }
        let card = try #require(screen.elements.first { $0.accessibilityLabel?.contains("그날 메모") == true })
        #expect(card.isEnabled)
    }

    @Test("메모를 눌렀을 때, 사진 메모는 사진을 열고 하루 메모는 그날을 열어야 한다", .timeLimit(.minutes(1)))
    func memoRoutes() async throws {
        var routes: [FolderRoute] = []
        let repository = MockPhotoRepository(library: library)
        for (text, part) in [("콩이가", "애월 카페"), ("바람이", "그날 메모")] {
            let screen = try screen(text, repository: repository) { routes.append($0) }
            try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.contains(part) == true } }
            let card = try #require(screen.elements.first { $0.accessibilityLabel?.contains(part) == true })
            #expect(card.accessibilityActivate())
        }
        let day = try #require(DayText.date(of: "2026-10-02"))
        #expect(routes == [.photo("photo-40", in: ["photo-40"], from: "검색"), .day(day)])
    }
}
