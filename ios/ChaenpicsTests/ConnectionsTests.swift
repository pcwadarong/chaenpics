import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

private typealias Tag = Chaenpics.Tag

private let kongi: Tag.ID = "tag-kongi"
private let mom: Tag.ID = "tag-mom"

extension MockLibrary {
    /// 엄마가 나온 사진에 사람 넷과 태그 셋을 더 붙이고, 엄마가 나온 여행 셋을 더 만든다.
    /// 이웃 후보가 열둘(사람과 반려동물 여섯, 태그 여섯)이고, 엄마의 여행은 넷이다.
    static func crowded() throws -> MockLibrary {
        var library = try MockLibrary.load()
        let base = try #require(library.photos.first { $0.id == "photo-28" })
        let friends = ["지수", "민호", "하린", "서준"].enumerated().map { index, name in
            Tag(id: "tag-friend-\(index)", kind: .person, name: name, status: .fixed)
        }
        let topics = ["산", "강", "눈"].enumerated().map { index, name in
            Tag(id: "tag-topic-\(index)", kind: .topic, name: name, status: .fixed)
        }
        library.tags += friends + topics
        // 사람은 한 장씩, 태그는 다섯 장씩이다. 태그가 많이 나와도 사람이 먼저여야 한다.
        let momPhotos = ["photo-28", "photo-30", "photo-34", "photo-36", "photo-39"]
        library.photoTags += friends.map { PhotoTag(photoId: "photo-28", tagId: $0.id) }
        library.photoTags += topics.flatMap { tag in momPhotos.map { PhotoTag(photoId: $0, tagId: tag.id) } }

        let travel = "folder-travel"
        let trips: [(folder: Folder, photoCount: Int, day: String)] = [
            (Self.folder("trip-busan", in: travel, name: "2025.08 부산"), 1, "2025-08-02"),
            (Self.folder("trip-busan-day1", in: "trip-busan", name: "1일차"), 2, "2025-08-01"),
            (Self.folder("trip-tokyo", in: travel, name: "2026.03 도쿄"), 1, "2026-03-10"),
            (Self.folder("trip-gangneung", in: travel, name: "2024.05 강릉"), 3, "2024-05-05"),
            // 엄마가 나오지 않는 여행은 엄마의 여행에 없어야 한다.
            (Self.folder("trip-alone", in: travel, name: "2026.11 혼자"), 0, "2026-11-01"),
        ]
        library.folders += trips.map(\.folder)
        for (folder, count, day) in trips {
            for index in 0..<count {
                let id = "\(folder.id)-photo-\(index)"
                library.photos.append(try base.copy(id: id, folderId: folder.id, day: day))
                library.photoTags.append(PhotoTag(photoId: id, tagId: mom))
            }
        }
        library.photos.append(try base.copy(id: "trip-alone-photo", folderId: "trip-alone", day: "2026-11-01"))
        return library
    }

    private static func folder(_ id: Folder.ID, in parentId: Folder.ID, name: String) -> Folder {
        Folder(id: id, parentId: parentId, name: name, sortOrder: 0, coverPhotoId: nil, offlinePinned: false, updatedAt: .now)
    }
}

