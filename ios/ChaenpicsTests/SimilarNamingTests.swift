import Foundation
import Testing
@testable import Chaenpics

/// 확인 화면 없이 버튼의 장 수가 곧 확인인 자리에서, 사용자가 본 적 없는 얼굴에 이름이 붙을 틈을 막는다.
@MainActor
struct SimilarNamingTests {
    private func recommendation(_ ids: [Face.ID], prechecked: Set<Face.ID>) -> FaceRecommendation {
        FaceRecommendation(
            face: UnknownFace(members: ids.map { .init(id: $0, photoId: "photo-\($0)", box: nil) }), distance: 0.3, prechecked: prechecked
        )
    }

    // MARK: 미리 고르기

    @Test("다시 재는 중에 처음 보인 얼굴은 미리 고르지 않고, 재기가 끝나면 고르며 고른 것이 바뀌었다고 알려야 한다")
    func freshFaceDuringRemeasure() {
        var picks = SimilarFacePicks([recommendation(["a"], prechecked: ["a"])])
        let changed = picks.sync([recommendation(["a", "b"], prechecked: ["a", "b"])], isRemeasuring: true)
        #expect(!changed)
        #expect(picks.picked == ["a"])
        let measured = picks.sync([recommendation(["a", "b"], prechecked: ["a", "b"])], isRemeasuring: false)
        #expect(measured)
        #expect(picks.picked == ["a", "b"])
    }

    @Test("사용자가 뺀 얼굴은 추천이 바뀌어도 다시 고르지 않아야 한다")
    func userRemovedStaysOut() {
        var picks = SimilarFacePicks([recommendation(["a", "b"], prechecked: ["a", "b"])])
        picks.userSet(["a"])
        let changed = picks.sync([recommendation(["a", "b", "c"], prechecked: ["a", "b"])], isRemeasuring: false)
        #expect(picks.picked == ["a"])
        #expect(!changed)
    }

    @Test("앱이 미리 고른 얼굴이 헷갈리게 되면 빠지고, 고른 것이 바뀌었다고 알려야 한다")
    func unclearAutoPickLeaves() {
        var picks = SimilarFacePicks([recommendation(["a", "b"], prechecked: ["a", "b"])])
        let changed = picks.sync([recommendation(["a", "b"], prechecked: ["a"])], isRemeasuring: false)
        #expect(changed)
        #expect(picks.picked == ["a"])
        #expect(picks.autoPicked == ["a"])
    }

    // MARK: 버튼 끄기

    @Test("다시 재는 동안은 이름 붙이기 버튼을 꺼야 한다")
    func lockedWhileRemeasuring() {
        let lock = SimilarNamingLock()
        #expect(!lock.canName(isRemeasuring: true))
        #expect(lock.canName(isRemeasuring: false))
    }

    @Test("앱이 고른 것을 바꾼 직후 잠그고, 기다린 뒤 풀되 그사이 새로 걸린 잠금은 남겨야 한다")
    func lockedRightAfterAppChange() {
        let start = ContinuousClock.now
        let lock = SimilarNamingLock()
        lock.appChanged(at: start)
        let first = try? #require(lock.settlesAt)
        #expect(first == start + SimilarNamingLock.settleTime)
        #expect(!lock.canName(isRemeasuring: false))
        // 기다리는 사이 또 바뀌었다. 앞의 타이머가 깨어나도 새 잠금은 풀리지 않는다.
        lock.appChanged(at: start + .milliseconds(400))
        if let first { lock.settle(first) }
        #expect(!lock.canName(isRemeasuring: false))
        // 새 잠금의 타이머가 깨어나면 시각을 다시 재지 않고 푼다.
        if let second = lock.settlesAt { lock.settle(second) }
        #expect(lock.canName(isRemeasuring: false))
    }

    @Test("거절된 뒤 다시 읽는 동안 이름 붙이기와 아니에요를 끄고, 읽기가 끝나면 풀고 다시 확인하라는 글을 지워야 한다")
    func lockedWhileReloadingAfterOutdated() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        _ = await form.save(.existing("mom"), faces: ["a"]) { _, _ in throw PhotoRepositoryError.facesChanged }
        #expect(form.step == .outdated && form.saving.errorMessage != nil)

