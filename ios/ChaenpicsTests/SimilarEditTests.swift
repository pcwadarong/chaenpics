import Foundation
import Testing
@testable import Chaenpics

/// 묶음 풀기, 직접 묶기, 대표 바꾸기, 한 장 빼기(#17). 장 수를 묻지 않고 바로 하고 되돌리기 알림을 띄운다.
@MainActor
struct SimilarEditTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func photo(_ id: Photo.ID) throws -> Photo { try #require(library.photos.first { $0.id == id }) }

    private func detail(_ repository: any PhotoRepository, folderId: Folder.ID = "folder-jeju-day2") async throws -> FolderDetail {
        try await FolderDetail(
            folderId: folderId, folders: repository.folders(), photos: repository.allPhotos(), tags: repository.tags(),
            photoTags: repository.photoTags(), similarGroups: repository.similarGroups(),
            similarMembers: repository.similarMembers(), inboxId: "folder-inbox"
        )
    }

    /// 칸마다 "id" 또는 묶음이면 "id ▤장수".
    private func cells(_ detail: FolderDetail) -> [String] {
        detail.grid(filter: .init(), expandedStackIds: []).cells.map { cell in
            if case .collapsed(_, let photos) = cell.stack { "\(cell.id) ▤\(photos.count)" } else { cell.id }
        }
    }

    // MARK: - 선택 막대의 버튼

    @Test("고른 사진이 두 장 이상일 때만 묶기가 켜지고, 대표는 고른 순서와 상관없이 가장 최근에 찍은 사진이어야 한다")
    func groupNeedsTwoPhotos() throws {
        let one = SelectedCells(cells: [PhotoGridCell(photo: try photo("photo-50"))])
        let newestFirst = SelectedCells(cells: try ["photo-51", "photo-50"].map { PhotoGridCell(photo: try photo($0)) })
        let newestLast = SelectedCells(cells: try ["photo-44", "photo-50", "photo-51"].map { PhotoGridCell(photo: try photo($0)) })

        #expect(SelectedCells(cells: []).similarEdit == nil)
        #expect(one.similarEdit == nil)
        #expect(newestFirst.similarEdit == .group(["photo-51", "photo-50"], cover: "photo-51"))
        // 대표를 맨 앞에 두고 나머지는 고른 순서다.
        #expect(newestLast.similarEdit == .group(["photo-51", "photo-44", "photo-50"], cover: "photo-51"))
    }

    @Test("가장 최근에 찍은 사진이 둘일 때, 고른 순서와 상관없이 폴더 그리드에서 위에 있는 것이 대표여야 한다")
    func sameTimeUsesListOrder() throws {
        let first = try photo("photo-50")
        let twin = try first.changing(id: "photo-twin", [:])
        let older = try photo("photo-44")
        // 그리드는 (찍은 때, id)가 큰 것부터라 photo-twin이 photo-50보다 위다. 위로 끌든 아래로 끌든 같다.
        let edit = { (photos: [Photo]) in SelectedCells(cells: photos.map { PhotoGridCell(photo: $0) }).similarEdit }
        #expect(edit([older, first, twin]) == .group(["photo-twin", "photo-44", "photo-50"], cover: "photo-twin"))
        #expect(edit([twin, first, older]) == .group(["photo-twin", "photo-50", "photo-44"], cover: "photo-twin"))
    }

