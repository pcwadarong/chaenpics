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

    /// `id` 뒤에 RAW 짝("{id}-raw")을 넣는다. 사본 짝에는 JPEG만 들어 있다.
    mutating func pairRaw(with id: Photo.ID) throws {
        let index = try #require(photos.firstIndex { $0.id == id })
        photos[index] = try photos[index].changing(id: id, ["bundleId": "bundle-\(id)"])
        let raw = try photos[index].changing(id: "\(id)-raw", ["mime": "image/x-adobe-dng", "fileName": "\(id)-raw.DNG", "bytes": 25_000_000])
        photos.insert(raw, at: index + 1)
    }
}

private extension CleanupContents {
    func copyItem(_ id: CleanupItem.ID) throws -> CleanupItem { try #require(items(.copyPair).first { $0.id == id }) }
}

/// 짝을 묶음으로 잇고, 아낄 용량을 세고, 지우거나 다시 추천 안 함으로 한 짝을 빼는지.
struct CopyCleanupContentsTests {
    private let library: MockLibrary

    init() throws { library = try .load() }

    @Test("짝이 이어지면 한 묶음이고, 찍은 때 순이며, 가장 큰 한 장을 뺀 용량만 아낄 수 있어야 한다")
    func connectsPairs() throws {
        let contents = library.copyContents(library.copies)
        #expect(Set(contents.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])

        let chain = try contents.copyItem(chainGroup)
        #expect(chain.photos.map(\.id) == ["photo-56", "photo-19", "photo-02"])
        #expect(chain.copyPairIds == [chainGroup, chainEnd])
        #expect(chain.hasIndirectCopies && chain.isGroup && !chain.isRawPair)
        // 가장 큰 photo-56을 남긴다고 본다.
        #expect(try chain.bytes == library.photo("photo-19").bytes + library.photo("photo-02").bytes)
        #expect(chain.cells.map(\.id) == chain.photos.map(\.id))

        let pair = try contents.copyItem(pairGroup)
        #expect(!pair.hasIndirectCopies)
        #expect(try pair.bytes == library.photo("photo-28").bytes)
        // 사본은 다른 분류와 겹치지 않아 그만큼 더해진다.
        #expect(contents.totalBytes == library.copyContents(nil).totalBytes + pair.bytes + chain.bytes)
    }

