import Foundation
import Testing
@testable import Chaenpics

/// "이 얼굴 누구예요?"에서 이름 붙은 사람과 닮은 묶음에 "엄마예요?"라고 묻는 것.
/// 묻기만 하고 자동으로 붙이지 않는다. 틀리게 물으면 "맞아요" 한 번에 여러 장에 틀린 이름이 붙을 수 있다.
@MainActor
struct NameSuggestionTests {
    /// 첫 축에서 `degrees`만큼 돌린 2차원 벡터. 두 벡터의 거리는 `1 - cos(사이 각)`이다.
    /// 기준값 0.55는 약 63.3도, 간격 0.1은 각에 따라 다르다.
    private func angle(_ degrees: Double) -> [Double] { [cos(degrees * .pi / 180), sin(degrees * .pi / 180)] }

    private func face(_ id: String, _ photoId: String, _ tagId: Chaenpics.Tag.ID? = nil, _ embedding: [Double]?) -> Face {
        Face(id: id, photoId: photoId, tagId: tagId, embedding: embedding)
    }

    /// 목데이터 사진과 태그(엄마 `tag-mom`, 지민 `tag-jimin`)에 얼굴만 바꿔 넣는다.
    private func people(
        _ faces: [Face], dismissed: [DismissedSuggestion] = [], rejected: [Face.ID: Set<Chaenpics.Tag.ID>] = [:]
    ) throws -> People {
        let library = try MockLibrary.load()
        return People(
            photos: library.photos, folders: library.folders, tags: library.tags, photoTags: library.photoTags,
            faces: faces, dismissed: dismissed, rejectedSuggestions: rejected
        )
    }

    private func suggestedName(_ people: People) -> String? {
        people.unknownFaces.first.flatMap { people.suggestion(for: $0)?.tag.name }
    }

    @Test("기준 안에 한 사람만 가까울 때, 가장 가까운 그 사람을 물어야 한다")
    func suggestsNearest() throws {
        let people = try people([
            face("mom", "photo-01", "tag-mom", angle(0)),
            face("jimin", "photo-02", "tag-jimin", angle(100)),
            face("u1", "photo-03", nil, angle(20)),
            face("u2", "photo-04", nil, angle(22)),
        ])
        #expect(people.unknownFaces.map(\.faceIds) == [["u1", "u2"]])
        #expect(suggestedName(people) == "엄마")
    }

    @Test("얼굴 벡터가 아직 다 오지 않았을 때, 묻지 않고 얼굴과 이름은 그대로 보여야 한다")
    func noSuggestionWhileVectorsArrive() throws {
        // 지민의 벡터가 아직 오지 않았다. 견주면 u1, u2가 지민인데도 엄마를 물을 수 있다.
        let waiting = [
            Face(id: "jimin", photoId: "photo-02", tagId: "tag-jimin", embedding: nil, hasEmbedding: true),
            Face(id: "u3", photoId: "photo-05", tagId: nil, embedding: nil, hasEmbedding: true),
        ]
        let faces = [face("mom", "photo-01", "tag-mom", angle(0)), face("u1", "photo-03", nil, angle(20)), face("u2", "photo-04", nil, angle(22))]
        let arriving = try people(faces + waiting)
        #expect(suggestedName(arriving) == nil)
        // 벡터가 없는 얼굴은 혼자 보이고, 벡터가 있는 얼굴끼리는 묶인다. 지민은 사람으로 그대로 있다.
        #expect(Set(arriving.unknownFaces.map(\.faceIds)) == [["u1", "u2"], ["u3"]])
        #expect(arriving.person("tag-jimin") != nil)

        let arrived = try people(faces + [face("jimin", "photo-02", "tag-jimin", angle(100)), face("u3", "photo-05", nil, angle(200))])
        #expect(suggestedName(arrived) == "엄마")
    }

    @Test("이름 붙은 사람이 모두 기준 밖일 때, 묻지 않아야 한다")
    func noneOutsideLimit() throws {
        // 64도는 거리 0.562라 기준값 0.55를 조금 넘는다. 62도(0.531)면 묻는다.
        #expect(suggestedName(try people([face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, angle(64))])) == nil)
        #expect(suggestedName(try people([face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, angle(62))])) == "엄마")
    }