    @Test("접은 묶음 하나만 골랐을 때는 풀기, 묶음과 다른 사진을 함께 골랐을 때는 묶음 안의 사진까지 묶어야 한다")
    func stackSelection() throws {
        let members = try ["photo-46", "photo-45", "photo-47"].map(photo)
        let stack = PhotoGridCell(photo: members[0], stack: .collapsed(id: "group-1", photos: members))

        #expect(SelectedCells(cells: [stack]).similarEdit == .unstack("group-1"))
        #expect(
            SelectedCells(cells: [stack, PhotoGridCell(photo: try photo("photo-50"))]).similarEdit
                == .group(["photo-50", "photo-46", "photo-45", "photo-47"], cover: "photo-50")
        )
    }

    @Test("RAW와 함께 찍은 칸을 골랐을 때, 묶음에는 표지 한 장만 넣어야 한다")
    func rawBundleSendsCoverOnly() throws {
        let jpeg = try photo("photo-50")
        let raw = try photo("photo-51")
        let cells = [PhotoGridCell(photo: jpeg, bundled: [raw]), PhotoGridCell(photo: try photo("photo-44"))]

        #expect(SelectedCells(cells: cells).similarEdit == .group(["photo-50", "photo-44"], cover: "photo-50"))
        // 한 칸뿐이면 사진이 두 장이어도 묶을 것이 없다.
        #expect(SelectedCells(cells: [cells[0]]).similarEdit == nil)
    }

    // MARK: - 그리드

    @Test("묶음을 풀었을 때, 그리드에 한 장씩 나오고 되돌리면 다시 한 칸으로 겹쳐야 한다")
    func unstackShowsPhotosOneByOne() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        var shown = try await detail(repository)
        #expect(cells(shown).contains("photo-46 ▤5"))

        #expect(await editor.editSimilar(.unstack("group-1")))
        shown.apply(editor.similarSaves)

        #expect(!cells(shown).contains { $0.contains("▤") })
        #expect(Set(cells(shown)).isSuperset(of: ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]))
        #expect(editor.similarChanges.map(\.summary) == ["묶음을 풀었어요"])
        // 다시 읽어도 같다.
        #expect(cells(try await detail(repository)) == cells(shown))

        let change = try #require(editor.similarChanges.last)
        try await editor.undo(change)
        var undone = shown
        undone.apply(Array(editor.similarSaves.dropFirst()))
        #expect(cells(undone).contains("photo-46 ▤5"))
        #expect(editor.similarChanges.isEmpty)
    }

    @Test("이미 다른 묶음에 있는 사진을 직접 묶을 때, 원래 묶음에서 빠지고 한 장만 남은 묶음은 없어져야 한다")
    func groupingMovesPhotosOutOfOldGroup() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        var shown = try await detail(repository)

        // 묶음 다섯 장 중 세 장과 다른 사진 한 장을 묶는다.
        #expect(await editor.editSimilar(.group(["photo-50", "photo-45", "photo-47", "photo-48"], cover: "photo-50")))
        shown.apply(editor.similarSaves)
        let change = try #require(editor.similarChanges.last)

        #expect(cells(shown).contains("photo-50 ▤4"))
        #expect(cells(shown).contains("photo-46 ▤2"))
        #expect(change.removedGroupIds.isEmpty)
        #expect(Set(try await repository.similarMembers().filter { $0.groupId == "group-1" }.map(\.photoId)) == ["photo-46", "photo-49"])

        // 남은 두 장 중 하나를 다시 묶으면 원래 묶음은 한 장만 남아 없어진다.
        #expect(await editor.editSimilar(.group(["photo-50", "photo-46"], cover: "photo-50")))
        shown.apply(Array(editor.similarSaves.dropFirst()))
        let second = try #require(editor.similarChanges.last)
        #expect(second.removedGroupIds.contains("group-1"))
        #expect(cells(shown).contains("photo-49"))
        #expect(!(try await repository.similarGroups()).contains { $0.id == "group-1" })
    }

    @Test("한 장을 묶음에서 뺐을 때, 그 사진은 따로 나오고 묶음 장 수가 줄어야 한다")
    func removeOnePhoto() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        var shown = try await detail(repository)

        #expect(await editor.editSimilar(.remove("group-1", "photo-48")))
        shown.apply(editor.similarSaves)

        #expect(cells(shown).contains("photo-46 ▤4"))
        #expect(cells(shown).contains("photo-48"))
        #expect(try await repository.similarGroups().first { $0.id == "group-1" }?.origin == .manual)
    }

    @Test("대표를 바꾼 뒤 남길 사진을 뺐을 때, 서버처럼 대표가 남길 사진이 되어야 한다")
    func removingKeepMakesCoverTheKeep() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        // 처음에는 photo-46이 대표이자 남길 사진이다. 가장 비슷한 다음 사진은 photo-47이다.
        #expect(await editor.editSimilar(.cover("group-1", "photo-48")))
        #expect(try await repository.similarMembers().first { $0.keep }?.photoId == "photo-46")

        #expect(await editor.editSimilar(.remove("group-1", "photo-46")))

        let group = try #require(try await repository.similarGroups().first { $0.id == "group-1" })
        #expect(group.coverPhotoId == "photo-48")
        #expect(try await repository.similarMembers().filter(\.keep).map(\.photoId) == ["photo-48"])
    }

    // MARK: - 저장 실패와 다시 보내기

    @Test("저장했는데 답을 못 받았을 때, 실패 알림의 다시 시도는 같은 변경 id로 보내 묶음이 한 번만 생겨야 한다")
    func retryUsesSameChangeId() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)

        #expect(await !editor.editSimilar(.group(["photo-50", "photo-51"], cover: "photo-50")))
        let failed = try #require(editor.failedSimilar)
        #expect(failed.canRetry)
        #expect(failed.message == "사진을 묶지 못했어요")
        #expect(editor.similarChanges.isEmpty)

        editor.retrySimilar()
        while editor.failedSimilar != nil || editor.similarChanges.isEmpty { await Task.yield() }

        #expect(try await base.similarGroups().count { $0.coverPhotoId == "photo-50" } == 1)
        #expect(editor.similarChanges.map(\.id) == [failed.changeId])
    }

    @Test("서버에 닿지 못했을 때, 그 이유를 알리고 다시 시도할 수 있어야 한다")
    func unreachableCanRetry() {
        let (message, canRetry) = PhotoEditor.similarFailure(APIError.unreachable(.notConnectedToInternet), of: .unstack("group-1"))
        #expect(message == "서버에 닿지 못해 묶음을 풀지 못했어요")
        #expect(canRetry)
    }

    @Test("휴지통에 있는 사진을 대표로 삼으려 했을 때, 다시 시도 없이 이유를 알리고 묶음을 다시 읽어야 한다")
    func trashedCoverIsRefused() async throws {
        var trashedLibrary = library
        let index = try #require(trashedLibrary.photos.firstIndex { $0.id == "photo-48" })
        trashedLibrary.photos[index].deletedAt = .now
        let editor = PhotoEditor(repository: MockPhotoRepository(library: trashedLibrary))

        #expect(await !editor.editSimilar(.cover("group-1", "photo-48")))

        #expect(editor.failedSimilar?.message == "휴지통에 있는 사진 1장이 있어 대표 사진을 바꾸지 못했어요")
        #expect(editor.failedSimilar?.canRetry == false)
        #expect(editor.similarChanges.isEmpty)
        // 거절된 뒤 다시 읽은 묶음으로 화면을 맞춘다.
        guard case .all(let groups, _)? = editor.similarSaves.last else { Issue.record("다시 읽지 않았다"); return }
        #expect(groups.first { $0.id == "group-1" }?.coverPhotoId == "photo-46")
    }

    @Test("그사이 묶음이 바뀌어 거절됐을 때, 묶음이 바뀌었다고 알려야 한다")
    func changedGroupMessage() {
        let (message, canRetry) = PhotoEditor.similarFailure(PhotoRepositoryError.notInGroup(["photo-48"]), of: .remove("group-1", "photo-48"))
        #expect(message == "그사이 묶음이 바뀌어 묶음에서 빼지 못했어요. 다시 불러왔어요")
        #expect(!canRetry)
    }

    @Test("되돌리기 전에 같은 묶음을 또 바꿨을 때, 되돌리지 않고 알려야 한다")
    func undoRefusedAfterLaterChange() async throws {
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        #expect(await editor.editSimilar(.unstack("group-1")))
        let first = try #require(editor.similarChanges.last)
        #expect(await editor.editSimilar(.cover("group-1", "photo-48")))

        await #expect(throws: PhotoRepositoryError.self) { try await editor.undo(first) }
        #expect(try await repository.similarGroups().first { $0.id == "group-1" }?.coverPhotoId == "photo-48")
    }

    // MARK: - 받아 둔 목록과 보내지 못한 변경

    @Test("서버가 답한 묶음을 받아 둔 목록에 넣을 때, 다룬 묶음만 통째로 바꾸고 옮긴 사진은 원래 묶음에서 빠져야 한다")
    func patchReplacesTouchedGroups() {
        let groups = [SimilarGroup(id: "a", stacked: true, coverPhotoId: "p1"), SimilarGroup(id: "b", stacked: true, coverPhotoId: "p4")]
        let members = ["p1", "p2", "p3"].map { SimilarMember(groupId: "a", photoId: $0, distance: 0, keep: $0 == "p1") }
            + ["p4", "p5"].map { SimilarMember(groupId: "b", photoId: $0, distance: 0, keep: $0 == "p4") }
        let change = SimilarChange(
            id: "c", edit: .group(["p3", "p5"], cover: "p3"), groupId: "n",
            groups: [SimilarGroup(id: "n", stacked: true, coverPhotoId: "p3", origin: .manual)],
            members: ["p3", "p5"].map { SimilarMember(groupId: "n", photoId: $0, distance: 0, keep: $0 == "p3") },
            removedGroupIds: ["b"]
        )

        let (newGroups, newMembers) = change.applied(to: groups, members)

        #expect(newGroups.map(\.id) == ["a", "n"])
        #expect(newMembers.map { "\($0.groupId)/\($0.photoId)" } == ["a/p1", "a/p2", "n/p3", "n/p5"])
    }

    @Test("묶음 바꾸기를 보내지 못하고 남겼을 때, 목록에 무엇을 하던 것인지와 사진 수가 맞게 보여야 한다")
    func pendingSummary() throws {
        func pending(_ method: APIClient.Method, _ path: String, _ body: [String: Any], keys: Set<String>) throws -> PendingChange {
            PendingChange(
                changeId: PhotoChange.newId(), method: method, path: path,
                body: try JSONSerialization.data(withJSONObject: body), photoIds: keys, savedAt: .now
            )
        }
        let unstack = try pending(.patch, "/similar-groups/g", ["stacked": false], keys: SimilarEdit.unstack("g").orderKeys)
        let cover = try pending(.patch, "/similar-groups/g", ["cover_photo_id": "p"], keys: SimilarEdit.cover("g", "p").orderKeys)
        let group = try pending(
            .post, "/similar-groups/manual", ["photo_ids": ["a", "b"], "cover_photo_id": "a"],
            keys: SimilarEdit.group(["a", "b"], cover: "a").orderKeys
        )
        let remove = try pending(.post, "/similar-groups/g/members/remove", ["photo_id": "p"], keys: SimilarEdit.remove("g", "p").orderKeys)

        #expect([unstack, cover, group, remove].map(\.summary) == ["묶음 풀기", "묶음 대표 바꾸기", "비슷한 사진 묶기", "묶음에서 한 장 빼기"])
        #expect([unstack, cover, group, remove].map(\.photoCount) == [0, 0, 2, 1])
    }
}
