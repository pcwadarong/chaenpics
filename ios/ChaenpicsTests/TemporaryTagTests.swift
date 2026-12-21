import Foundation
import Testing
@testable import Chaenpics

private let today = try! Date("2026-12-21T03:00:00Z", strategy: .iso8601)
private let days30: TimeInterval = 30 * 24 * 60 * 60

private func tag(status: Chaenpics.Tag.Status = .temporary, kind: Chaenpics.Tag.Kind = .topic, age: TimeInterval?) -> Chaenpics.Tag {
    Chaenpics.Tag(id: "tag-new", kind: kind, name: "새 태그", status: status, createdAt: age.map { today.addingTimeInterval(-$0) })
}

/// 어떤 임시 태그를 지울지 묻는지. `docs/PLAN.md` 태그 규칙 5번.
struct TemporaryTagRuleTests {
    @Test("만든 지 정확히 30일일 때는 아니고, 1초라도 넘었을 때 물어야 한다. 시간대와 상관없이 같아야 한다", arguments: [
        (days30, false), (days30 + 1, true), (days30 - 1, false),
    ])
    func countsFromCreation(age: TimeInterval, expected: Bool) {
        #expect(tag(age: age).needsCleanup(photoCount: 0, at: today) == expected)
    }

    @Test("30일이 지났을 때, 4장에 붙었으면 묻고 5장에 붙었으면 묻지 않아야 한다")
    func countsPhotos() {
        let old = tag(age: days30 * 2)
        #expect(old.needsCleanup(photoCount: 4, at: today))
        #expect(!old.needsCleanup(photoCount: 5, at: today))
    }

    @Test("만든 날이 없는 태그, 고정 태그, 사람 태그는 오래되고 적게 써도 묻지 않아야 한다")
    func skipsOthers() {
        #expect(!tag(age: nil).needsCleanup(photoCount: 0, at: today))
        #expect(!tag(status: .fixed, age: days30 * 2).needsCleanup(photoCount: 0, at: today))
        #expect(!tag(kind: .person, age: days30 * 2).needsCleanup(photoCount: 0, at: today))
    }

    @Test("만든 지 30일을 넘긴 태그는 31일째부터 나와, 안내의 \"30일이 지나도\"와 맞아야 한다", arguments: [
        (days30 + 1, "만든 지 31일째"), (days30 + days30 / 60, "만든 지 31일째"), (days30 * 2 - 1, "만든 지 60일째"),
        (days30 * 2, "만든 지 61일째"),
    ])
    func agesByDayNumber(age: TimeInterval, expected: String) {
        #expect(TagUse(tag: tag(age: age), photoIds: []).ageText(at: today) == expected)
    }

    @Test("목데이터를 읽었을 때, 만든 날이 있고 30일이 지난 임시 태그만 적게 쓴 것부터 나와야 한다")
    func collectsFromLibrary() throws {
        let library = try MockLibrary.load()
        let contents = CleanupContents(
            photos: library.photos.filter { $0.deletedAt == nil }, folders: library.folders,
            similarMembers: library.similarMembers, dismissed: [], tags: library.tags, photoTags: library.photoTags,
            inboxId: "folder-inbox", readAt: today
        )
        // 노을은 만든 날이 없고, 산책은 11일밖에 안 됐다.
        #expect(contents.temporaryTags.map(\.id) == ["tag-calm", "tag-wave"])
        #expect(contents.temporaryTags.map(\.photoIds) == [["photo-09"], ["photo-51", "photo-54"]])
    }
}

/// 저장소가 사용자가 본 태그만 지우고, 되돌리면 그대로 돌려놓는지.
struct MockTagDeletionTests {
    private let repository: MockPhotoRepository

    init() throws { repository = MockPhotoRepository(library: try .load(), now: { today }) }

    private func use(_ id: Chaenpics.Tag.ID) async throws -> TagUse {
        let tag = try #require(try await repository.tags().first { $0.id == id })
        return TagUse(tag: tag, photoIds: Set(try await repository.photoTags().filter { $0.tagId == id }.map(\.photoId)))
    }

    private func snapshot() async throws -> (tags: [Chaenpics.Tag], photoTags: Set<PhotoTag>, photos: Set<Photo.ID>) {
        (try await repository.tags(), Set(try await repository.photoTags()), Set(try await repository.allPhotos().map(\.id)))
    }

