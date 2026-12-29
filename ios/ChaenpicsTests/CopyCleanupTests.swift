import Foundation
import Testing
@testable import Chaenpics

private let today = try! Date("2026-12-21T03:00:00Z", strategy: .iso8601)
/// 목데이터의 사본 짝(`library.json`의 `copy_pairs`). 두 장짜리 묶음과, 가운데를 거쳐 이어진 세 장짜리 묶음이다.
private let pairGroup = CleanupItem.ID(kind: .copyPair, targetId: "photo-28 photo-58")
private let chainGroup = CleanupItem.ID(kind: .copyPair, targetId: "photo-02 photo-19")
private let chainEnd = CleanupItem.ID(kind: .copyPair, targetId: "photo-19 photo-56")

private extension MockLibrary {
    func copyContents(_ copies: CopyGroups?, dismissed: [CleanupItem.ID] = []) -> CleanupContents {
        CleanupContents(
            photos: photos.filter { $0.deletedAt == nil }, folders: folders, similarMembers: similarMembers,
            dismissed: dismissed.map { DismissedCleanupItem(id: $0, dismissedAt: today) },
            copies: copies, inboxId: "folder-inbox", readAt: today
        )
    }

    var copies: CopyGroups { CopyGroups(pairs: copyPairs, truncated: false) }

    func photo(_ id: Photo.ID) throws -> Photo { try #require(photos.first { $0.id == id }) }
}

private extension CleanupContents {
    func copyItem(_ id: CleanupItem.ID) throws -> CleanupItem { try #require(items(.copyPair).first { $0.id == id }) }
}

/// 짝을 묶음으로 잇고, 원본 같은 한 장을 고르고, 지우거나 다시 추천 안 함으로 한 짝을 빼는지.
struct CopyCleanupContentsTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    @Test("짝이 이어지면 한 묶음이고, 찍은 때 순이며, 원본 같은 한 장을 뺀 용량만 아낄 수 있어야 한다")
    func connectsPairs() throws {
        let contents = library.copyContents(library.copies)
        #expect(Set(contents.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])

        let chain = try contents.copyItem(chainGroup)
        #expect(chain.photos.map(\.id) == ["photo-56", "photo-19", "photo-02"])
        #expect(chain.copyPairIds == [chainGroup, chainEnd])
        #expect(chain.hasIndirectCopies && chain.isGroup && !chain.isRawPair)
        #expect(chain.likelyOriginal?.id == "photo-56")
        #expect(chain.cells.map(\.id) == chain.photos.map(\.id))

        let pair = try contents.copyItem(pairGroup)
        #expect(!pair.hasIndirectCopies && pair.likelyOriginal?.id == "photo-58")
        #expect(try pair.bytes == library.photo("photo-28").bytes)
        // 사본은 다른 분류와 겹치지 않아 그만큼 더해진다.
        #expect(contents.totalBytes == library.copyContents(nil).totalBytes + pair.bytes + chain.bytes)
    }

    @Test("해상도, 촬영 정보, 크기가 모두 같은 사진이 있을 때, 원본 같음을 붙이지 않아야 한다")
    func noOriginalWhenTied() throws {
        var library = library
        let index = try #require(library.photos.firstIndex { $0.id == "photo-28" })
        library.photos[index] = try library.photos[index].changing(id: "photo-28", ["bytes": try library.photo("photo-58").bytes])
        let pair = try library.copyContents(library.copies).copyItem(pairGroup)
        #expect(pair.likelyOriginal == nil)
        // 그래도 한 장은 남긴다고 보고 센다.
        #expect(try pair.bytes == library.photo("photo-28").bytes)
    }

    @MainActor @Test("서버가 사본을 모르면 분류가 없고, 다 잇지 못했으면 묶음이 없어도 분류가 보여야 한다")
    func hiddenOrTruncated() {
        let unknown = library.copyContents(nil)
        #expect(!unknown.hasCopyGroups && unknown.items(.copyPair).isEmpty)
        #expect(!CleanupModel.visibleKinds([:]).contains(.copyPair))

        let truncated = library.copyContents(CopyGroups(pairs: [], truncated: true))
        #expect(truncated.isCopyListTruncated && truncated.items(.copyPair).isEmpty)
        #expect(CleanupModel.visibleKinds([:], isCopyListTruncated: true) == [.copyPair])
    }

