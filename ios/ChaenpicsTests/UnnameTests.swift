import Foundation
import Testing
@testable import Chaenpics

/// 사람의 연결 보기에서 고른 사진에 "이 사람이 아니에요"를 누른 것(`PeopleModel.unname`)과, 새로 들어온 얼굴의 옛 거리(`People.noteNewcomers`).
/// 사진과 사람은 목데이터, 얼굴은 가짜 벡터다.
@MainActor
struct UnnameTests {
    /// 엄마(첫 축)에서 `degrees`만큼 `axis` 쪽으로 돌린 4차원 벡터.
    private func toward(_ axis: Int, _ degrees: Double) -> [Double] {
        var vector = [cos(degrees * .pi / 180), 0, 0, 0]
        vector[axis] = sin(degrees * .pi / 180)
        return vector
    }

    private func face(_ id: String, _ photoId: String, _ tagId: Chaenpics.Tag.ID?, _ embedding: [Double]) -> Face {
        Face(id: id, photoId: photoId, tagId: tagId, embedding: embedding)
    }

    /// 엄마는 photo-01(얼굴 둘), photo-02(얼굴 하나), photo-04(얼굴 하나)에 얼굴로, photo-03에는 얼굴 없이 태그만 붙어 있다.
    private func library() throws -> MockLibrary {
        var library = try MockLibrary.load()
        library.photoTags = library.photoTags.filter { $0.tagId != "tag-mom" }
            + ["photo-01", "photo-02", "photo-03", "photo-04"].map { PhotoTag(photoId: $0, tagId: "tag-mom") }
        library.faces = [
            face("m1", "photo-01", "tag-mom", toward(1, 0)), face("m2", "photo-01", "tag-mom", toward(1, 5)),
            face("m3", "photo-02", "tag-mom", toward(1, 3)), face("m4", "photo-04", "tag-mom", toward(1, 4)),
        ]
        return library
    }

    private func model(_ library: MockLibrary, suiteName: String) async -> (PeopleModel, MockPhotoRepository) {
        let repository = MockPhotoRepository(library: library)
        let model = PeopleModel(
            repository: repository, editor: PhotoEditor(repository: repository),
            rejections: NameSuggestionRejections(suiteName: suiteName)
        )
        await model.loader.load()
        return (model, repository)
    }

    private func momPhotos(_ model: PeopleModel) -> Set<Photo.ID> {
        Set(model.loader.value?.photos(of: "tag-mom").map(\.id) ?? [])
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test("얼굴이 둘인 사진과 태그만 붙은 사진을 골랐을 때, 그 사람의 얼굴은 모두 떼고 태그가 떨어지는 장 수는 고른 사진 수여야 한다")
    func targetCountsDroppedTags() throws {
        let library = try library()
        let people = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: []
        )
        let target = try #require(people.unnameTarget(of: ["photo-01", "photo-02", "photo-03"], from: "tag-mom"))
        #expect(target.faceIds == ["m1", "m2", "m3"])
        #expect(target.facePhotoIds == ["photo-01", "photo-02"])
        #expect(target.tagOnlyPhotoIds == ["photo-03"])
        #expect(target.photoIds == ["photo-01", "photo-02", "photo-03"])
        // 반려동물이나 없는 사람이면 뗄 것이 없다.
        #expect(people.unnameTarget(of: ["photo-01"], from: "tag-nobody") == nil)
    }

    @Test("얼굴과 태그만 붙은 사진을 섞어 뗐을 때, 한 번에 떨어지고 되돌리기 한 번으로 얼굴, 태그, 아니라고 한 기록이 모두 돌아와야 한다")
    func mixedUnnameUndoesAtOnce() async throws {
        let suiteName = "UnnameTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let (model, repository) = await model(try library(), suiteName: suiteName)
        let target = try #require(model.loader.value?.unnameTarget(of: ["photo-01", "photo-02", "photo-03"], from: "tag-mom"))

        await model.unname(target)

        #expect(model.unnameFailure == nil)
        #expect(momPhotos(model) == ["photo-04"])
        let change = try #require(model.editor.personChanges.last)
        #expect(change.isUnname && change.faceIds == ["m1", "m2", "m3"] && change.photoIds == ["photo-01", "photo-02"])
        #expect(change.tagOnly?.photoIds == ["photo-03"])
        #expect(change.allPhotoIds.count == 3)
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces["m1"] == .some(nil) && faces["m2"] == .some(nil) && faces["m3"] == .some(nil) && faces["m4"] == "tag-mom")
        #expect(Set(try await repository.photoTags().filter { $0.tagId == "tag-mom" }.map(\.photoId)) == ["photo-04"])
        // 뗀 얼굴은 엄마와 아주 닮았어도 엄마에게 다시 추천하지 않는다.
        let rejections = NameSuggestionRejections(suiteName: suiteName)
        #expect(rejections.all == ["m1": ["tag-mom"], "m2": ["tag-mom"], "m3": ["tag-mom"]])
        await eventually { model.remeasuringCount == 0 }
        #expect(model.loader.value?.recommendations(for: "tag-mom").isEmpty == true)