    @Test("두 사람이 비슷하게 가까울 때, 어느 쪽도 묻지 않아야 한다")
    func noneWhenTwoAreClose() throws {
        // 둘 다 20도라 거리가 같다.
        let tied = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(40)),
            face("u", "photo-03", nil, angle(20)),
        ])
        #expect(suggestedName(tied) == nil)
        // 엄마 10도(0.015), 지민 50도(0.357). 차이가 0.1을 넘어 엄마를 묻는다.
        let clear = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(60)),
            face("u", "photo-03", nil, angle(10)),
        ])
        #expect(suggestedName(clear) == "엄마")
        // 엄마 10도(0.015), 지민 25도(0.094). 차이가 0.1이 안 된다.
        let near = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(35)),
            face("u", "photo-03", nil, angle(10)),
        ])
        #expect(suggestedName(near) == nil)
    }

    @Test("묶음의 한 얼굴만 닮았을 때, 묻지 않아야 한다")
    func everyFaceMustBeNear() throws {
        // u1은 엄마와 5도, u2는 55도(0.426)라 u1과 u2는 50도(0.357)로 한 묶음이다. u2도 기준 안이라 묻는다.
        let near = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("u1", "photo-03", nil, angle(5)), face("u2", "photo-04", nil, angle(55)),
        ])
        #expect(near.unknownFaces.count == 1 && suggestedName(near) == "엄마")
        // u2가 엄마와 66도(0.593)면, u1과는 61도(0.515)로 한 묶음이지만 u2는 엄마와 닮지 않아 묻지 않는다.
        let far = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("u1", "photo-03", nil, angle(5)), face("u2", "photo-04", nil, angle(66)),
        ])
        #expect(far.unknownFaces.count == 1 && suggestedName(far) == nil)
    }

    @Test("벡터가 없거나 빈 얼굴일 때, 견주지 않아야 한다")
    func ignoresEmptyVectors() throws {
        // 이름 없는 얼굴의 벡터가 비어 있으면 묻지 않는다.
        let unknownEmpty = try people([face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, [])])
        #expect(suggestedName(unknownEmpty) == nil)
        let unknownMissing = try people([face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, nil)])
        #expect(suggestedName(unknownMissing) == nil)
        // 지민의 빈 얼굴은 견주지 않아서 엄마와 비슷하다고 보지 않는다. 지민을 묻지도 않는다.
        let namedEmpty = try people([
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", []),
            face("jimin-2", "photo-05", "tag-jimin", [0, 0]), face("u", "photo-03", nil, angle(10)),
        ])
        #expect(suggestedName(namedEmpty) == "엄마")
        // 길이가 다른 벡터(다른 모델)와도 견주지 않는다.
        let otherModel = try people([face("mom", "photo-01", "tag-mom", [1, 0, 0]), face("u", "photo-03", nil, [1, 0])])
        #expect(suggestedName(otherModel) == nil)
    }

    @Test("숨긴 사람과 닮았을 때, 묻지 않아야 한다. 숨긴 얼굴은 묻는 대상이 아니다")
    func skipsHidden() throws {
        let faces = [face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, angle(10))]
        let hiddenPerson = try people(faces, dismissed: [.init(kind: .hiddenPerson, targetId: "tag-mom", dismissedAt: .distantPast)])
        #expect(suggestedName(hiddenPerson) == nil)
        var hiddenFace = try people(faces, dismissed: [.init(kind: .hiddenFace, targetId: "u", dismissedAt: .distantPast)])
        #expect(hiddenFace.unknownFaces.isEmpty)
        // 숨긴 얼굴도 재 두어서, 다시 보이게 하면 다시 읽지 않아도 묻는다.
        hiddenFace.apply(.hidden(.hiddenFace, ["u"], false))
        #expect(suggestedName(hiddenFace) == "엄마")
    }

    @Test("아니에요를 눌렀을 때, 그 묶음에 같은 사람을 다시 묻지 않고 다시 읽어도 그래야 한다")
    func rejectedStaysRejected() async throws {
        let suiteName = "NameSuggestionTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let rejections = NameSuggestionRejections(suiteName: suiteName)
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", angle(0)), face("u1", "photo-03", nil, angle(10)), face("u2", "photo-04", nil, angle(12)),
        ]
        let repository = MockPhotoRepository(library: library)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: rejections)
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first)
        #expect(model.loader.value?.suggestion(for: face)?.id == "tag-mom")

        model.rejectSuggestion("tag-mom", for: face)
        #expect(model.loader.value?.suggestion(for: face) == nil)
        #expect(rejections.all == ["u1": ["tag-mom"], "u2": ["tag-mom"]])
        // 사진과 이름은 바뀌지 않는다.
        #expect(try await repository.faces().allSatisfy { $0.id == "mom" || $0.tagId == nil })

        let reopened = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: rejections)
        await reopened.loader.load()
        let again = try #require(reopened.loader.value?.unknownFaces.first)
        #expect(again.faceIds == face.faceIds && reopened.loader.value?.suggestion(for: again) == nil)
    }

    @Test("이름 붙이기를 되돌려 얼굴이 빠진 사람이 있을 때, 다시 잴 때까지 묻지 않고 다시 재면 남은 얼굴로 견줘야 한다")
    func skipsPersonWhoLostFaces() throws {
        // 엄마의 얼굴 x가 u와 거의 같다. 지민은 u와 58도(0.470)로 기준 안이지만 엄마보다 훨씬 멀다.
        var people = try people([
            face("mom", "photo-01", "tag-mom", angle(100)), face("x", "photo-02", "tag-mom", angle(10)),
            face("jimin", "photo-04", "tag-jimin", angle(70)), face("u", "photo-03", nil, angle(12)),
        ])
        #expect(suggestedName(people) == "엄마")
        // x의 이름을 되돌리면 엄마와의 거리는 x로 잰 값이 남아 있어 믿을 수 없다. 엄마도, 엄마보다 먼 지민도 묻지 않는다.
        people.apply(.faces(["x"], nil))
        let u = try #require(people.unknownFaces.first { $0.faceIds == ["u"] })
        #expect(people.suggestion(for: u) == nil)
        // 다시 재면 엄마의 남은 얼굴(100도)은 u와 멀고, 지민만 기준 안이라 지민을 묻는다.
        let workTaken = people.takeNearbyWork()
        let work = try #require(workTaken)
        people.apply(work.measure(onto: try #require(people.nearby(for: work))))
        #expect(people.suggestion(for: u)?.tag.name == "지민")
    }

    @Test("아니에요를 누른 사람이 가장 가까울 때, 그다음 사람이 기준 안이어도 비슷하면 묻지 않아야 한다")
    func rejectedStillCountsForGap() throws {
        let faces = [
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(35)),
            face("u", "photo-03", nil, angle(10)),
        ]
        // 엄마 0.015, 지민 25도(0.094)라 처음엔 둘이 비슷해 묻지 않는다. 엄마를 아니라고 해도 지민을 묻지 않는다.
        #expect(suggestedName(try people(faces)) == nil)
        #expect(suggestedName(try people(faces, rejected: ["u": ["tag-mom"]])) == nil)
        // 지민이 훨씬 멀면 엄마만 물을 수 있었고, 엄마를 아니라고 하면 아무도 묻지 않는다.
        let far = [face("mom", "photo-01", "tag-mom", angle(0)), face("u", "photo-03", nil, angle(10))]
        #expect(suggestedName(try people(far, rejected: ["u": ["tag-mom"]])) == nil)
    }

    @Test("맞아요를 누를 때, 같은 사람인지 다시 묻지 않고 장 수를 확인받아 그 묶음의 얼굴과 사진에만 그 사람이 붙어야 한다")
    func acceptUsesNamingPath() async throws {
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(100)),
            face("u1", "photo-03", nil, angle(10)), face("u2", "photo-04", nil, angle(12)),
            // 다른 사람의 얼굴. 같은 사진에 있어도 이름이 가면 안 된다.
            face("other", "photo-03", nil, angle(200)),
        ]
        let repository = MockPhotoRepository(library: library)
        let tagsBefore = Set(try await repository.photoTags())
        let suiteName = "NameSuggestionTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let editor = PhotoEditor(repository: repository)
        let model = PeopleModel(repository: repository, editor: editor, rejections: .init(suiteName: suiteName))
        await model.loader.load()
        let people = try #require(model.loader.value)
        let face = try #require(people.unknownFaces.first { $0.faceIds == ["u1", "u2"] })
        let mom = try #require(people.suggestion(for: face)?.tag)

        let form = NamingForm(subject: .face(face))
        form.chooseExisting(mom)
        #expect(form.step == .confirming(.existing("tag-mom")) && form.name == "엄마")
        // 장 수를 확인하기 전에는 아무것도 바뀌지 않는다.
        #expect(Set(try await repository.photoTags()) == tagsBefore)

        let saved = await form.save(.existing("tag-mom")) {
            try await model.save(form.subject, as: $0, confirmedCount: face.photoIds.count, changeId: $1)
        }
        #expect(saved)
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces == ["mom": "tag-mom", "jimin": "tag-jimin", "u1": "tag-mom", "u2": "tag-mom", "other": nil])
        let added = Set(try await repository.photoTags()).subtracting(tagsBefore)
        #expect(added.allSatisfy { $0.tagId == "tag-mom" && ["photo-03", "photo-04"].contains($0.photoId) })
        #expect(tagsBefore.isSubset(of: Set(try await repository.photoTags())))
        // 이름 붙이기와 같은 되돌리기 알림이 생긴다.
        let change = try #require(editor.personChanges.last)
        #expect(change.tag.id == "tag-mom" && change.merged == nil && change.faceIds == ["u1", "u2"])
    }

    @Test("이름 끝의 받침에 따라 묻는 말이 달라야 한다")
    func questionText() {
        #expect("엄마".suggestionQuestion == "엄마예요?")
        #expect("지민".suggestionQuestion == "지민이에요?")
        #expect("Alex".suggestionQuestion == "Alex인가요?")
    }

    @Test("인물 탭에서 아니에요를 누르면 묻는 줄이 사라지고, 다음 얼굴에 맞아요를 누르면 장 수를 확인받고 붙어야 한다", .timeLimit(.minutes(1)))
    func cardAsksAndNames() async throws {
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", angle(0)), face("jimin", "photo-02", "tag-jimin", angle(120)),
            // 사진이 많은 묶음이 먼저 나온다.
            face("a1", "photo-03", nil, angle(5)), face("a2", "photo-04", nil, angle(8)), face("a3", "photo-05", nil, angle(6)),
            face("b1", "photo-06", nil, angle(125)), face("b2", "photo-07", nil, angle(122)),
        ]
        let repository = MockPhotoRepository(library: library)
        let suiteName = "NameSuggestionTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let screen = try HostedScreen(PeopleScreen(
            repository: repository, editor: PhotoEditor(repository: repository), rejections: .init(suiteName: suiteName)
        ))
        try await screen.find("엄마예요?")
        for label in ["엄마 맞아요", "엄마 아니에요"] {
            let frame = try await screen.find(label).accessibilityFrame
            #expect(frame.height.rounded() >= 44 && frame.width.rounded() >= 44, "\(label) \(frame)")
        }
        try await screen.tap("엄마 아니에요")
        try await waitUntil { !screen.exists("엄마예요?") }
        #expect(screen.exists("사진 3장"))

        try await screen.tap("숨기기")
        try await screen.tap("지민 맞아요")
        try await screen.find("이 얼굴이 나온 사진 2장을 지민에게 더해요")
        #expect(try await repository.faces().first { $0.id == "b1" }?.tagId == nil)
        try await screen.tap("2장에 이름 붙이기")
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }
        let faces = Dictionary(uniqueKeysWithValues: try await repository.faces().map { ($0.id, $0.tagId) })
        #expect(faces["b1"] == "tag-jimin" && faces["b2"] == "tag-jimin")
        #expect(["a1", "a2", "a3"].allSatisfy { faces[$0] == .some(nil) })
        try await screen.find("지민 · 얼굴에 이름을 붙였어요")
    }
}