    @Test("가운데 사진을 지우면 묶음이 갈라지고, 짝이 남지 않은 쪽은 없어져야 한다")
    func removingMiddleSplits() throws {
        let ids = ["photo-01", "photo-06", "photo-28", "photo-08", "photo-09"]
        let pairs = zip(ids, ids.dropFirst()).map { CopyPair($0, $1, distance: 0, method: 1) }
        let item = try #require(library.copyContents(CopyGroups(pairs: pairs, truncated: false)).items(.copyPair).first)
        #expect(item.photos.count == 5)

        let split = item.removingCopies(["photo-28"])
        #expect(Set(split.map { Set($0.photos.map(\.id)) }) == [["photo-01", "photo-06"], ["photo-08", "photo-09"]])
        #expect(item.removingCopies(["photo-06", "photo-08"]).isEmpty)
    }

    @Test("다시 추천 안 함으로 한 짝은 보이지 않고 모아 보는 목록에 묶음으로 나오며, 되돌리면 바로 다시 보여야 한다")
    func dismissedPairsMoveAndReturn() throws {
        var contents = library.copyContents(library.copies, dismissed: [chainGroup, chainEnd])
        #expect(contents.items(.copyPair).map(\.id) == [pairGroup])
        let dismissed = try #require(contents.dismissedItems.first { $0.isCopyGroup })
        #expect(dismissed.id == chainGroup && dismissed.photos.count == 3)
        #expect(dismissed.id.kind.title == "똑같아 보이는 사진")
        // 묶음의 짝 모두를 지우고, 항목의 id가 맨 뒤다.
        #expect(contents.dismissalIds(restoring: chainGroup) == [chainEnd, chainGroup])
        #expect(contents.dismissalIds(dismissing: pairGroup) == [pairGroup])

        contents.setDismissed(chainEnd, at: nil)
        contents.setDismissed(chainGroup, at: nil)
        #expect(Set(contents.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
        #expect(contents.dismissedItems.allSatisfy { !$0.isCopyGroup })
    }

    @Test("서버가 모르는 짝이라도 다시 추천 안 함 기록이 있으면 모아 보는 목록에 나와야 한다")
    func dismissedOnlyPairs() {
        let contents = library.copyContents(CopyGroups(pairs: [], truncated: false), dismissed: [pairGroup])
        #expect(contents.dismissedItems.map(\.id) == [pairGroup])
        #expect(contents.items(.copyPair).isEmpty)
    }

    @Test("짝의 이름은 작은 id가 앞인 두 id여야 하고, 모양이 다르면 읽지 않아야 한다")
    func pairNames() {
        #expect(CopyPair("b", "a", distance: 0, method: 1).targetId == "a b")
        #expect(CopyPair.photoIds(in: "a b").map { [$0.0, $0.1] } == ["a", "b"])
        #expect(CopyPair.photoIds(in: "b a") == nil && CopyPair.photoIds(in: "a") == nil && CopyPair.photoIds(in: "a b c") == nil)
    }
}

/// 고르기, 지우기와 되돌리기, 다시 추천 안 함을 모델로 한다.
@MainActor
struct CopyCleanupModelTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    private func open(_ repository: any PhotoRepository) async -> (model: CleanupModel, editor: PhotoEditor) {
        let editor = PhotoEditor(repository: repository)
        let model = CleanupModel(repository: repository, editor: editor, now: { today })
        await model.loader.load()
        return (model, editor)
    }

    @Test("묶음 하나를 다시 추천 안 함으로 하면 짝을 모두 보내고, 되돌리면 모두 지워 바로 돌아와야 한다")
    func dismissesAllPairs() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        await screen.model.setDismissed(true, [chainGroup])
        #expect(Set(try await repository.dismissedCleanupItems().map(\.id)) == [chainGroup, chainEnd])
        #expect(screen.model.items(.copyPair).map(\.id) == [pairGroup])
        #expect(screen.model.dismissedItems.map(\.id) == [chainGroup])

        let reopened = await open(repository)
        #expect(reopened.model.items(.copyPair).map(\.id) == [pairGroup])

