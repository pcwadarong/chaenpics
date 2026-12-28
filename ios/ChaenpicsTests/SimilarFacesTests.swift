import Foundation
import Testing
@testable import Chaenpics

/// 이름을 붙이거나 합치거나 되돌린 뒤 바뀐 얼굴만 다시 재는 것(`NearbyWork`)과,
/// 이름 붙은 사람의 화면에서 보여줄 닮은 얼굴(`People.recommendations`). 얼굴은 모두 가짜 벡터다.
@MainActor
struct SimilarFacesTests {
    /// 엄마(첫 축)에서 `degrees`만큼 `axis` 쪽으로 돌린 4차원 벡터. 엄마와의 거리는 `1 - cos(degrees)`이다.
    /// 다른 축으로 돌린 두 얼굴은 내적이 `cos a × cos b`라, 둘 다 엄마와 가까워도 서로는 멀 수 있다.
    private func toward(_ axis: Int, _ degrees: Double) -> [Double] {
        var vector = [cos(degrees * .pi / 180), 0, 0, 0]
        vector[axis] = sin(degrees * .pi / 180)
        return vector
    }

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

    /// `PeopleModel.remeasure`가 메인 액터 밖에서 하는 일을 바로 한다.
    private func remeasure(_ people: inout People) throws {
        let workTaken = people.takeNearbyWork()
        let work = try #require(workTaken)
        people.apply(work.measure(onto: try #require(people.nearby(for: work))))
    }

    private func suggestion(_ people: People, _ faceIds: Set<Face.ID>) throws -> String? {
        let face = try #require(people.unknownFaces.first { $0.faceIds == faceIds })
        return people.suggestion(for: face)?.tag.name
    }

    @Test("얼굴에 이름을 붙였을 때, 다시 읽지 않아도 그 얼굴과 닮은 묶음에 그 사람을 물어야 한다")
    func namingAddsSuggestions() throws {
        // x, y, z는 한 묶음이다. 엄마와는 x만 가깝고(60도, 0.5), y와 z는 엄마와 멀지만(115도, 117도) x와는 55도, 57도로 가깝다.
        var people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("x", "photo-02", nil, toward(1, 60)),
            face("y", "photo-03", nil, toward(1, 115)), face("z", "photo-04", nil, toward(1, 117)),
        ])
        #expect(try suggestion(people, ["x", "y", "z"]) == nil)
        // x 하나만 골라 엄마로 붙였다. 남은 y, z는 이제 엄마의 얼굴 x와 닮았다.
        people.apply(.faces(["x"], "tag-mom"))
        #expect(try suggestion(people, ["y", "z"]) == nil)
        try remeasure(&people)
        #expect(try suggestion(people, ["y", "z"]) == "엄마")
        #expect(people.recommendations(for: "tag-mom").map(\.face.faceIds) == [["y", "z"]])
    }

