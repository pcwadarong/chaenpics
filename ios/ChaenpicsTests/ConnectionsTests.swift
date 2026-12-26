import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

private typealias Tag = Chaenpics.Tag

private let kongi = ConnectionNode.tag("tag-kongi")
private let mom = ConnectionNode.tag("tag-mom")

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

    private func neighbors(of node: ConnectionNode) throws -> [String] {
        try #require(people().connections(of: node)).neighbors.map(\.spokenSummary)
    }

    @Test("목데이터에서 셌을 때, 함께 나온 수가 직접 센 값과 같고 많은 것부터 여섯 개만 나와야 한다")
    func countsMockData() async throws {
        await model.loader.load()
        let connections = try #require(try people().connections(of: kongi))
        #expect(connections.center.photoCount == 14)
        #expect(try neighbors(of: kongi) == [
            "바다, 함께 8장", "2026.10 제주 / 1일차 폴더, 함께 5장", "2026.10 제주 / 2일차 폴더, 함께 5장",
            "엄마, 함께 3장", "간직 폴더, 함께 2장", "꽃, 함께 1장",
        ])
        // 1일차에 네 장, 제주에 바로 든 두 장은 따로 센다.
        #expect(try neighbors(of: mom) == [
            "2026.10 제주 / 1일차 폴더, 함께 4장", "콩이, 함께 3장", "바다, 함께 2장",
            "2026.10 제주 폴더, 함께 2장", "롤 07 필름, 함께 2장", "음식, 함께 1장",
        ])
        #expect(connections.neighbors.map(connections.lineWidth) == [3, 2.25, 2.25, 1.75, 1.5, 1.25])
    }

    @Test("무엇을 가운데 두고 어떤 이웃으로 좁혀도, 남은 사진은 저장된 값에서 두 조건을 모두 만족하는 전부여야 한다")
    func narrowsToBoth() async throws {
        await model.loader.load()
        let people = try people()
        let photoTags = Set(library.photoTags)
        func matches(_ photo: Photo, _ node: ConnectionNode) -> Bool {
            switch node {
            case .tag(let id): photoTags.contains(PhotoTag(photoId: photo.id, tagId: id))
            case .folder(let id): photo.folderId == id
            // 목데이터는 롤마다 번호가 다르다.
            case .roll(let ids): library.photos.contains { ids.contains($0.id) && $0.rollNo == photo.rollNo }
            }
        }
        let rolls = FilmRoll.grouped(library.photos).map { ConnectionNode.roll($0.photoIds) }
        let centers = library.tags.map { .tag($0.id) } + library.folders.map { .folder($0.id) } + rolls
        #expect(rolls.count == 2)
        for center in centers {
            let connections = try #require(people.connections(of: center))
            #expect(connections.center.photoCount == library.photos.count { matches($0, center) })
            for neighbor in connections.neighbors {
                let expected = Set(library.photos.filter { matches($0, center) && matches($0, neighbor.node) }.map(\.id))
                let shown = people.photos(of: center, with: neighbor.node).map(\.id)
                #expect(Set(shown) == expected && shown.count == expected.count, "\(center) \(neighbor.name)")
                #expect(neighbor.photoCount == expected.count, "\(center) \(neighbor.name)")
            }
        }
    }

    @Test("사진을 버리고, 옮기고, 태그를 뗐을 때, 다시 읽지 않아도 함께 나온 수가 저장된 값과 같아야 한다")
    func followsEdits() async throws {
        await model.loader.load()
        // 콩이, 엄마, 바다가 모두 나온 1일차 사진.
        _ = try await repository.trashPhotos(["photo-34"], confirmedCount: nil, changeId: "c1")
        editor.record([.trashed(["photo-34"])])
        try await editor.save(PhotoEdits(folderId: "folder-keep"), for: "photo-32")
        editor.setTag("tag-sea", isOn: false, for: "photo-38")
        try await waitUntil { editor.unsavedTags.isEmpty }
        model.loader.applySavedEdits()

        let expected = [
            "바다, 함께 6장", "2026.10 제주 / 2일차 폴더, 함께 5장", "간직 폴더, 함께 3장",
            "2026.10 제주 / 1일차 폴더, 함께 3장", "엄마, 함께 2장", "꽃, 함께 1장",
        ]
        #expect(try Set(neighbors(of: kongi)) == Set(expected))
        let shown = try neighbors(of: kongi)
        await model.loader.load()
        #expect(try neighbors(of: kongi) == shown)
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
        let food = ConnectionNode.tag("tag-food")
        try await model.save(.person(jiminTag), as: .existing("tag-mom"), confirmedCount: 2, changeId: "c2")
        #expect(try neighbors(of: food).contains("어머니, 함께 2장"))
        #expect(try people().connections(of: mom)?.center.photoCount == 9)
        #expect(try people().connections(of: .tag("tag-jimin")) == nil)

        try await model.undo(try #require(editor.personChanges.last))
        #expect(try neighbors(of: food).contains("어머니, 함께 1장") && neighbors(of: food).contains("지민, 함께 1장"))
    }

    @Test("숨긴 사람은 이웃에 나오지 않고, 그 사람을 가운데 두면 사진과 이웃은 그대로여야 한다")
    func omitsHidden() async throws {
        await model.loader.load()
        let before = try neighbors(of: mom)
        try await model.setHidden(true, person: "tag-mom")
        #expect(try !neighbors(of: kongi).contains { $0.hasPrefix("엄마") })
        #expect(try neighbors(of: kongi).count == 6)
        #expect(try neighbors(of: mom) == before)
        try await model.setHidden(false, person: "tag-mom")
        #expect(try neighbors(of: kongi).contains("엄마, 함께 3장"))
    }

    @Test("롤의 사진 몇 장을 버렸을 때, 가운데 둔 롤이 없어지지 않고 남은 사진만 보여야 한다")
    func keepsRoll() async throws {
        await model.loader.load()
        let roll = try #require(try people().connections(of: mom)?.neighbors.first { $0.name == "롤 07" }).node
        #expect(try people().photos(of: roll).count == 7)
        editor.record([.trashed(["photo-40"])])
        model.loader.applySavedEdits()
        #expect(try people().connections(of: roll)?.center.photoCount == 6)
        #expect(try neighbors(of: roll).allSatisfy { !$0.hasPrefix("롤 07") })
        #expect(try people().photos(of: mom, with: roll).map(\.id) == ["photo-53"])
    }

    @Test("사진이 없을 때, 이웃 없이 가운데만 있고 이유를 알려야 한다")
    func explainsEmpty() async throws {
        let pet = try await repository.createPet(name: "보리")
        await model.loader.load()
        let connections = try #require(try people().connections(of: .tag(pet.id)))
        #expect(connections.center.photoCount == 0 && connections.neighbors.isEmpty)
        #expect(connections.hint == "아직 사진이 없어요. 사진 정보의 태그에서 붙일 수 있어요")
        #expect(try people().connections(of: .tag("tag-gone")) == nil)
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
        for label in ["콩이, 함께 3장", "롤 07 필름, 함께 2장"] {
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
        try await waitUntil { !screen.exists("10장 · 1.3GB") }
        try await screen.tap("콩이")
        try await screen.find("가운데 콩이, 14장")
        // 되돌리기 알림이 없는 탭에서는 이름을 바꾸거나 합치지 않는다.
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
        try await screen.tap(try await repository.photo(id: "photo-24").spokenSummary)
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
            try await screen.tap(try await base.photo(id: "photo-24").spokenSummary)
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

    @Test("고른 롤의 사진을 모두 버렸을 때, 고른 것이 풀리고 남은 사진이 모두 보여야 한다", .timeLimit(.minutes(1)))
    func releasesTrashedRoll() async throws {
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PeopleScreen(repository: repository, editor: editor))
        try await screen.tap("엄마, 7장")
        try await screen.tap("롤 07 필름, 함께 2장")
        try await waitUntil { photoCount(screen) == 2 }
        let photos = try await repository.allPhotos().filter { ["photo-40", "photo-53"].contains($0.id) }
        try await editor.apply(BatchTarget(action: .trash, photos: photos), changeId: "trash")
        try await screen.find("가운데 엄마, 5장")
        try await waitUntil { photoCount(screen) == 5 }
        #expect(screen.elements.allSatisfy { !$0.isSelected })
    }
}