    @Test("가장 큰 사진이 둘일 때, 앞의 한 장만 남긴다고 보고 나머지는 세야 한다")
    func largestTied() throws {
        var library = library
        let index = try #require(library.photos.firstIndex { $0.id == "photo-28" })
        library.photos[index] = try library.photos[index].changing(id: "photo-28", ["bytes": try library.photo("photo-58").bytes])
        let pair = try library.copyContents(library.copies).copyItem(pairGroup)
        #expect(try pair.bytes == library.photo("photo-58").bytes)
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
        #expect(try contents.copyItem(pairGroup).dismissalIds == [pairGroup])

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

    @Test("고른 뒤 다시 읽어 묶음이 갈라지거나 합쳐져 id가 바뀌면, 그 묶음에서 고른 것은 버려야 한다")
    func regroupDropsPicks() throws {
        let items = library.copyContents(library.copies).items(.copyPair)
        var selection = CleanupSelection()
        selection.toggle("photo-28", of: try #require(items.first { $0.id == pairGroup }))
        selection.toggle("photo-56", of: try #require(items.first { $0.id == chainGroup }))
        selection.toggle("photo-02", of: try #require(items.first { $0.id == chainGroup }))

        // 02-19 짝이 빠져 세 장 묶음이 갈라졌다. 19-56은 새 id이고, 02는 어느 묶음에도 없다.
        let split = library.copyContents(CopyGroups(pairs: library.copyPairs.filter { $0.dismissalId != chainGroup }, truncated: false))
            .items(.copyPair)
        var afterSplit = selection
        afterSplit.limit(to: split)
        #expect(afterSplit.removablePhotos(in: split).map(\.id) == ["photo-28"])

        // 19-28 짝이 생겨 두 묶음이 하나로 합쳐졌다. 첫 짝이 같아 id가 남은 쪽의 칸만 남는다.
        let merged = library.copyContents(CopyGroups(pairs: library.copyPairs + [CopyPair("photo-19", "photo-28", distance: 0, method: 1)], truncated: false))
            .items(.copyPair)
        #expect(merged.map(\.id) == [chainGroup])
        var afterMerge = selection
        afterMerge.limit(to: merged)
        #expect(Set(afterMerge.removablePhotos(in: merged).map(\.id)) == ["photo-56", "photo-02"])
        #expect(try #require(afterMerge.trashTarget(in: merged)).photos.count == 2)
    }

    @Test("RAW 짝이 있는 사진을 고르면, 지우기와 옮기기가 그 짝까지 두 장이고 고르지 않은 칸은 두어야 한다")
    func rawSiblingsAndMove() throws {
        var library = library
        try library.pairRaw(with: "photo-19")
        let items = library.copyContents(library.copies).items(.copyPair)
        let chain = try #require(items.first { $0.id == chainGroup })
        // RAW는 사본 짝이 아니라 칸이 아니다. 아낄 용량에는 남길 한 장이 아니니 더한다.
        #expect(chain.cells.map(\.id) == ["photo-56", "photo-19", "photo-02"])
        #expect(try chain.bytes == library.photo("photo-19").bytes + library.photo("photo-19-raw").bytes + library.photo("photo-02").bytes)

        var selection = CleanupSelection()
        selection.toggle("photo-19", of: chain)
        let target = try #require(selection.trashTarget(in: items))
        #expect(Set(target.photos.map(\.id)) == ["photo-19", "photo-19-raw"])
        #expect(target.trashMessage.hasPrefix("사진 2장을"))
        #expect(Set(selection.movablePhotos(in: items).map(\.id)) == ["photo-19", "photo-19-raw"])

        // 고르지 않은 칸(photo-02, photo-56)은 옮기지 않는다.
        selection.toggle("photo-02", of: chain)
        #expect(Set(selection.movablePhotos(in: items).map(\.id)) == ["photo-19", "photo-19-raw", "photo-02"])
    }

    @Test("한 RAW 묶음의 두 장이 서로 다른 사본 묶음에 들고 둘 다 고르면, 대상에 한 번씩만 들고 장 수와 용량도 한 번만 세야 한다")
    func bundleAcrossGroups() throws {
        // photo-28(두 장 묶음)과 photo-19(세 장 묶음)를 한 RAW 묶음으로 둔다. 각 묶음에서 다른 쪽은 함께 가는 짝이다.
        var library = library
        for id in ["photo-28", "photo-19"] {
            let index = try #require(library.photos.firstIndex { $0.id == id })
            library.photos[index] = try library.photos[index].changing(id: id, ["bundleId": "bundle-28"])
        }
        let items = library.copyContents(library.copies).items(.copyPair)
        var selection = CleanupSelection()
        selection.toggle("photo-28", of: try #require(items.first { $0.id == pairGroup }))
        selection.toggle("photo-19", of: try #require(items.first { $0.id == chainGroup }))

        let expected = try library.photo("photo-28").bytes + library.photo("photo-19").bytes
        #expect(selection.removablePhotos(in: items).map(\.id).sorted() == ["photo-19", "photo-28"])
        #expect(selection.removablePhotos(in: items).reduce(0) { $0 + $1.bytes } == expected)
        #expect(selection.movablePhotos(in: items).map(\.id).sorted() == ["photo-19", "photo-28"])
        let target = try #require(selection.trashTarget(in: items))
        #expect(target.photos.map(\.id).sorted() == ["photo-19", "photo-28"])
        #expect(target.trashMessage.hasPrefix("사진 2장을"))
        // 확인할 때 다시 읽은 값과 견주는 자리. 겹친 id가 있으면 여기서 앱이 죽었다.
        #expect(target.isSame(as: target.refreshed(from: library.photos)))
    }

    @Test("겹친 사진이 와도 대상은 한 번씩만 들고 죽지 않아야 한다")
    func batchTargetDropsRepeats() throws {
        let photos = try ["photo-28", "photo-19", "photo-19", "photo-28"].map { try library.photo($0) }
        let target = BatchTarget(action: .trash, photos: photos)
        #expect(target.photos.map(\.id) == ["photo-28", "photo-19"])
        #expect(photos.values(of: \.folderId).count == 2)
        #expect(target.isSame(as: target.refreshed(from: library.photos)))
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
        #expect(!screen.model.isCopyFailureShown)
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

    @Test("예전에 숨긴 짝과 이어진 묶음을 숨겼다가 되돌리면, 이번에 보낸 짝만 되돌려야 한다")
    func undoOnlySentPairs() async throws {
        // A-B(02-19)는 예전에 숨겼다. B-C-D(19-56-60)를 숨기면 모아 보는 목록에서는 A-B-C-D 한 묶음이 된다.
        var library = library
        let tail = CopyPair("photo-56", "photo-60", distance: 0, method: 1)
        library.copyPairs.append(tail)
        let repository = MockPhotoRepository(library: library)
        try await repository.setDismissed(true, chainGroup)
        let screen = await open(repository)
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainEnd])

        await screen.model.setDismissed(true, [chainEnd])
        #expect(Set(try await repository.dismissedCleanupItems().map(\.id)) == [chainGroup, chainEnd, tail.dismissalId])
        #expect(screen.model.dismissedItems.map(\.id) == [chainGroup])

        screen.model.undoDismissal()
        try await waitUntil { Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainEnd] }
        #expect(try await repository.dismissedCleanupItems().map(\.id) == [chainGroup])
        #expect(screen.model.dismissedItems.map(\.id) == [chainGroup] && screen.model.failureMessage == nil)
    }

    @Test("짝 일부만 저장하고 되돌리기도 실패했을 때, 다른 묶음이 저장돼 다시 읽어도 사실대로 알리고 다시 저장은 처음 짝 모두를 보내야 한다")
    func partialAndRollbackFail() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base)
        let screen = await open(repository)
        // 세 장 묶음은 chainEnd, chainGroup 순으로 보낸다. 둘째가 실패하고, 첫째를 되돌리는 것도 실패한다.
        await repository.failingDismissals.set([(true, chainGroup), (false, chainEnd)])
        await screen.model.setDismissed(true, [pairGroup, chainGroup])

        // 두 장 묶음은 저장돼 목록을 다시 읽었다. 서버에는 chainEnd만 남아 세 장 묶음이 갈라져 보인다.
        #expect(Set(try await base.dismissedCleanupItems().map(\.id)) == [pairGroup, chainEnd])
        #expect(screen.model.items(.copyPair).map(\.id) == [chainGroup])
        #expect(screen.model.failureMessage == "다시 추천 안 함 1개를 일부만 저장했어요")
        #expect(screen.model.dismissal == [pairGroup])

        await repository.failingDismissals.set([])
        screen.model.retry()
        try await waitUntil { (try? await base.dismissedCleanupItems().count) == 3 && screen.model.savingIds.isEmpty }
        #expect(Set(try await base.dismissedCleanupItems().map(\.id)) == [pairGroup, chainGroup, chainEnd])
        #expect(screen.model.failureMessage == nil && screen.model.items(.copyPair).isEmpty)
    }

    @Test("사본 묶음 읽기가 500이면, 다른 분류는 보이고 사본만 숨기며 한 번 알려야 한다")
    func serverErrorHidesOnlyCopies() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let screen = await open(repository)
        #expect(screen.model.items(.copyPair).count == 2 && !screen.model.isCopyFailureShown)

        await repository.copyGroupsServer.set(failure: APIError.server(status: 500, code: "internal"))
        await screen.model.loader.load()
        #expect(!screen.model.loader.isReloadFailed)
        #expect(screen.model.items(.copyPair).isEmpty && screen.model.items(.similarGroup).count == 1)
        #expect(!CleanupModel.visibleKinds(screen.model.itemsByKind).contains(.copyPair))
        #expect(screen.model.isCopyFailureShown)

        // 닫으면 같은 실패가 이어지는 동안은 다시 띄우지 않는다.
        screen.model.closeCopyFailure()
        await screen.model.loader.load()
        #expect(!screen.model.isCopyFailureShown)

        // 답 모양이 다른 것도 같다. 한 번 읽힌 뒤 다시 실패하면 새로 알린다.
        await repository.copyGroupsServer.set(failure: nil)
        await screen.model.loader.load()
        #expect(screen.model.items(.copyPair).count == 2 && !screen.model.isCopyFailureShown)
        await repository.copyGroupsServer.set(failure: APIError.invalidResponse(status: 200))
        await screen.model.loader.load()
        #expect(screen.model.items(.copyPair).isEmpty && screen.model.isCopyFailureShown)

        // 처음부터 실패해도 탭은 열린다.
        let fresh = await open(repository)
        #expect(fresh.model.loader.value != nil && fresh.model.isCopyFailureShown)
    }

    @Test("휴지통으로 보내는 중에 갈라진 묶음을 다시 추천 안 함으로 하면, 화면에 보인 그 묶음의 짝만 보내야 한다", .timeLimit(.minutes(1)))
    func dismissSplitWhileTrashing() async throws {
        var library = library
        let ids = ["photo-01", "photo-06", "photo-28", "photo-08", "photo-09"]
        library.copyPairs = zip(ids, ids.dropFirst()).map { CopyPair($0, $1, distance: 0, method: 1) }
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let screen = await open(repository)
        let chain = try #require(screen.model.items(.copyPair).first)
        #expect(chain.photos.count == 5)
        let target = try #require(CleanupSelection.picking(["photo-28"], of: chain).trashTarget(in: [chain]))
        screen.editor.batchSender.send(BatchForm(target: target, editor: screen.editor))
        await repository.editGate.waitForCalls(1)

        // 가운데가 빠져 둘로 갈라졌다. 앞쪽은 읽은 묶음과 id가 같지만 짝은 하나뿐이다.
        let head = CleanupItem.ID(kind: .copyPair, targetId: "photo-01 photo-06")
        let tail = CleanupItem.ID(kind: .copyPair, targetId: "photo-08 photo-09")
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [head, tail])
        await screen.model.setDismissed(true, [head])
        #expect(try await base.dismissedCleanupItems().map(\.id) == [head])
        #expect(screen.model.items(.copyPair).map(\.id) == [tail])

        await screen.model.setDismissed(true, [tail])
        #expect(Set(try await base.dismissedCleanupItems().map(\.id)) == [head, tail])
        await repository.editGate.open(1)
        await screen.editor.batchSender.untilIdle()
    }