private extension Photo {
    /// id와 폴더, 찍은 날만 바꾼 사본. 찍은 시각은 그날 정오(UTC)다.
    func copy(id: Photo.ID, folderId: Folder.ID, day: String) throws -> Photo {
        let encoder = JSONEncoder()
        var json = try #require(try JSONSerialization.jsonObject(with: encoder.encode(self)) as? [String: Any])
        json["id"] = id
        json["folderId"] = folderId
        json["sha256"] = String(repeating: "0", count: 64 - id.count) + id
        json["takenAtOverride"] = nil
        json["bundleId"] = nil
        json["tzOffset"] = 0
        let date = try #require(ISO8601DateFormatter().date(from: "\(day)T12:00:00Z"))
        json["takenAtOriginal"] = date.timeIntervalSinceReferenceDate
        return try JSONDecoder().decode(Photo.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

@MainActor
struct ConnectionsTests {
    private let library: MockLibrary
    private let repository: MockPhotoRepository
    private let editor: PhotoEditor
    private let model: PeopleModel

    init() throws {
        library = try .load()
        repository = MockPhotoRepository(library: library)
        editor = PhotoEditor(repository: repository)
        model = PeopleModel(repository: repository, editor: editor)
    }

    private func people() throws -> People { try #require(model.loader.value) }

    private func neighbors(of center: Tag.ID) throws -> [String] {
        try #require(people().connections(of: center)).neighbors.map(\.spokenSummary)
    }

    private func trips(of center: Tag.ID) throws -> [String] {
        try #require(people().connections(of: center)).trips.map { "\($0.name) \($0.photoCount)" }
    }

    @Test("목데이터에서 셌을 때, 이웃은 사람과 반려동물이 먼저이고 폴더와 필름은 없으며, 여행은 하위 폴더까지 한 여행으로 세야 한다")
    func countsMockData() async throws {
        await model.loader.load()
        let connections = try #require(try people().connections(of: kongi))
        #expect(connections.center.photoCount == 14)
        // 바다가 여덟 장으로 엄마보다 많아도 엄마가 먼저다. 수가 같으면 이름순이다.
        #expect(try neighbors(of: kongi) == ["엄마, 함께 3장", "바다, 함께 8장", "꽃, 함께 1장", "베스트컷, 함께 1장", "카페, 함께 1장"])
        #expect(try neighbors(of: mom) == ["콩이, 함께 3장", "바다, 함께 2장", "음식, 함께 1장", "카페, 함께 1장"])
        #expect(connections.neighbors.map(connections.lineWidth) == [1.75, 3, 1.25, 1.25, 1.25])
        // 제주에 바로 든 사진과 1일차, 2일차의 사진을 합친다. 간직과 받은 편지함은 여행이 아니다.
        #expect(try trips(of: kongi) == ["2026.10 제주 11"])
        #expect(try trips(of: "tag-jimin").isEmpty)
    }

    @Test("이웃 후보가 열을 넘을 때, 사람과 반려동물을 모두 놓고 남는 자리에 많이 나온 태그를 열 개까지 놓아야 한다")
    func fillsPeopleFirst() async throws {
        let repository = MockPhotoRepository(library: try .crowded())
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let neighbors = try #require(model.loader.value?.connections(of: mom)).neighbors
        #expect(neighbors.count == Connections.neighborLimit)
        #expect(neighbors.map(\.spokenSummary) == [
            "콩이, 함께 3장", "민호, 함께 1장", "서준, 함께 1장", "지수, 함께 1장", "하린, 함께 1장",
            "강, 함께 5장", "눈, 함께 5장", "산, 함께 5장", "바다, 함께 2장", "음식, 함께 1장",
        ])
    }

    @Test("여행이 여럿일 때, 여행 목록과 같은 여행을 같은 순서와 대표 사진으로 놓고 이 사람이 나온 여행만 남겨야 한다")
    func matchesTripList() async throws {
        let library = try MockLibrary.crowded()
        let repository = MockPhotoRepository(library: library)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let people = try #require(model.loader.value)
        let trips = try #require(people.connections(of: mom)).trips
        // 부산은 바로 든 한 장과 1일차의 두 장을 합친다. 혼자 간 여행에는 엄마가 없다.
        #expect(trips.map { "\($0.name) \($0.photoCount)" } == ["2026.10 제주 7", "2026.03 도쿄 1", "2025.08 부산 3", "2024.05 강릉 3"])

        let tripList = try FolderDetail(
            folderId: "folder-travel", folders: library.folders, photos: library.photos.filter { $0.deletedAt == nil },
            tags: library.tags, photoTags: library.photoTags, similarGroups: library.similarGroups,
            similarMembers: library.similarMembers, inboxId: "folder-inbox"
        ).trips.flatMap(\.trips).filter { trip in trips.contains { $0.id == trip.id } }
        #expect(trips.map(\.id) == tripList.map(\.id))
        #expect(trips.map(\.trip.card.coverPhotoIds) == tripList.map(\.card.coverPhotoIds))
    }

    @Test("무엇을 가운데 두고 어떤 이웃과 여행으로 좁혀도, 남은 사진은 저장된 값에서 조건을 모두 만족하는 전부여야 한다")
    func narrowsToAll() async throws {
        let library = try MockLibrary.crowded()
        let repository = MockPhotoRepository(library: library)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository))
        await model.loader.load()
        let people = try #require(model.loader.value)
        let photoTags = Set(library.photoTags)
        let photos = library.photos.filter { $0.deletedAt == nil }
        let parentOf = Dictionary(uniqueKeysWithValues: library.folders.map { ($0.id, $0.parentId) })
        func isIn(_ photo: Photo, _ trip: Folder.ID) -> Bool {
            var folder: Folder.ID? = photo.folderId
            while let current = folder {
                if current == trip { return true }
                folder = parentOf[current] ?? nil
            }
            return false
        }
        for center in library.tags.map(\.id) {
            let connections = try #require(people.connections(of: center))
            let centerPhotos = photos.filter { photoTags.contains(PhotoTag(photoId: $0.id, tagId: center)) }
            #expect(connections.center.photoCount == centerPhotos.count)
            for neighbor in [nil] + connections.neighbors {
                for trip in [nil] + connections.trips {
                    let expected = Set(centerPhotos.filter { photo in
                        (neighbor.map { photoTags.contains(PhotoTag(photoId: photo.id, tagId: $0.id)) } ?? true)
                            && (trip.map { isIn(photo, $0.id) } ?? true)
                    }.map(\.id))
                    let shown = people.photos(of: center, with: neighbor?.id, in: trip).map(\.id)
                    let label = "\(center) \(neighbor?.name ?? "-") \(trip?.name ?? "-")"
                    #expect(Set(shown) == expected && shown.count == expected.count, "\(label)")
                    if let neighbor, trip == nil { #expect(neighbor.photoCount == expected.count, "\(label)") }
                    if let trip, neighbor == nil { #expect(trip.photoCount == expected.count, "\(label)") }
                }
            }
        }
    }

    @Test("사진을 버리고, 옮기고, 태그를 뗐을 때, 다시 읽지 않아도 함께 나온 수와 여행의 수가 저장된 값과 같아야 한다")
    func followsEdits() async throws {
        await model.loader.load()
        // 콩이, 엄마, 바다가 모두 나온 1일차 사진.
        _ = try await repository.trashPhotos(["photo-34"], confirmedCount: nil, changeId: "c1")
        editor.record([.trashed(["photo-34"])])
        try await editor.save(PhotoEdits(folderId: "folder-keep"), for: "photo-32")
        editor.setTag("tag-sea", isOn: false, for: "photo-38")
        try await waitUntil { editor.unsavedTags.isEmpty }
        model.loader.applySavedEdits()

        #expect(try neighbors(of: kongi) == ["엄마, 함께 2장", "바다, 함께 6장", "꽃, 함께 1장", "베스트컷, 함께 1장", "카페, 함께 1장"])
        #expect(try trips(of: kongi) == ["2026.10 제주 9"])
        let shown = (try neighbors(of: kongi), try trips(of: kongi))
        await model.loader.load()
        #expect(try neighbors(of: kongi) == shown.0 && trips(of: kongi) == shown.1)
        #expect(try people().photos(of: kongi).allSatisfy { $0.id != "photo-34" })
    }

    @Test("이름을 바꾸고 합치고 되돌렸을 때, 이웃의 이름과 수도 따라가야 한다")
    func followsRenameAndMerge() async throws {
        await model.loader.load()
        let momTag = try #require(library.tags.first { $0.id == "tag-mom" })
        let jiminTag = try #require(library.tags.first { $0.id == "tag-jimin" })
        try await model.save(.person(momTag), as: .new("어머니"), confirmedCount: 7, changeId: "c1")
        #expect(try neighbors(of: kongi).contains("어머니, 함께 3장"))

        // 지민은 음식 사진 한 장에 나온다. 엄마의 음식 사진 한 장과 더해져야 한다.
        let food = "tag-food"
        try await model.save(.person(jiminTag), as: .existing("tag-mom"), confirmedCount: 2, changeId: "c2")
        #expect(try neighbors(of: food).contains("어머니, 함께 2장"))
        #expect(try people().connections(of: mom)?.center.photoCount == 9)
        #expect(try people().connections(of: "tag-jimin") == nil)

        try await model.undo(try #require(editor.personChanges.last))
        #expect(try neighbors(of: food).contains("어머니, 함께 1장") && neighbors(of: food).contains("지민, 함께 1장"))
    }

    @Test("숨긴 사람은 이웃에 나오지 않고, 그 사람을 가운데 두면 사진과 이웃은 그대로여야 한다")
    func omitsHidden() async throws {
        await model.loader.load()
        let before = try neighbors(of: mom)
        try await model.setHidden(true, person: "tag-mom")
        #expect(try neighbors(of: kongi) == ["바다, 함께 8장", "꽃, 함께 1장", "베스트컷, 함께 1장", "카페, 함께 1장"])
        #expect(try neighbors(of: mom) == before)
        try await model.setHidden(false, person: "tag-mom")
        #expect(try neighbors(of: kongi).contains("엄마, 함께 3장"))
    }

    @Test("사진이 없을 때, 이웃과 여행 없이 가운데만 있고 이유를 알려야 한다")
    func explainsEmpty() async throws {
        let pet = try await repository.createPet(name: "보리")
        await model.loader.load()
        let connections = try #require(try people().connections(of: pet.id))
        #expect(connections.center.photoCount == 0 && connections.neighbors.isEmpty && connections.trips.isEmpty)
        #expect(connections.hint == "아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요")
        #expect(try people().connections(of: "tag-gone") == nil)
    }
}

@MainActor
struct ConnectionsScreenTests {
    private let repository: MockPhotoRepository

    init() throws { repository = MockPhotoRepository(library: try .load()) }

    private var photoCount: (HostedScreen) -> Int {
        { $0.elements.count { $0.accessibilityLabel?.contains(", 2026.") == true && $0.accessibilityTraits.contains(.button) } }
    }

    @Test("이웃을 누르고 가운데로 옮겼을 때, 사진이 좁혀지고 다시 누르면 풀리며 새 가운데의 사진이 모두 보여야 한다", .timeLimit(.minutes(1)))
    func narrowsAndMoves() async throws {
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("엄마, 7장")
        try await screen.find("가운데 엄마, 7장")
        try await screen.find("점을 누르면 같이 나온 사진으로 좁혀져요")
        // 막대의 버튼은 크기를 시스템이 정한다.
        #expect(screen.barElement("인물") != nil && screen.barElement("이름 · 숨기기") != nil)
        for label in ["콩이, 함께 3장", "카페, 함께 1장"] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
        try await waitUntil { photoCount(screen) == 7 }

        try await screen.tap("콩이, 함께 3장")
        try await screen.find("엄마 + 콩이")
        try await waitUntil { photoCount(screen) == 3 }
        #expect(screen.element("콩이, 함께 3장")?.isSelected == true)
        try await screen.tap("콩이, 함께 3장")
        try await waitUntil { photoCount(screen) == 7 }

        try await screen.tap("콩이, 함께 3장")
        try await screen.tap("콩이 가운데로 옮기기")
        try await screen.find("가운데 콩이, 14장")
        #expect(screen.exists("엄마, 함께 3장") && !screen.exists("가운데 엄마, 7장"))
        #expect(screen.elements.allSatisfy { !$0.isSelected })

        // VoiceOver는 길게 누르는 대신 동작 목록에서 고른다.
        let action = try #require(try await screen.find("바다, 함께 8장").accessibilityCustomActions?.first)
        #expect(action.name == "가운데로 옮기기")
        #expect(action.actionHandler?(action) == true)
        try await screen.find("가운데 바다, 15장")
        // 바다는 사람이 아니라 이름을 바꾸거나 숨기지 않는다. 막대의 버튼은 한 박자 늦게 바뀐다.
        try await waitUntil { !screen.exists("이름 · 숨기기") }
    }

    @Test("사진이 없는 반려동물을 열었을 때, 이유를 알리고 이름은 바꿀 수 있어야 한다", .timeLimit(.minutes(1)))
    func showsEmpty() async throws {
        _ = try await repository.createPet(name: "보리")
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("보리, 0장")
        try await screen.find("가운데 보리, 0장")
        try await screen.find("아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요")
        #expect(screen.exists("이름 · 숨기기") && photoCount(screen) == 0)
    }

    @Test("폴더 탭의 사진 정보에서 태그를 눌렀을 때, 그 태그의 연결 보기가 열리고 사진 정보로 돌아갈 수 있어야 한다", .timeLimit(.minutes(1)))
    func opensFromPhotoInfo() async throws {
        let screen = try HostedScreen(FolderHomeScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("받은 편지함 10장, 아직 폴더에 안 넣은 사진이에요")
        try await waitUntil { photoCount(screen) > 0 }
        let photo = try await repository.photo(id: "photo-03")
        try await screen.tap(photo.spokenSummary)
        try await screen.tap("정보 보기")
        let frame = try await screen.find("콩이").accessibilityFrame
        #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44)
        // 화면이 넘어가는 중에는 손가락으로 누를 수 없다. 앞 화면이 사라진 뒤에 누른다.
        try await waitUntil { !screen.exists("받은 편지함, 10장") }
        try await screen.tap("콩이")
        try await screen.find("가운데 콩이, 14장")
        // 합친 뒤 남은 사람으로 다시 여는 일은 인물 탭만 해서, 다른 탭에서는 이름을 바꾸거나 합치지 않는다.
        #expect(!screen.exists("이름 · 숨기기"))
        try await screen.back(to: "사진")
        try await screen.find("태그 추가")
    }

    /// 엄마와 지민이 함께 나온 사진이 한 장 있다. 지민은 모두 세 장이다.
    private func repositoryWithJiminBesideMom() throws -> MockPhotoRepository {
        var library = try MockLibrary.load()
        library.photoTags.append(PhotoTag(photoId: "photo-28", tagId: "tag-jimin"))
        return MockPhotoRepository(library: library)
    }

    /// 이름을 엄마로 바꾸고, 같은 사람이라고 답해 장 수를 확인하는 데까지 간다.
    private func renameJiminToMom(_ screen: HostedScreen) async throws {
        let sheet = { screen.window.rootViewController?.presentedViewController }
        try await screen.tap("이름 · 숨기기")
        try await waitUntil { sheet()?.view.descendant(UITextField.self) != nil }
        let field = try #require(sheet()?.view.descendant(UITextField.self))
        field.selectAll(nil)
        field.insertText("엄마")
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("저장")
        try await screen.tap("같은 사람이에요")
    }

    private func mergeJiminIntoMom(_ screen: HostedScreen) async throws {
        try await renameJiminToMom(screen)
        try await screen.tap("3장 합치기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
    }

    @Test("가운데를 옮긴 뒤 처음 연 사람에게 합쳤을 때, 남은 사람과 그 사진이 모두 보여야 한다", .timeLimit(.minutes(1)))
    func opensSurvivorAfterMoving() async throws {
        let repository = try repositoryWithJiminBesideMom()
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        // 되돌린 뒤 같은 사람에게 다시 합쳐도 같아야 한다.
        for _ in 0..<2 {
            if !screen.exists("가운데 엄마, 7장") { try await screen.tap("엄마, 7장") }
            try await screen.tap("지민, 함께 1장")
            try await screen.tap("지민 가운데로 옮기기")
            try await screen.find("가운데 지민, 3장")
            try await mergeJiminIntoMom(screen)
            try await screen.find("가운데 엄마, 9장")
            try await waitUntil { photoCount(screen) == 9 }
            #expect(!screen.exists("목록에서 없어졌어요") && screen.elements.allSatisfy { !$0.isSelected })
            try await screen.tap("되돌리기")
            try await screen.tap("3장 모두 되돌리기")
            try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
            try await screen.find("가운데 엄마, 7장")
        }
    }

    @Test("맨 아래 화면의 가운데를 옮기고 사진 정보에서 연 사람을 합쳤을 때, 남은 사람이 열려야 한다", .timeLimit(.minutes(1)))
    func opensSurvivorFromDeepPath() async throws {
        let repository = try repositoryWithJiminBesideMom()
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("엄마, 7장")
        try await screen.tap("지민, 함께 1장")
        try await screen.tap("지민 가운데로 옮기기")
        try await screen.find("가운데 지민, 3장")
        // 지민의 얼굴이 나온 사진은 얼굴 칸의 메뉴로 열려서, 지민이 태그로만 붙은 사진의 칩으로 연다.
        try await screen.tap(try await repository.photo(id: "photo-28").spokenSummary)
        try await screen.tap("정보 보기")
        try await screen.find("태그 추가")
        try await waitUntil { !screen.exists("가운데 지민, 3장") }
        try await screen.tap("지민")
        try await screen.find("가운데 지민, 3장")
        try await waitUntil { !screen.exists("태그 추가") }
        try await mergeJiminIntoMom(screen)
        try await screen.find("가운데 엄마, 9장")
        #expect(screen.barElement("인물") != nil)
    }

    @Test("저장하지 못한 태그가 있는 사람을 합칠 때, 태그를 저장하지 못하면 보던 화면이 그대로이고 저장하면 합친 뒤 남은 사람이 열려야 한다", .timeLimit(.minutes(1)), arguments: [false, true])
    func savesTagsBeforeMerge(isFromPhotoInfo: Bool) async throws {
        let base = try repositoryWithJiminBesideMom()
        // 처음 고를 때와 첫 번째 합치기에서 태그를 저장하지 못한다.
        let repository = ScriptedRepository(base: base, editStep: { $0 <= 2 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-jimin", isOn: true, for: "photo-01")
        try await waitUntil { editor.failedTagPhotoIds == ["photo-01"] }
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("엄마, 7장")
        try await screen.tap("지민, 함께 1장")
        try await screen.tap("지민 가운데로 옮기기")
        try await screen.find("가운데 지민, 3장")
        if isFromPhotoInfo {
            // 지민의 얼굴이 나온 사진은 얼굴 칸의 메뉴로 열려서, 지민이 태그로만 붙은 사진의 칩으로 연다.
            try await screen.tap(try await base.photo(id: "photo-28").spokenSummary)
            try await screen.tap("정보 보기")
            try await screen.find("태그 추가")
            try await waitUntil { !screen.exists("가운데 지민, 3장") }
            try await screen.tap("지민")
            try await screen.find("가운데 지민, 3장")
            try await waitUntil { !screen.exists("태그 추가") }
        }
        try await screen.tap("엄마, 함께 1장")
        try await screen.find("지민 + 엄마")

        try await renameJiminToMom(screen)
        try await screen.tap("3장 합치기")
        try await screen.find("아직 저장하지 못한 태그가 있어요. 태그를 먼저 저장해야 해서 이름은 바꾸지 않았어요. 다시 시도해 주세요")
        try await screen.tap("닫기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        // 시트를 닫으면 저장된 값을 다시 읽는다. 그 뒤에도 가운데와 고른 이웃이 남아야 한다.
        try await Task.sleep(for: .milliseconds(300))
        #expect(screen.exists("가운데 지민, 3장") && screen.exists("지민 + 엄마") && photoCount(screen) == 1)
        #expect(screen.element("엄마, 함께 1장")?.isSelected == true)
        #expect(screen.barElement(isFromPhotoInfo ? "사진" : "인물") != nil)
        #expect(try await base.tags().contains { $0.id == "tag-jimin" } && editor.personChanges.isEmpty)

        try await renameJiminToMom(screen)
        try await screen.tap("3장 합치기")
        try await screen.find("저장하지 못했던 태그를 저장해서 사진의 장 수가 달라졌어요. 장 수를 다시 확인해 주세요")
        try await screen.tap("4장 합치기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        try await screen.find("가운데 엄마, 10장")
        // 열 번째 사진은 화면 아래에 있어 그려지지 않는다. 방금 태그를 저장한 사진이 나오는지로 확인한다.
        try await screen.find(try await base.photo(id: "photo-01").spokenSummary)
        #expect(screen.barElement("인물") != nil && !screen.exists("목록에서 없어졌어요"))
        #expect(screen.elements.allSatisfy { !$0.isSelected })
    }

    @Test("고른 이웃이 함께 나온 사진에서 모두 빠졌을 때, 고른 것이 풀리고 가운데의 사진이 모두 보여야 한다", .timeLimit(.minutes(1)))
    func releasesMissingNeighbor() async throws {
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("엄마, 7장")
        try await screen.tap("콩이, 함께 3장")
        try await waitUntil { photoCount(screen) == 3 }
        editor.setTag("tag-kongi", isOn: false, for: "photo-30")
        try await screen.find("콩이, 함께 2장")
        #expect(photoCount(screen) == 2 && screen.element("콩이, 함께 2장")?.isSelected == true)
        for photoId in ["photo-34", "photo-40"] { editor.setTag("tag-kongi", isOn: false, for: photoId) }
        try await waitUntil { photoCount(screen) == 7 }
        #expect(!screen.exists("엄마 + 콩이") && screen.elements.allSatisfy { !$0.isSelected })
    }

    @Test("여행을 고르면 그 여행의 사진만 남고 이웃과 함께 쓰면 둘 다 맞는 사진만 남으며, 여행 밖으로 옮기면 고른 것이 풀려야 한다", .timeLimit(.minutes(1)))
    func narrowsToTrip() async throws {
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("콩이, 14장")
        try await screen.find("가운데 콩이, 14장")
        try await waitUntil { photoCount(screen) == 14 }
        try await screen.tap("2026.10 제주, 11장")
        try await screen.find("콩이 + 2026.10 제주")
        try await waitUntil { photoCount(screen) == 11 }
        #expect(screen.element("2026.10 제주, 11장")?.isSelected == true)
        try await screen.tap("엄마, 함께 3장")
        try await screen.find("콩이 + 엄마 + 2026.10 제주")
        try await waitUntil { photoCount(screen) == 3 }
        // 이웃을 풀어도 여행은 남는다.
        try await screen.tap("엄마, 함께 3장")
        try await waitUntil { photoCount(screen) == 11 }

        let jeju = ["photo-30", "photo-32", "photo-34", "photo-35", "photo-38", "photo-40", "photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]
        let photos = try await repository.allPhotos().filter { jeju.contains($0.id) }
        let keep = try #require(try await repository.folders().first { $0.id == "folder-keep" })
        try await editor.apply(BatchTarget(action: .move(to: keep), photos: photos), changeId: "move")
        try await waitUntil { photoCount(screen) == 14 }
        #expect(!screen.exists("2026.10 제주, 11장") && !screen.exists("여행"))
        #expect(!screen.exists("콩이 + 2026.10 제주") && screen.elements.allSatisfy { !$0.isSelected })
    }

    @Test("여행이 넷일 때, 처음에는 둘만 보이고 펼치면 모두 보이며, 고른 여행은 접어도 남아야 한다", .timeLimit(.minutes(1)))
    func foldsTrips() async throws {
        let repository = MockPhotoRepository(library: try .crowded())
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("엄마, 14장")
        try await screen.find("2026.10 제주, 7장")
        #expect(screen.exists("2026.03 도쿄, 1장") && !screen.exists("2025.08 부산, 3장") && !screen.exists("2024.05 강릉, 3장"))
        try await screen.tap("여행 2개 더 보기")
        try await screen.tap("2024.05 강릉, 3장")
        try await screen.find("엄마 + 2024.05 강릉")
        try await screen.tap("여행 접기")
        try await screen.find("여행 2개 더 보기")
        #expect(screen.element("2024.05 강릉, 3장")?.isSelected == true && !screen.exists("2025.08 부산, 3장"))
        let frame = try await screen.find("여행 2개 더 보기").accessibilityFrame
        #expect(frame.height.rounded() >= 44, "\(frame)")
    }

    @Test("이웃이 열 개일 때, 상자끼리 겹치지 않고 화면 안에 있으며 누르는 자리가 44pt보다 커야 한다", .timeLimit(.minutes(1)))
    func placesTenNeighbors() async throws {
        let repository = MockPhotoRepository(library: try .crowded())
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: PhotoEditor(repository: repository)))
        try await screen.tap("엄마, 14장")
        let center = try await screen.find("가운데 엄마, 14장").accessibilityFrame
        try await screen.find("음식, 함께 1장")
        let boxes = screen.elements.filter { $0.accessibilityLabel?.contains(", 함께 ") == true }.map(\.accessibilityFrame)
        #expect(boxes.count == Connections.neighborLimit)
        let bounds = screen.window.bounds
        for (index, box) in boxes.enumerated() {
            #expect(box.height.rounded() >= 44 && box.width.rounded() >= 44, "\(box)")
            #expect(bounds.contains(box) && !box.intersects(center), "\(box)")
            for other in boxes[(index + 1)...] { #expect(!box.intersects(other), "\(box) \(other)") }
        }
    }
}