    @Test("휴지통에 있는 사진에 붙은 태그를 지웠다가 되돌렸을 때, 사진은 남고 태그와 연결이 처음과 같아야 한다")
    func deletesAndUndoes() async throws {
        _ = try await repository.trashPhotos(["photo-54"], confirmedCount: 1, changeId: PhotoChange.newId())
        let before = try await snapshot()
        let wave = try await use("tag-wave")
        let calm = try await use("tag-calm")

        let deletion = try await repository.deleteTags([wave, calm], changeId: PhotoChange.newId())
        #expect(deletion.photoIds == ["photo-09", "photo-51", "photo-54"])
        let deleted = try await snapshot()
        #expect(!deleted.tags.contains { ["tag-wave", "tag-calm"].contains($0.id) })
        #expect(deleted.photoTags == before.photoTags.filter { !["tag-wave", "tag-calm"].contains($0.tagId) })
        #expect(deleted.photos == before.photos)
        #expect(try await repository.trashedPhotos().map(\.id) == ["photo-54"])

        _ = try await repository.undoChange(id: deletion.id, confirmedCount: 3)
        let undone = try await snapshot()
        #expect(Set(undone.tags) == Set(before.tags))
        #expect(undone.photoTags == before.photoTags)
    }

    @Test("확인한 뒤에 태그가 다른 사진에 붙거나 이름이 바뀌었거나 남기기로 했을 때, 하나도 지우지 않아야 한다")
    func refusesChangedTags() async throws {
        let wave = try await use("tag-wave")
        let calm = try await use("tag-calm")
        let before = try await snapshot()

        // 이름이 바뀐 태그. 앱에서는 서버에서만 바뀔 수 있어 확인한 값을 바꿔 흉내 낸다.
        var renamed = calm.tag
        renamed.name = "고요함"
        await #expect(throws: PhotoRepositoryError.tagsChanged(["tag-calm"])) {
            try await repository.deleteTags([wave, TagUse(tag: renamed, photoIds: calm.photoIds)], changeId: PhotoChange.newId())
        }

        _ = try await repository.editTags(["tag-wave": true], of: ["photo-01"], confirmedCount: nil)
        _ = try await repository.keepTags(["tag-calm"])
        await #expect(throws: PhotoRepositoryError.tagsChanged(["tag-calm", "tag-wave"])) {
            try await repository.deleteTags([wave, calm], changeId: PhotoChange.newId())
        }
        let after = try await snapshot()
        #expect(after.tags.map(\.id) == before.tags.map(\.id))
        #expect(after.photoTags == before.photoTags.union([PhotoTag(photoId: "photo-01", tagId: "tag-wave")]))
    }

    @Test("화면을 거치지 않고 30일이 안 됐거나 5장 이상에 붙은 태그를 보냈을 때, 지우지 않아야 한다")
    func refusesTagsOutsideRule() async throws {
        // 산책은 만든 지 11일이다.
        let walk = try await use("tag-walk")
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.deleteTags([walk], changeId: PhotoChange.newId())
        }
        _ = try await repository.editTags(["tag-wave": true], of: ["photo-01", "photo-02", "photo-03"], confirmedCount: 3)
        let wave = try await use("tag-wave")
        #expect(wave.photoIds.count == 5)
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.deleteTags([wave], changeId: PhotoChange.newId())
        }
        #expect(Set(try await repository.tags().map(\.id)).isSuperset(of: ["tag-walk", "tag-wave"]))
        #expect(try await repository.photoTags().count { ["tag-walk", "tag-wave"].contains($0.tagId) } == 6)
    }

    @Test("응답을 받지 못해 같은 요청을 다시 보냈을 때, 또 지우지 않고 처음 결과를 돌려줘야 한다")
    func resendIsIdempotent() async throws {
        let wave = try await use("tag-wave")
        let changeId = PhotoChange.newId()
        let first = try await repository.deleteTags([wave], changeId: changeId)
        let second = try await repository.deleteTags([wave], changeId: changeId)
        #expect(first == second)
        _ = try await repository.undoChange(id: changeId, confirmedCount: 2)
        #expect(try await repository.deleteTags([wave], changeId: changeId).isUndone)
        #expect(try await repository.tags().contains { $0.id == "tag-wave" })
    }

    @Test("지운 뒤에 같은 이름의 태그를 만들었을 때, 되돌리지 않고 그 태그를 알려야 한다")
    func undoRefusesTakenName() async throws {
        let deletion = try await repository.deleteTags([try await use("tag-wave")], changeId: PhotoChange.newId())
        let newWave = try await repository.createTag(name: "파도", kind: .topic)
        #expect(newWave.createdAt == today)
        await #expect(throws: PhotoRepositoryError.tagNameTaken(newWave)) {
            try await repository.undoChange(id: deletion.id, confirmedCount: 2)
        }
        #expect(try await repository.photoTags().filter { $0.tagId == "tag-wave" }.isEmpty)
    }

    @Test("남기기로 했을 때, 고정 태그가 되어 임시 표시가 없어지고 다시 묻지 않아야 한다")
    func keepFixesTag() async throws {
        let kept = try await repository.keepTags(["tag-calm"])
        #expect(kept.map(\.status) == [.fixed] && kept[0].chipTitle == "차분함")
        #expect(!kept[0].needsCleanup(photoCount: 1, at: today))
        await #expect(throws: PhotoRepositoryError.tagNotFound(["tag-none"])) { try await repository.keepTags(["tag-none"]) }
    }
}

