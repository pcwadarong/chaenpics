import Foundation
import Testing
@testable import Chaenpics

/// "이 얼굴 누구예요?" 카드에서 연 이름 붙이기 시트가 장 수를 확인받으며 묶음의 얼굴 몇 개만 골라 이름을 붙이는 것.
/// 틀린 사진에 이름이 붙는 것이 가장 나쁜 결과라, 한 사진에 얼굴이 여럿일 때의 얼굴과 태그 짝과 장 수를 본다.
@MainActor
struct FacePickTests {
    private func angle(_ degrees: Double) -> [Double] { [cos(degrees * .pi / 180), sin(degrees * .pi / 180)] }

    private func face(_ id: String, _ photoId: String, _ tagId: Chaenpics.Tag.ID? = nil, _ embedding: [Double]?, x: Double = 0) -> Face {
        Face(id: id, photoId: photoId, tagId: tagId, embedding: embedding, bbox: FaceBox(x: x, y: 0, width: 0.2, height: 0.2))
    }

    /// 엄마와 닮은 묶음 u1, u1b, u2, u3. u1과 u1b는 같은 사진(photo-03)에 있고, 그 사진에는 다른 사람 x도 있다.
    private func library() throws -> MockLibrary {
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", angle(0)),
            face("u1", "photo-03", nil, angle(10)), face("u1b", "photo-03", nil, angle(11), x: 0.5),
            face("u2", "photo-04", nil, angle(12)), face("u3", "photo-05", nil, angle(9)),
            face("x", "photo-03", nil, angle(200), x: 0.8),
        ]
        return library
    }

    private func suiteName() -> String { "FacePickTests.\(UUID().uuidString)" }

    @Test("몇 개만 고를 때, 고른 얼굴이 나온 사진만 남고 같은 사진의 뺀 얼굴 때문에 장 수가 늘거나 줄지 않아야 한다")
    func onlyKeepsPickedPhotos() throws {
        let library = try library()
        let people = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: []
        )
        let face = try #require(people.unknownFaces.first { $0.faceIds.contains("u1") })
        #expect(face.faceIds == ["u1", "u1b", "u2", "u3"] && face.members.count == 4)
        #expect(Set(face.photoIds) == ["photo-03", "photo-04", "photo-05"])

        // u1b만 고르면 photo-03 한 장이고, 그 사진의 얼굴 위치는 u1이 아니라 u1b다.
        let onlyB = face.only(["u1b"])
        #expect(onlyB.faceIds == ["u1b"] && onlyB.photoIds == ["photo-03"])
        #expect(onlyB.boxes["photo-03"]?.x == 0.5)
        // u1을 고르고 같은 사진의 u1b를 빼도 photo-03은 한 번만 센다. u3을 빼면 photo-05는 빠진다.
        let picked = face.only(["u1", "u2"])
        #expect(picked.faceIds == ["u1", "u2"] && Set(picked.photoIds) == ["photo-03", "photo-04"])
        #expect(picked.photoIds == face.photoIds.filter(Set(picked.photoIds).contains))
        #expect(face.only([]).photoIds.isEmpty)
    }

    @Test("맞아요에서 몇 개를 뺄 때, 고른 얼굴과 그 사진에만 이름이 붙고 뺀 얼굴은 그 사람이 아니라고 적혀 바로 다음에 보여야 한다")
    func acceptPickedOnly() async throws {
        let repository = MockPhotoRepository(library: try library())
        let tagsBefore = Set(try await repository.photoTags())
        let suite = suiteName()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let rejections = NameSuggestionRejections(suiteName: suite)
        let editor = PhotoEditor(repository: repository)
        let model = PeopleModel(repository: repository, editor: editor, rejections: rejections)
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first { $0.faceIds.contains("u1") })
        let mom = try #require(model.loader.value?.suggestion(for: face)?.tag)
        let picked: Set<Face.ID> = ["u1", "u2"]
        let subset = face.only(picked)
        let rest = face.faceIds.subtracting(picked)

        let form = NamingForm(subject: .face(subset))
        form.chooseExisting(mom)
        let save = { (count: Int) in
            await form.save(.existing(mom.id)) {
                try await model.save(form.subject, as: $0, confirmedCount: count, changeId: $1, rest: rest, declinesRest: true)
            }
        }
        // 장 수가 맞지 않아 저장하지 못하면 아니라고 적지 않는다.
        #expect(await save(4) == false)
        #expect(rejections.all.isEmpty && model.loader.value?.suggestion(for: face)?.id == "tag-mom")

        let retry = NamingForm(subject: .face(subset))
        retry.chooseExisting(mom)
        #expect(await retry.save(.existing(mom.id)) {
            try await model.save(retry.subject, as: $0, confirmedCount: subset.photoIds.count, changeId: $1, rest: rest, declinesRest: true)
        })
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces == ["mom": "tag-mom", "u1": "tag-mom", "u2": "tag-mom", "u1b": nil, "u3": nil, "x": nil])
        let added = Set(try await repository.photoTags()).subtracting(tagsBefore)
        #expect(added == [PhotoTag(photoId: "photo-03", tagId: "tag-mom"), PhotoTag(photoId: "photo-04", tagId: "tag-mom")])
        #expect(rejections.all == ["u1b": ["tag-mom"], "u3": ["tag-mom"]])
        let change = try #require(editor.personChanges.last)
        #expect(change.faceIds == picked && change.photoIds == ["photo-03", "photo-04"])

        // 뺀 얼굴이 사진이 더 많은 묶음보다 먼저 나오고, 엄마를 다시 묻지 않는다.
        let next = try #require(model.loader.value?.unknownFaces.first)
        #expect(next.faceIds == rest && model.loader.value?.suggestion(for: next) == nil)

        // 되돌리면 이번에 붙인 얼굴과 태그, 뺀 얼굴의 기록만 돌아간다.
        try await model.undo(change)
        #expect(try await repository.faces().allSatisfy { $0.id == "mom" || $0.tagId == nil })
        #expect(Set(try await repository.photoTags()) == tagsBefore)
        #expect(rejections.all.isEmpty)
    }

    @Test("이름을 직접 적어 몇 개만 저장할 때, 뺀 얼굴은 아니라고 적지 않고 바로 다음에 보여야 한다")
    func typedNameDoesNotReject() async throws {
        let repository = MockPhotoRepository(library: try library())
        let suite = suiteName()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let rejections = NameSuggestionRejections(suiteName: suite)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: rejections)
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first { $0.faceIds.contains("u1") })
        let subset = face.only(["u3"])

        try await model.save(
            .face(subset), as: .new("하늘"), confirmedCount: 1, changeId: UUID().uuidString.lowercased(),
            rest: face.faceIds.subtracting(["u3"])
        )
        #expect(try await repository.faces().first { $0.id == "u3" }?.tagId != nil)
        #expect(rejections.all.isEmpty)
        #expect(model.loader.value?.unknownFaces.first?.faceIds == ["u1", "u1b", "u2"])
    }

    @Test("남은 얼굴을 먼저 보일 때, 그 묶음만 앞에 오고 다시 읽으면 사진이 많은 순으로 돌아가야 한다")
    func showFirstOrder() throws {
        let library = try MockLibrary.load()
        let faces = [
            face("a1", "photo-03", nil, angle(5)), face("a2", "photo-04", nil, angle(6)), face("a3", "photo-05", nil, angle(7)),
            face("b1", "photo-06", nil, angle(125)), face("b2", "photo-07", nil, angle(122)),
            face("c1", "photo-08", nil, angle(250)),
        ]
        let make = {
            People(
                photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
                faces: faces, dismissed: []
            )
        }
        var people = make()
        #expect(people.unknownFaces.map(\.faceIds) == [["a1", "a2", "a3"], ["b1", "b2"], ["c1"]])
        people.apply(.showFirst(["c1"]))
        #expect(people.unknownFaces.map(\.faceIds) == [["c1"], ["a1", "a2", "a3"], ["b1", "b2"]])
        #expect(make().unknownFaces.first?.faceIds == ["a1", "a2", "a3"])
    }

    @Test("아니라고 적을 때, 새로 적은 얼굴만 돌려주고 거두면 그 얼굴만 지워야 한다")
    func rejectionsInsertAndRemove() {
        let suite = suiteName()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let rejections = NameSuggestionRejections(suiteName: suite)
        rejections.insert("tag-mom", for: ["a"])
        #expect(rejections.insert("tag-mom", for: ["a", "b"]) == ["b"])
        rejections.insert("tag-jimin", for: ["b"])
        rejections.remove("tag-mom", for: ["b"])
        #expect(rejections.all == ["a": ["tag-mom"], "b": ["tag-jimin"]])
    }

    @Test("맞아요를 누른 뒤 장 수를 확인받는 자리에서 얼굴 하나를 빼면, 고른 얼굴의 장 수를 확인받고 그 얼굴에만 붙어야 한다", .timeLimit(.minutes(1)))
    func cardPicksAndAccepts() async throws {
        let library = try library()
        let order = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: []
        ).unknownFaces.first { $0.faceIds.contains("u1") }?.members.map(\.id) ?? []
        let removed = try #require(order.firstIndex(of: "u3"))
        let label = "얼굴 \(removed + 1)"
        let repository = MockPhotoRepository(library: library)
        let suite = suiteName()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let screen = try HostedScreen(PeopleScreen(
            repository: repository, editor: PhotoEditor(repository: repository), rejections: .init(suiteName: suite)
        ))
        try await screen.find("엄마예요?")
        #expect(screen.exists("사진 3장"))
        // 카드에서는 고르지 않는다. 얼굴을 누르면 크게 본다.
        #expect(!screen.exists(label) && screen.exists("얼굴 1 크게 보기"))

        try await screen.tap("엄마 맞아요")
        let tile = try await screen.find(label)
        #expect(tile.accessibilityValue == "고름" && tile.accessibilityTraits.contains(.button))
        try await screen.find("사진 3장에 엄마 이름 붙이기")
        try await screen.tap(label)
        try await waitUntil { screen.element(label)?.accessibilityValue == "뺌" }
        try await screen.tap("사진 2장에 엄마 이름 붙이기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces["u3"] == .some(nil) && faces["x"] == .some(nil))
        #expect(["u1", "u1b", "u2"].allSatisfy { faces[$0] == "tag-mom" })
        // 뺀 얼굴이 바로 다음 카드로 오고, 엄마를 다시 묻지 않는다.
        try await screen.find("사진 1장")
        #expect(!screen.exists("엄마예요?"))
    }

    @Test("기존 인물 목록은 닮은 사람이 맨 앞, 나머지는 인물 탭 순서, 숨긴 사람은 맨 뒤여야 하고 반려동물은 없어야 한다")
    func namingCandidatesOrder() throws {
        var library = try library()
        library.tags.append(Chaenpics.Tag(id: "tag-dad", kind: .person, name: "아빠", status: .fixed))
        let people = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: [DismissedSuggestion(kind: .hiddenPerson, targetId: "tag-dad", dismissedAt: .distantPast)]
        )
        #expect(people.namingCandidates().map(\.id) == ["tag-mom", "tag-jimin", "tag-dad"])
        #expect(people.namingCandidates(first: "tag-jimin").map(\.id) == ["tag-jimin", "tag-mom", "tag-dad"])
    }

    @Test("기존 인물 시트를 연 사이 카드의 묶음이 바뀌고 다시 읽혀도, 연 때의 얼굴 중 고른 것에만 이름이 붙고 뺀 얼굴은 아니라고 적지 않아야 한다", .timeLimit(.minutes(1)))
    func existingPersonKeepsPickedFaces() async throws {
        let repository = MockPhotoRepository(library: try library())
        let suite = suiteName()
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let rejections = NameSuggestionRejections(suiteName: suite)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: rejections)
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first { $0.faceIds.contains("u1") })
        let order = face.members.map(\.id)
        let screen = try HostedScreen(ExistingPersonSheet(face: face, suggestedId: "tag-mom", model: model, repository: repository))
        try await screen.tap("엄마")
        try await screen.find("사진 3장에 엄마 이름 붙이기")
        try await screen.tap("기존 인물로 돌아가기")

        // 그사이 다른 기기에서 u3에 지민 이름이 붙고 인물 탭을 다시 읽어, 카드에는 다른 묶음이 보인다.
        _ = try await repository.nameFaces(["u3"], as: .existing("tag-jimin"), confirmedCount: 1, changeId: "elsewhere")
        await model.loader.load()
        #expect(model.loader.value?.unknownFaces.first { $0.faceIds.contains("u1") }?.faceIds == ["u1", "u1b", "u2"])

        try await screen.tap("엄마")
        for id in ["u1b", "u3"] {
            let label = "얼굴 \(try #require(order.firstIndex(of: id)) + 1)"
            try await screen.tap(label)
            try await waitUntil { screen.element(label)?.accessibilityValue == "뺌" }
        }
        try await screen.tap("사진 2장에 엄마 이름 붙이기")
        try await waitUntil { (try? await repository.faces())?.contains { $0.id == "u1" && $0.tagId != nil } == true }
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces == ["mom": "tag-mom", "u1": "tag-mom", "u2": "tag-mom", "u1b": nil, "u3": "tag-jimin", "x": nil])
        #expect(rejections.all.isEmpty)
    }

    @Test("숨긴 인물의 이름 없는 얼굴은 아무것도 고르지 않고 시작해, 고른 얼굴만 다시 보여야 한다", .timeLimit(.minutes(1)))
    func hiddenFacesShowPickedOnly() async throws {
        let repository = MockPhotoRepository(library: try library())
        let hidden: Set<Face.ID> = ["u1", "u1b", "u2", "u3", "x"]
        try await repository.setHidden(true, kind: .hiddenFace, targetIds: hidden)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: .init(suiteName: suiteName()))
        await model.loader.load()
        // 엄마와 닮은 묶음(사진 3장)이 먼저, 그다음 x다.
        let hiddenFaces = try #require(model.loader.value?.hiddenFaces)
        let members = hiddenFaces.flatMap { $0.members }
        #expect(members.count == 5 && members.last?.id == "x")

        let screen = try HostedScreen(HiddenPeopleSheet(model: model, repository: repository))
        try await screen.find("이름 없는 얼굴")
        #expect(try await !screen.find("고른 얼굴 다시 보이기").isEnabled)
        #expect((1...5).allSatisfy { screen.element("얼굴 \($0)")?.accessibilityValue == "뺌" })
        try await screen.tap("얼굴 5")
        try await screen.tap("고른 얼굴 다시 보이기")
        try await waitUntil { screen.element("얼굴 5") == nil }
        #expect(Set(try await repository.dismissedSuggestions().map(\.targetId)) == hidden.subtracting(["x"]))
        #expect(model.loader.value?.unknownFaces.map(\.faceIds) == [["x"]])
        #expect(try await !screen.find("고른 얼굴 다시 보이기").isEnabled)
    }
}