        await reopened.model.setDismissed(false, [chainGroup])
        #expect(try await repository.dismissedCleanupItems().isEmpty)
        #expect(Set(reopened.model.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
        #expect(reopened.model.dismissedItems.isEmpty)
    }

    @Test("짝 하나만 저장하지 못했을 때, 저장한 짝을 되돌려 묶음이 반쪽으로 남지 않고 실패를 알려야 한다")
    func partialDismissalRollsBack() async throws {
        let base = MockPhotoRepository(library: library)
        // 첫 짝은 저장되고 둘째에서 실패한다. 셋째 요청이 첫 짝을 되돌린다.
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 2 ? .fail : .normal }))
        await screen.model.setDismissed(true, [chainGroup])
        #expect(try await base.dismissedCleanupItems().isEmpty)
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
        #expect(screen.model.failureMessage == "다시 추천 안 함 1개를 저장하지 못했어요")

        screen.model.retry()
        try await waitUntil { screen.model.dismissedItems.map(\.id) == [chainGroup] }
        #expect(Set(try await base.dismissedCleanupItems().map(\.id)) == [chainGroup, chainEnd])
    }

    @Test("서버가 사본 주소를 모를 때(404), 실패 없이 읽고 분류만 없어야 한다")
    func unknownRouteHidesKind() async throws {
        var trouble = MockPhotoRepository.Trouble()
        trouble.hasNoCopyGroups = true
        let screen = await open(MockPhotoRepository(library: library, trouble: trouble))
        #expect(screen.model.loader.value != nil)
        #expect(!CleanupModel.visibleKinds(screen.model.itemsByKind).contains(.copyPair))
        #expect(screen.model.items(.similarGroup).count == 1)
    }

    @Test("서버에 닿지 못할 때, 읽어 둔 묶음은 그대로 보이고 읽은 적이 없으면 분류만 없어야 한다")
    func offlineKeepsLastGroups() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let screen = await open(repository)
        #expect(screen.model.items(.copyPair).count == 2)

        await repository.copyGroupsServer.set(unreachable: true)
        await screen.model.loader.load()
        #expect(screen.model.items(.copyPair).count == 2 && !screen.model.loader.isReloadFailed)

        let fresh = await open(repository)
        #expect(fresh.model.loader.value != nil && fresh.model.items(.copyPair).isEmpty)
    }

    @Test("한 장만 골라 지우면 묶음이 빠지고 용량이 줄며, 되돌리면 묶음과 용량이 처음과 같아야 한다")
    func trashOneAndUndo() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let before = try #require(screen.model.totalBytes)
        let items = screen.model.items(.copyPair)
        let pair = try #require(items.first { $0.id == pairGroup })

        var selection = CleanupSelection()
        selection.toggle("photo-28", of: pair)
        #expect(selection.movablePhotos(in: items).map(\.id) == ["photo-28"])
        let target = try #require(selection.trashTarget(in: items))
        #expect(target.photos.map(\.id) == ["photo-28"] && target.keptGroups.isEmpty)
        #expect(target.trashMessage == "사진 1장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")

        #expect(await BatchForm(target: target, editor: screen.editor).save())
        screen.model.loader.applySavedEdits()
        #expect(screen.model.items(.copyPair).map(\.id) == [chainGroup])
        #expect(screen.model.totalBytes == before - pair.bytes)

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
        #expect(screen.model.totalBytes == before)
    }

    @Test("묶음의 칸을 모두 고르면, 확인 창이 이 묶음에 남는 사진이 없다고 알려야 한다")
    func wholeGroupWarns() throws {
        let items = library.copyContents(library.copies).items(.copyPair)
        let pair = try #require(items.first { $0.id == pairGroup })
        let chain = try #require(items.first { $0.id == chainGroup })
        var selection = CleanupSelection()
        selection.toggle("photo-28", of: pair)
        selection.toggle("photo-58", of: pair)
        #expect(try #require(selection.trashTarget(in: items)).trashMessage == "사진 2장을 휴지통으로 보내요. 이 묶음에는 남는 사진이 없어요.")

        selection.toggle("photo-19", of: chain)
        #expect(try #require(selection.trashTarget(in: items)).trashMessage == "사진 3장을 휴지통으로 보내요. 묶음 1개에는 남는 사진이 없어요.")
        // 다시 추천 안 함은 한 칸만 골라도 묶음 전체다.
        #expect(Set(selection.itemIds(in: items)) == [pairGroup, chainGroup])
    }
}

/// `GET /copy-groups`를 읽는다.
struct CopyGroupsHTTPTests {
    @Test("서버가 주소를 모를 때(404) nil이고, 답하면 묶음의 짝을 모두 펼쳐 받아야 한다")
    func readsGroups() async throws {
        let missing = FakeServer.start { _ in .json(404, #"{"error":"route_not_found"}"#) }
        #expect(try await makeRepository(host: missing).copyGroups() == nil)

        let host = FakeServer.start { _ in
            .json(200, #"""
            {"groups": [{"photo_ids": ["a", "b", "c"], "pairs": [
              {"photo_a": "a", "photo_b": "b", "method": 1, "distance": 0.002, "target_id": "a b"},
              {"photo_a": "b", "photo_b": "c", "method": 2, "distance": 0.004, "target_id": "b c"}
            ]}], "truncated": true}
            """#)
        }
        let groups = try #require(try await makeRepository(host: host).copyGroups())
        #expect(groups.pairs.map(\.targetId) == ["a b", "b c"] && groups.truncated)
        let query = try #require(FakeServer.requests(host).first?.url?.query())
        #expect(query == "min_method=1")
    }
}