    @Test("다시 추천하기 직후 사본 읽기만 닿지 못할 때, 되살린 묶음이 보여야 한다")
    func restoredWhileOffline() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let screen = await open(repository)
        await screen.model.setDismissed(true, [chainGroup])
        await screen.model.loader.load()
        #expect(screen.model.items(.copyPair).map(\.id) == [pairGroup])

        await repository.copyGroupsServer.set(unreachable: true)
        await screen.model.setDismissed(false, [chainGroup])
        await screen.model.loader.load()
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
        #expect(try screen.model.items(.copyPair).first { $0.id == chainGroup }?.photos.count == 3)
        #expect(screen.model.dismissedItems.isEmpty)
    }

    @Test("휴지통에서 되돌린 직후 사본 읽기만 닿지 못할 때, 그 사진이 빠진 마지막 답을 쓰지 않아야 한다")
    func trashRestoredWhileOffline() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library))
        let screen = await open(repository)
        let items = screen.model.items(.copyPair)
        let pair = try #require(items.first { $0.id == pairGroup })
        let target = try #require(CleanupSelection.picking(["photo-28"], of: pair).trashTarget(in: items))
        #expect(await BatchForm(target: target, editor: screen.editor).save())
        await screen.model.loader.load()
        #expect(screen.model.items(.copyPair).map(\.id) == [chainGroup])

        await repository.copyGroupsServer.set(unreachable: true)
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        await screen.model.loader.load()
        // 돌아온 사진의 짝은 오프라인에서 알 수 없다. 두 장 묶음 없이 보이느니 분류를 숨긴다.
        #expect(screen.model.items(.copyPair).isEmpty && !screen.model.isCopyFailureShown)
        #expect(screen.model.loader.value != nil)

        // 다시 닿으면 두 묶음이 모두 보인다.
        await repository.copyGroupsServer.set(unreachable: false)
        await screen.model.loader.load()
        #expect(Set(screen.model.items(.copyPair).map(\.id)) == [pairGroup, chainGroup])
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

    @Test("새 방법 번호로 다 올렸을 때, 그 번호부터의 짝만 읽어야 한다")
    func readsFromUploadedMethod() async throws {
        let host = FakeServer.start { _ in .json(200, #"{"groups": [], "truncated": false}"#) }
        _ = try await makeRepository(host: host, copyMethod: { 2 }).copyGroups()
        #expect(try #require(FakeServer.requests(host).first?.url?.query()) == "min_method=2")
    }

    @Test("서버가 500이거나 답 모양이 다를 때, nil로 숨기지 않고 던져야 한다")
    func failuresThrow() async throws {
        let broken = FakeServer.start { _ in .json(500, #"{"error":"internal"}"#) }
        await #expect(throws: (any Error).self) { try await makeRepository(host: broken).copyGroups() }

        let odd = FakeServer.start { _ in .json(200, #"{"groups": [{"pairs": [{"photo_a": "a"}]}], "truncated": false}"#) }
        await #expect(throws: (any Error).self) { try await makeRepository(host: odd).copyGroups() }
    }
}