    @Test("합쳤을 때, 없어진 사람은 묻지 않고 그 얼굴과 닮은 묶음에 남은 사람을 물어야 한다")
    func mergeMovesSuggestions() throws {
        var people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("j", "photo-02", "tag-jimin", toward(2, 100)),
            face("u", "photo-03", nil, toward(2, 105)),
        ])
        #expect(try suggestion(people, ["u"]) == "지민")
        people.apply(.faces(["j"], "tag-mom"))
        people.apply(.removed("tag-jimin"))
        try remeasure(&people)
        #expect(try suggestion(people, ["u"]) == "엄마")
        #expect(people.recommendations(for: "tag-jimin").isEmpty)
    }

    @Test("이름 붙이기를 되돌렸을 때, 그 얼굴로만 닮았던 묶음은 묻지 않고 되돌린 얼굴은 다른 사람과 견줘야 한다")
    func undoRemovesSuggestions() throws {
        // 엄마의 얼굴 m2(100도)가 u(105도)와 닮았다. m2를 되돌리면 u는 엄마의 남은 얼굴과 멀다.
        var people = try people([
            face("m1", "photo-01", "tag-mom", toward(1, 0)), face("m2", "photo-02", "tag-mom", toward(2, 100)),
            face("j", "photo-05", "tag-jimin", toward(2, 98)), face("u", "photo-03", nil, toward(3, 3)),
            face("w", "photo-04", nil, toward(2, 140)),
        ])
        #expect(try suggestion(people, ["u"]) == "엄마")
        people.apply(.faces(["m2"], nil))
        try remeasure(&people)
        // u는 엄마의 m1과 가까워 그대로 묻는다. 되돌린 m2는 지민과 2도라 지민을 묻는다.
        #expect(try suggestion(people, ["u"]) == "엄마")
        #expect(try suggestion(people, ["m2"]) == "지민")
        // w는 m2와만 40도(0.234)로 가까웠다. 지민과는 42도(0.257)라 지민을 묻지만, 엄마는 추천에서 빠진다.
        #expect(!people.recommendations(for: "tag-mom").contains { $0.face.faceIds.contains("w") })
    }

    @Test("되돌린 뒤 다시 재기 전에는, 얼굴이 빠진 사람을 묻지도 추천하지도 않아야 한다")
    func staleUntilRemeasured() throws {
        var people = try people([
            face("m1", "photo-01", "tag-mom", toward(1, 0)), face("m2", "photo-02", "tag-mom", toward(2, 100)),
            face("u", "photo-03", nil, toward(2, 103)),
        ])
        #expect(!people.recommendations(for: "tag-mom").isEmpty)
        people.apply(.faces(["m2"], nil))
        #expect(people.recommendations(for: "tag-mom").isEmpty)
        #expect(try suggestion(people, ["u"]) == nil)
    }

    @Test("다시 재는 일이 둘 겹쳤을 때, 만든 순서대로 붙이면 마지막 얼굴과 맞아야 한다")
    func queuedWorkInOrder() throws {
        var people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("x", "photo-02", nil, toward(2, 100)),
            face("u", "photo-03", nil, toward(2, 102)),
        ])
        // x를 엄마로 붙이고, 재기 전에 되돌렸다. 두 일을 순서대로 붙이면 x로 잰 거리가 남지 않는다.
        people.apply(.faces(["x"], "tag-mom"))
        let firstTaken = people.takeNearbyWork()
        let first = try #require(firstTaken)
        people.apply(.faces(["x"], nil))
        let secondTaken = people.takeNearbyWork()
        let second = try #require(secondTaken)
        people.apply(first.measure(onto: try #require(people.nearby(for: first))))
        people.apply(second.measure(onto: try #require(people.nearby(for: second))))
        #expect(people.recommendations(for: "tag-mom").isEmpty)
    }

    @Test("다시 읽은 뒤에 앞 읽기의 잰 것이 오면, 붙이지 않아야 한다")
    func dropsOtherLoad() throws {
        var old = try people([face("mom", "photo-01", "tag-mom", toward(1, 0)), face("x", "photo-02", nil, toward(1, 10))])
        old.apply(.faces(["x"], "tag-mom"))
        let workTaken = old.takeNearbyWork()
        let work = try #require(workTaken)
        let fresh = try people([face("mom", "photo-01", "tag-mom", toward(1, 0)), face("x", "photo-02", nil, toward(1, 10))])
        #expect(fresh.nearby(for: work) == nil)
        var applied = fresh
        applied.apply(work.measure(onto: [:]))
        #expect(applied.recommendations(for: "tag-mom").map(\.face.faceIds) == [["x"]])
    }

    @Test("휴지통에서 꺼낸 사진의 얼굴은, 바뀐 것만 다시 재도 전부 잰 것과 같아야 한다")
    func restoredFaceMeasuredFully() throws {
        // r은 엄마(30도)보다 지민(5도)과 가깝다. x를 엄마로 붙이면 r과 엄마는 10도라, 지민이 minGap보다 가깝지 않아 헷갈린다.
        let faces = [
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("j", "photo-04", "tag-jimin", toward(2, 35)),
            face("x", "photo-02", nil, toward(2, 40)), face("r", "photo-03", nil, toward(2, 30)),
        ]
        // 읽을 때 휴지통에 있던 사진이라 r은 처음에 재지 않았다.
        let library = try MockLibrary.load()
        let restored = try #require(library.photos.first { $0.id == "photo-03" })
        var people = People(
            photos: library.photos.filter { $0.id != restored.id }, folders: library.folders, tags: library.tags,
            photoTags: library.photoTags, faces: faces, dismissed: []
        )
        people.apply([.restored([restored])])
        people.apply(.faces(["x"], "tag-mom"))
        try remeasure(&people)

        var named = faces
        named[2].tagId = "tag-mom"
        let full = try self.people(named)
        for tagId in ["tag-mom", "tag-jimin"] {
            #expect(people.recommendations(for: tagId) == full.recommendations(for: tagId))
        }
        #expect(people.recommendations(for: "tag-mom").flatMap(\.prechecked).isEmpty)
        #expect(try suggestion(people, ["r"]) == nil)
    }

    @Test("닮은 얼굴은 느슨한 기준까지 가까운 순서로 보이고, 기준 안이면서 헷갈리지 않는 얼굴만 미리 골라야 한다")
    func recommendationRules() throws {
        // 지민은 d와 같은 얼굴이라, d는 엄마와 기준 안(50도, 0.357)이어도 미리 고르지 않는다. a1과 d는 한 묶음이다.
        let people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("jimin", "photo-02", "tag-jimin", toward(3, 50)),
            face("a1", "photo-03", nil, toward(1, 20)), face("d", "photo-04", nil, toward(3, 50)),
            // b1만 기준 안(62도, 0.531)이다. b2(64도, 0.562)와 b3(66도, 0.593)은 느슨한 기준 안이라 고르지 않은 채 보인다.
            face("b1", "photo-05", nil, toward(2, 62)), face("b2", "photo-06", nil, toward(2, 64)),
            face("b3", "photo-07", nil, toward(2, 66)),
            // c는 b들과 한 묶음이지만 엄마와 70도(0.658)라 느슨한 기준(0.65)도 넘어 칸에서 빠진다.
            face("c", "photo-08", nil, toward(2, 70)),
        ])
        let shown = people.recommendations(for: "tag-mom")
        #expect(shown.map(\.face.faceIds) == [["a1", "d"], ["b1", "b2", "b3"]])
        #expect(shown.map(\.prechecked) == [["a1"], ["b1"]])
        #expect(!shown.flatMap(\.face.faceIds).contains("c"))
    }

    @Test("묶음에서 그 사람과 먼 얼굴은, 칸에서 빼야 한다")
    func farMembersLeftOut() throws {
        // f1, f2는 서로 50도라 한 묶음이지만, f2는 엄마와 80도다.
        let people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)),
            face("f1", "photo-02", nil, toward(1, 30)), face("f2", "photo-03", nil, toward(1, 80)),
        ])
        #expect(people.unknownFaces.map(\.faceIds) == [["f1", "f2"]])
        let shown = try #require(people.recommendations(for: "tag-mom").first)
        #expect(shown.face.faceIds == ["f1"])
        #expect(shown.face.photoIds == ["photo-02"])
    }

    @Test("숨긴 얼굴, 숨긴 사람, 휴지통 사진, 아니라고 한 얼굴, 벡터를 기다리는 중이면 추천하지 않아야 한다")
    func recommendationExclusions() throws {
        let faces = [
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("a", "photo-02", nil, toward(1, 10)),
            face("b", "photo-03", nil, toward(2, 10)),
        ]
        #expect(try people(faces).recommendations(for: "tag-mom").map(\.face.faceIds) == [["a", "b"]])

        let hiddenFace = DismissedSuggestion(kind: .hiddenFace, targetId: "a", dismissedAt: .now)
        #expect(try people(faces, dismissed: [hiddenFace]).recommendations(for: "tag-mom").map(\.face.faceIds) == [["b"]])
        let hiddenPerson = DismissedSuggestion(kind: .hiddenPerson, targetId: "tag-mom", dismissedAt: .now)
        #expect(try people(faces, dismissed: [hiddenPerson]).recommendations(for: "tag-mom").isEmpty)

        var rejected = try people(faces)
        rejected.apply(.rejectedSuggestion(["a"], "tag-mom", true))
        #expect(rejected.recommendations(for: "tag-mom").map(\.face.faceIds) == [["b"]])
        // 다른 사람을 아니라고 한 얼굴은 그대로 보인다.
        #expect(try people(faces, rejected: ["a": ["tag-jimin"]]).recommendations(for: "tag-mom").count == 1)

        var trashed = try people(faces)
        trashed.apply([.trashed(["photo-02"])])
        #expect(trashed.recommendations(for: "tag-mom").map(\.face.faceIds) == [["b"]])

        let waiting = faces + [Face(id: "late", photoId: "photo-04", tagId: "tag-jimin", embedding: nil, hasEmbedding: true)]
        var arriving = try people(waiting)
        #expect(arriving.recommendations(for: "tag-mom").isEmpty)
        arriving.apply(.faces(["a"], "tag-mom"))
        let none = arriving.takeNearbyWork()
        #expect(none == nil)
    }

    @Test("여러 묶음에서 고른 얼굴을 넣을 때, 고른 얼굴과 그 사진만 사진 순서로 넣어야 한다")
    func pickedAcrossClusters() throws {
        let people = try people([
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("a1", "photo-02", nil, toward(1, 10)),
            face("a2", "photo-03", nil, toward(1, 12)), face("b1", "photo-04", nil, toward(2, 60)),
        ])
        let face = people.unknownFace(of: ["a1", "b1"])
        #expect(face.faceIds == ["a1", "b1"])
        let order = people.photos.map(\.id)
        #expect(face.photoIds == ["photo-02", "photo-04"].sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! })
    }

    @Test("아니에요를 되돌릴 때, 이번에 새로 적은 얼굴만 거두고 전부터 아니라고 했던 얼굴은 남겨야 한다")
    func undoRejectionKeepsEarlier() async throws {
        let suiteName = "SimilarFacesTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suiteName) }
        let rejections = NameSuggestionRejections(suiteName: suiteName)
        rejections.insert("tag-mom", for: ["a"])
        var library = try MockLibrary.load()
        library.faces = [
            face("mom", "photo-01", "tag-mom", toward(1, 0)), face("a", "photo-02", nil, toward(1, 10)),
            face("b", "photo-03", nil, toward(2, 10)), face("c", "photo-04", nil, toward(3, 10)),
        ]
        let repository = MockPhotoRepository(library: library)
        let model = PeopleModel(repository: repository, editor: PhotoEditor(repository: repository), rejections: rejections)
        await model.loader.load()
        let shown = { Set(model.loader.value?.recommendations(for: "tag-mom").flatMap(\.face.faceIds) ?? []) }
        #expect(shown() == ["b", "c"])

        // 묶음의 "아니에요"처럼 전부터 아니라고 한 a까지 함께 눌렀다.
        model.rejectSuggestion("tag-mom", for: ["a", "b", "c"])
        #expect(shown().isEmpty)
        #expect(model.lastRejection?.faceIds == ["b", "c"])
        #expect(model.lastRejection?.message == "2개를 아니라고 했어요")

        model.undoRejection()
        #expect(model.lastRejection == nil)
        #expect(shown() == ["b", "c"])
        #expect(rejections.all == ["a": ["tag-mom"]])

        // 이미 모두 아니라고 한 얼굴이면 되돌릴 것이 없어 알리지 않고, 앞의 알림도 지우지 않는다.
        model.rejectSuggestion("tag-mom", for: ["a"])
        #expect(model.lastRejection == nil)
        model.rejectSuggestion("tag-mom", for: ["b"])
        model.rejectSuggestion("tag-mom", for: ["a"])
        #expect(model.lastRejection?.faceIds == ["b"])
        model.undoRejection()
        // 알림이 사라져도 그 뒤에 새로 누른 것은 남긴다.
        model.rejectSuggestion("tag-mom", for: ["b"])
        let first = try #require(model.lastRejection)
        model.rejectSuggestion("tag-mom", for: ["c"])
        model.expireRejection(first)
        #expect(model.lastRejection?.faceIds == ["c"])
    }

    /// 얼굴 6,000개 중 이름 붙은 얼굴 1,000개(512차원)에서 재는 시간. 단위 시험은 최적화하지 않은 Debug 빌드라 폰의 앱보다 느리다.
    /// 처음 읽을 때 전체를 재는 것과 이름 하나를 붙인 뒤 다시 재는 것은 메인 액터 밖에서, 추천 목록은 화면을 그릴 때 메인 액터에서 한다.
    @Test("얼굴 6천 개, 이름 붙은 얼굴 1천 개일 때, 다시 재는 것과 추천 목록이 화면을 멈추지 않을 만큼 빨라야 한다")
    func timing() throws {
        var random = SystemRandomNumberGenerator()
        let dimension = 512
        func unit(_ vector: [Double]) -> [Double] {
            let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
            return vector.map { $0 / norm }
        }
        // 사람 200명. 한 사람의 얼굴은 그 사람의 벡터에 흔들림을 더해 서로 0.4쯤 떨어지고, 다른 사람과는 1쯤 떨어진다.
        let centers = (0..<200).map { _ in unit((0..<dimension).map { _ in Double.random(in: -1...1, using: &random) }) }
        let photos = try MockLibrary.load().photos.map(\.id)
        let faces = (0..<6_000).map { index in
            let person = index % centers.count
            let embedding = unit(centers[person].map { $0 + Double.random(in: -0.06...0.06, using: &random) })
            // 번호 5,000부터 1,000개에 이름이 있다. 사람마다 다섯 개쯤이고, 짝수 번째 사람은 엄마, 홀수 번째는 지민으로 붙였다.
            let tagId: Chaenpics.Tag.ID? = index < 5_000 ? nil : (person % 2 == 0 ? "tag-mom" : "tag-jimin")
            return face("face-\(index)", photos[index % photos.count], tagId, embedding.map { ($0 * 10_000).rounded() / 10_000 })
        }
        let clock = ContinuousClock()

        let unknown = faces.filter { $0.tagId == nil }
        let named = faces.filter { $0.tagId != nil }
        let full = clock.measure { _ = NameSuggester.nearby(unknown: unknown, named: named) }

        var people = try people(faces)
        let ids = Set(people.unknownFaces.prefix(5).flatMap(\.faceIds))
        people.apply(.faces(ids, "tag-mom"))
        let workTaken = people.takeNearbyWork()
        let work = try #require(workTaken)
        let nearby = try #require(people.nearby(for: work))
        var result: NearbyResult?
        let naming = clock.measure { result = work.measure(onto: nearby) }
        people.apply(try #require(result))

        people.apply(.faces(ids, nil))
        let undoTaken = people.takeNearbyWork()
        let undo = try #require(undoTaken)
        let undoNearby = try #require(people.nearby(for: undo))
        let undoing = clock.measure { _ = undo.measure(onto: undoNearby) }

        let listing = clock.measure { _ = people.recommendations(for: "tag-jimin") }
        // 잰 값은 결과 묶음(xcresult)의 첨부로 남긴다. 단위 테스트의 print는 결과에 남지 않는다.
        Attachment.record(
            "얼굴 6,000 / 이름 1,000: 전체 \(full), 이름 붙이기 뒤 \(naming), 되돌리기 뒤 \(undoing), 추천 목록 \(listing)",
            named: "timing.txt"
        )
        #expect(naming < .seconds(5))
        #expect(undoing < .seconds(5))
        // 화면을 그릴 때마다 부른다. 한 프레임(16ms)을 넘지 않게 한다.
        #expect(listing < .milliseconds(100))
    }
}
