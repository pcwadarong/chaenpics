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
        #expect(lock.isLocked(isRemeasuring: true, loadedCount: 0))
        #expect(!lock.isLocked(isRemeasuring: false, loadedCount: 0))
    }

    @Test("앱이 고른 것을 바꾼 직후 0.5초 동안 버튼을 끄고, 그 사이 또 바뀌면 다시 0.5초를 세야 한다")
    func lockedRightAfterAppChange() {
        let start = ContinuousClock.now
        var lock = SimilarNamingLock()
        lock.appChanged(at: start)
        lock.settle(at: start + .milliseconds(300))
        #expect(lock.isLocked(isRemeasuring: false, loadedCount: 0))
        lock.appChanged(at: start + .milliseconds(400))
        lock.settle(at: start + .milliseconds(600))
        #expect(lock.isLocked(isRemeasuring: false, loadedCount: 0))
        lock.settle(at: start + .milliseconds(900))
        #expect(!lock.isLocked(isRemeasuring: false, loadedCount: 0))
    }

    @Test("그사이 달라졌다고 거절되면 다시 읽은 목록이 올 때까지 버튼을 꺼야 한다")
    func lockedUntilReloaded() {
        var lock = SimilarNamingLock()
        lock.waitForReload(after: 3)
        #expect(lock.isLocked(isRemeasuring: false, loadedCount: 3))
        #expect(!lock.isLocked(isRemeasuring: false, loadedCount: 4))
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

        // 얼굴을 바꾼 요청은 보내지 않는다.
        #expect(!(await form.save(.existing("mom"), faces: ["a"], with: store)))
        #expect(sent.requests.count == 1)

        fails = false
        #expect(await form.retry())
        #expect(sent.requests.count == 2)
        #expect(sent.requests[1].1 == sent.requests[0].1)
        #expect(form.unanswered == nil)
    }

    @Test("확인이 필요하다고 거절되면 받지 않은 것이 확실해 잠그지 않고, 시트를 다시 확인할 단계로 보내야 한다")
    func confirmationRequiredIsAnswered() async {
        let form = NamingForm(subject: .face(UnknownFace(members: [])))
        let saved = await form.save(.existing("mom"), faces: ["a"]) { _, _ in throw PhotoRepositoryError.confirmationRequired(targetCount: 2) }
        #expect(!saved)
        #expect(form.unanswered == nil)
        #expect(form.step == .outdated)
    }
}