        try await model.undo(change)

        #expect(momPhotos(model) == ["photo-01", "photo-02", "photo-03", "photo-04"])
        let undone = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(["m1", "m2", "m3"].allSatisfy { undone[$0] == "tag-mom" })
        #expect(Set(try await repository.photoTags().filter { $0.tagId == "tag-mom" }.map(\.photoId)).count == 4)
        #expect(rejections.all.isEmpty)
        #expect(model.editor.personChanges.isEmpty)
    }

    @Test("그 사람의 사진을 모두 뗐을 때, 사람은 지우지 않고 0장으로 남아야 한다")
    func personStaysWithoutPhotos() async throws {
        let suiteName = "UnnameTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let (model, repository) = await model(try library(), suiteName: suiteName)
        let target = try #require(
            model.loader.value?.unnameTarget(of: ["photo-01", "photo-02", "photo-03", "photo-04"], from: "tag-mom")
        )

        await model.unname(target)

        #expect(momPhotos(model).isEmpty)
        #expect(model.loader.value?.person("tag-mom")?.photoCount == 0)
        #expect(model.loader.value?.connections(of: .tag("tag-mom"))?.center.photoCount == 0)
        #expect(try await repository.tags().contains { $0.id == "tag-mom" })
    }

    @Test("그사이 다른 기기에서 얼굴에 다른 이름을 붙였으면, 화면은 누르기 전으로 돌아가고 까닭을 알린 뒤 지금 이름으로 다시 읽어야 한다")
    func refusedUnnameRollsBack() async throws {
        let suiteName = "UnnameTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let (model, repository) = await model(try library(), suiteName: suiteName)
        let target = try #require(model.loader.value?.unnameTarget(of: ["photo-01", "photo-02"], from: "tag-mom"))
        // 다른 기기가 m3을 엄마에게서 떼어 지민으로 붙였다.
        _ = try await repository.unnameFaces(["m3"], from: "tag-mom", confirmedCount: 1, changeId: PhotoChange.newId())
        _ = try await repository.nameFaces(["m3"], as: .existing("tag-jimin"), confirmedCount: 1, changeId: PhotoChange.newId())

        await model.unname(target)

        #expect(model.unnameFailure?.contains("다른 이름이 붙은 얼굴") == true)
        #expect(model.editor.personChanges.isEmpty)
        #expect(NameSuggestionRejections(suiteName: suiteName).all.isEmpty)
        // 떼지 않은 photo-01은 돌아오고, 다른 기기가 바꾼 photo-02는 다시 읽어 지금 값으로 보인다.
        await eventually { momPhotos(model) == ["photo-01", "photo-03", "photo-04"] }
        #expect(momPhotos(model) == ["photo-01", "photo-03", "photo-04"])
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces["m1"] == "tag-mom" && faces["m2"] == "tag-mom")

        model.closeUnnameFailure()
        #expect(model.unnameFailure == nil)
    }

    @Test("휴지통에서 꺼낸 얼굴은 다시 재기 전까지 옛 거리로 추천하지 않고, 그 전에 시작한 일이 옛 줄을 되살려도 다시 지워야 한다")
    func newcomerOldRowDropped() throws {
        // r은 엄마와 30도라 혼자면 엄마에게 미리 골라진다. 휴지통에 있는 동안 x를 지민으로 붙여, 지민이 r과 거의 같아졌다.
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", toward(1, 0)),
            face("x", "photo-02", nil, toward(2, 30)), face("r", "photo-03", nil, toward(2, 31)),
        ]
        var people = People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: library.faces, dismissed: []
        )
        let restored = try #require(library.photos.first { $0.id == "photo-03" })
        people.apply([.trashed(["photo-03"])])
        people.apply(.faces(["x"], "tag-jimin"))
        let takenEarly = people.takeNearbyWork()
        let early = try #require(takenEarly)
        let earlyBase = try #require(people.nearby(for: early))

        people.apply([.restored([restored])])
        let shown = { (people: People) in Set(people.recommendations(for: "tag-mom").flatMap(\.face.faceIds)) }
        #expect(!shown(people).contains("r"))
        // 꺼내기 전에 시작한 일은 r의 옛 줄을 들고 있다. 붙여도 r은 아직 재지 않은 것으로 남는다.
        people.apply(early.measure(onto: earlyBase))
        #expect(!shown(people).contains("r"))

        let taken = people.takeNearbyWork()
        let work = try #require(taken)
        people.apply(work.measure(onto: try #require(people.nearby(for: work))))
        // 다시 재면 지민이 훨씬 가까워, 엄마에게 보여도 미리 고르지 않는다.
        let forMom = people.recommendations(for: "tag-mom").first { $0.face.faceIds.contains("r") }
        #expect(forMom?.prechecked.contains("r") == false)
    }
}