        let lock = SimilarNamingLock()
        var seenWhileReading: (name: Bool, reject: Bool)?
        await lock.reloadAfterOutdated(form) {
            seenWhileReading = (lock.canName(isRemeasuring: false), lock.canReject)
            return true
        }
        #expect(seenWhileReading.map { !$0.name && !$0.reject } == true)
        #expect(lock.canName(isRemeasuring: false) && lock.canReject)
        #expect(form.step != .outdated)
        #expect(form.saving.errorMessage == nil)
    }

    @Test("거절된 뒤 다시 읽지 못했을 때, 잠금은 풀되 다시 불러오지 못했다고 알리고 거절된 얼굴로 다시 고르게 두지 않아야 한다")
    func reloadFailureIsTold() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        _ = await form.save(.existing("mom"), faces: ["a"]) { _, _ in throw PhotoRepositoryError.facesChanged }
        let lock = SimilarNamingLock()
        await lock.reloadAfterOutdated(form) { false }
        #expect(lock.canName(isRemeasuring: false) && lock.canReject)
        #expect(form.step == .outdated)
        #expect(form.saving.errorMessage == NamingForm.reloadFailedMessage)
    }

    @Test("저장했는데 그 사람이 합쳐졌다는 답 뒤에는, 다시 읽어도 그 알림이 남고 다시 고르게 되지 않아야 한다")
    func savedButMergedStays() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        _ = await form.save(.existing("mom"), faces: ["a"]) { _, _ in throw PhotoRepositoryError.savedButPersonMerged }
        let message = form.saving.errorMessage
        #expect(message?.hasPrefix("저장했어요") == true)
        await SimilarNamingLock().reloadAfterOutdated(form) { true }
        #expect(form.step == .outdated)
        #expect(form.saving.errorMessage == message)
    }

    @Test("서버가 분명히 거절한 실패 뒤에는, 저장되지 않은 것이라 고르기를 잠그지 않아야 한다", arguments: [
        PhotoRepositoryError.photoNotFound("p"), .invalidRequest, .changeIdReused,
    ])
    func refusedDoesNotLock(_ error: PhotoRepositoryError) async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        #expect(!(await form.save(.existing("mom"), faces: ["a", "b"]) { _, _ in throw error }))
        #expect(form.unanswered == nil)
        // 얼굴을 바꾼 새 요청을 막지 않는다.
        #expect(await form.save(.existing("mom"), faces: ["a"]) { _, _ in })
    }

    // MARK: 답을 모르는 실패

    private struct Lost: Error {}

    /// 보낸 요청을 적는다.
    private final class Sent {
        var requests: [(PersonName, PhotoChange.ID)] = []
    }

    @Test("저장됐는지 모르는 실패 뒤에는 얼굴을 바꾼 새 요청을 보내지 않고, 같은 요청만 같은 id로 다시 보내야 한다")
    func unansweredAllowsOnlySameRequest() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        let sent = Sent()
        var fails = true
        let store: NamingForm.Store = { name, changeId in
            sent.requests.append((name, changeId))
            if fails { throw Lost() }
        }
        #expect(!(await form.save(.existing("mom"), faces: ["a", "b"], with: store)))
        #expect(form.unanswered?.faces == ["a", "b"])

        // 얼굴을 바꾼 요청은 보내지 않고, 조용히 막지 않고 까닭을 알린다.
        #expect(!(await form.save(.existing("mom"), faces: ["a"], with: store)))
        #expect(sent.requests.count == 1)
        #expect(form.saving.errorMessage == NamingForm.unansweredMessage)

        // 보내기 전에 멈춘 실패는 앞의 요청이 저장됐는지 모르는 채라 남긴다.
        let pending: NamingForm.Store = { _, _ in throw PhotoRepositoryError.pendingChangeNotSent([]) }
        #expect(!(await form.save(.existing("mom"), faces: ["a", "b"], with: pending)))
        #expect(form.unanswered?.faces == ["a", "b"])

        fails = false
        #expect(await form.retry())
        #expect(sent.requests.count == 2)
        #expect(sent.requests[1].1 == sent.requests[0].1)
        #expect(form.unanswered == nil)
    }

    @Test("답을 모르는 실패 뒤 다시 시도가 서버에 분명히 거절되면, 잠금이 풀려 다른 얼굴로 다시 고를 수 있어야 한다")
    func refusedRetryUnlocks() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        #expect(!(await form.save(.existing("mom"), faces: ["a", "b"]) { _, _ in throw Lost() }))
        #expect(form.unanswered != nil)
        // 같은 요청을 같은 id로 다시 보냈더니, 그사이 사진이 지워져 서버가 받지 않았다.
        let refused: NamingForm.Store = { _, _ in throw PhotoRepositoryError.photoNotFound("p") }
        #expect(!(await form.save(.existing("mom"), faces: ["a", "b"], with: refused)))
        #expect(form.unanswered == nil)
        #expect(await form.save(.existing("mom"), faces: ["a"]) { _, _ in })
    }

    @Test("확인이 필요하다고 거절되면 받지 않은 것이 확실해 잠그지 않고, 시트를 다시 확인할 단계로 보내야 한다")
    func confirmationRequiredIsAnswered() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        let saved = await form.save(.existing("mom"), faces: ["a"]) { _, _ in throw PhotoRepositoryError.confirmationRequired(targetCount: 2) }
        #expect(!saved)
        #expect(form.unanswered == nil)
        #expect(form.step == .outdated)
    }

    @Test("반려동물 추가처럼 얼굴이 없는 요청은 답을 모르는 실패 뒤에도 고친 이름으로 보내야 한다")
    func noFaceRequestSendsNewName() async {
        let form = NamingForm(subject: .newPet)
        let sent = Sent()
        let store: NamingForm.Store = { name, changeId in
            sent.requests.append((name, changeId))
            if sent.requests.count == 1 { throw Lost() }
        }
        #expect(!(await form.save(.new("콩이"), with: store)))
        #expect(form.unanswered == nil)
        #expect(await form.save(.new("콩이2"), with: store))
        #expect(sent.requests.map(\.0) == [.new("콩이"), .new("콩이2")])
    }

    @Test("이름 바꾸기에서 같은 이름이 있어 같은 사람으로 합칠 때도, 앞의 답 모르는 실패가 조용히 막지 않아야 한다")
    func mergeAfterUnknownFailureSends() async throws {
        let tags = try MockLibrary.load().tags.filter { $0.kind == .person }
        let (person, other) = (try #require(tags.first), try #require(tags.dropFirst().first))
        let form = NamingForm(subject: .person(person), name: other.name)
        let sent = Sent()
        let store: NamingForm.Store = { name, changeId in
            sent.requests.append((name, changeId))
            if sent.requests.count == 1 { throw Lost() }
        }
        #expect(!(await form.save(.new("다른 이름"), with: store)))
        #expect(form.submit(among: tags) == nil)
        form.confirmSamePerson()
        #expect(await form.save(.existing(other.id), with: store))
        #expect(sent.requests.last?.0 == .existing(other.id))
    }

    /// 서버는 저장했지만 답을 받지 못한 것처럼, 첫 요청은 저장소에 보낸 뒤 실패로 끝낸다.
    @Test("답을 받지 못한 얼굴 이름 붙이기를 같은 id로 다시 보내면 한 번만 붙고, 되돌리면 모두 떨어져야 한다")
    func retryEndsInSaveAndUndo() async throws {
        var library = try MockLibrary.load()
        let photo = try #require(library.photos.first { $0.deletedAt == nil }?.id)
        library.faces = [Face(id: "u1", photoId: photo, tagId: nil, embedding: [1, 0], bbox: FaceBox(x: 0, y: 0, width: 0.2, height: 0.2))]
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let suite = "SimilarNamingTests.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: suite) }
        let model = PeopleModel(repository: repository, editor: editor, rejections: NameSuggestionRejections(suiteName: suite))
        await model.loader.load()
        let face = try #require(model.loader.value?.unknownFaces.first { $0.faceIds == ["u1"] })
        let tag = try #require(model.loader.value?.tags.first { $0.kind == .person })

        let form = NamingForm(subject: .face(face))
        var lost = true
        let store: NamingForm.Store = { name, changeId in
            if lost {
                lost = false
                _ = try await repository.nameFaces(face.faceIds, as: name, confirmedCount: 1, changeId: changeId)
                throw Lost()
            }
            try await model.save(.face(face), as: name, confirmedCount: 1, changeId: changeId)
        }
        #expect(!(await form.save(.existing(tag.id), faces: face.faceIds, confirmedCount: 1, with: store)))
        #expect(form.unanswered?.confirmedCount == 1)
        #expect(await form.retry())
        let change = try #require(editor.personChanges.last)
        #expect(change.faceIds == ["u1"] && change.tag.id == tag.id)
        #expect(try await repository.faces().first { $0.id == "u1" }?.tagId == tag.id)

        try await model.undo(change)
        #expect(try await repository.faces().first { $0.id == "u1" }?.tagId == nil)
    }
}