/// 정리 화면에서 확인하고 지우고 되돌리는 순서.
@MainActor
struct TemporaryTagScreenTests {
    @MainActor
    private struct Screen {
        let model: CleanupModel
        let editor: PhotoEditor
        var contents: CleanupContents { get throws { try #require(model.loader.value) } }
    }

    private let library: MockLibrary

    init() throws { library = try .load() }

    private func open(_ repository: any PhotoRepository) async -> Screen {
        let editor = PhotoEditor(repository: repository)
        let model = CleanupModel(repository: repository, editor: editor, now: { today })
        await model.loader.load()
        return Screen(model: model, editor: editor)
    }

    @Test("두 태그를 한꺼번에 지웠다가 되돌렸을 때, 개수를 확인받고 목록과 연결이 처음과 같아야 한다")
    func deletesAllAndUndoes() async throws {
        let repository = MockPhotoRepository(library: library, now: { today })
        let screen = await open(repository)
        let before = try screen.contents.temporaryTags
        let photoTags = Set(try await repository.photoTags())
        let form = TagDeletionForm(uses: before, editor: screen.editor)
        #expect(form.isConfirming)
        #expect(form.detail == "임시 태그 2개를 지워요. 사진은 그대로 두고, 붙어 있던 사진 3장에서 태그만 떼요")
        #expect(form.confirmTitle == "태그 2개 지우기")

        #expect(await form.save())
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.temporaryTags.isEmpty)
        let deletion = try #require(screen.editor.tagDeletions.last)
        #expect(deletion.summary == "임시 태그 2개를 지웠어요")
        #expect(deletion.undoDetail == "지운 태그 2개를 다시 만들고 사진 3장에 다시 붙여요")

        try await screen.editor.undo(deletion)
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.temporaryTags == before)
        #expect(Set(try await repository.photoTags()) == photoTags)
        #expect(screen.editor.tagDeletions.isEmpty)
    }

    @Test("화면을 연 뒤 태그가 다른 사진에 붙었을 때, 지우지 않고 다시 확인하라고 알려야 한다")
    func stopsWhenTagChangedAfterOpening() async throws {
        let repository = MockPhotoRepository(library: library, now: { today })
        let screen = await open(repository)
        let wave = try #require(try screen.contents.temporaryTags.first { $0.id == "tag-wave" })
        _ = try await repository.editTags(["tag-wave": true], of: ["photo-01"], confirmedCount: nil)

        let form = TagDeletionForm(uses: [wave], editor: screen.editor)
        #expect(form.confirmTitle == "파도 지우기")
        #expect(await form.save() == false)
        #expect(form.errorMessage == "그 사이에 태그가 바뀌었거나 다른 사진에 붙어서 아무것도 지우지 않았어요. 닫고 다시 확인해 주세요")
        #expect(!form.isConfirming)
        #expect(try await repository.tags().contains { $0.id == "tag-wave" })
        #expect(screen.editor.tagDeletions.isEmpty)
    }

    @Test("응답을 받지 못한 뒤 다시 눌렀을 때, 한 번만 지우고 되돌릴 수 있어야 한다")
    func retriesLostResponse() async throws {
        let base = MockPhotoRepository(library: library, now: { today })
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }))
        let form = TagDeletionForm(uses: try screen.contents.temporaryTags, editor: screen.editor)
        #expect(await form.save() == false && form.isUncertain)
        #expect(await form.save())
        #expect(screen.editor.tagDeletions.count == 1)
        try await screen.editor.undo(try #require(screen.editor.tagDeletions.last))
        #expect(try await base.tags().filter { ["tag-wave", "tag-calm"].contains($0.id) }.count == 2)
    }

    @Test("남기기를 눌렀을 때, 목록에서 빠지고 저장하지 못하면 목록에 남아 알려야 한다")
    func keepsTag() async throws {
        let base = MockPhotoRepository(library: library, now: { today })
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal }))
        let calm = try #require(try screen.contents.temporaryTags.first { $0.id == "tag-calm" }).tag

        await screen.model.keep(calm)
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.temporaryTags.map(\.id) == ["tag-calm", "tag-wave"])
        #expect(screen.model.failureMessage == "태그 남기기 1개를 저장하지 못했어요")

        await screen.model.keep(calm)
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.temporaryTags.map(\.id) == ["tag-wave"])
        #expect(screen.model.failureMessage == nil)
        #expect(try await base.tags().first { $0.id == "tag-calm" }?.status == .fixed)
    }
}
