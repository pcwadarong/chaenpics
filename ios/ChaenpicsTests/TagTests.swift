import Foundation
import Testing
import UIKit
@testable import Chaenpics

struct TagNameTests {
    private let tags: [Chaenpics.Tag]

    init() throws { tags = try MockLibrary.load().tags }

    @Test("새 태그의 이름을 적었을 때, 한쪽 이름이 다른 쪽에 들어 있는 태그가 비슷한 태그로 나와야 한다", arguments: [
        // 글자로는 "바닷가"에 "바다"가 없다.
        ("바닷가", ["바다"]), ("생일 파티", ["생일"]), ("베스트 컷", ["베스트컷"]), ("벚꽃", ["꽃"]), ("콩이랑", ["콩이"]),
        ("바닷가".decomposedStringWithCanonicalMapping, ["바다"]),
        ("공연", []), ("", []), ("  ", []),
    ])
    func findsSimilar(name: String, expected: [String]) {
        #expect(tags.similar(to: name).map(\.name) == expected)
    }

    @Test("같은 이름이 있을 때, 종류와 공백, 한글 조합 방식이 달라도 이미 있는 태그이고 사람과 반려동물의 이름은 아니어야 한다")
    func findsTaken() {
        for name in ["바다", " 바다\n", "바다".decomposedStringWithCanonicalMapping] {
            #expect(tags.taken(name: name)?.id == "tag-sea")
        }
        #expect(tags.taken(name: "콩이") == nil)
        #expect(tags.taken(name: "바닷가") == nil)
    }
}

/// `api/README.md`의 `POST /tags`, `PATCH /photo-tags`, 되돌리기와 같은 규칙인지.
struct MockTagRepositoryTests {
    private let repository: MockPhotoRepository

    init() throws { repository = MockPhotoRepository(library: try .load()) }

    private func tagIds(of photoId: Photo.ID) async throws -> Set<Chaenpics.Tag.ID> {
        Set(try await repository.photoTags().filter { $0.photoId == photoId }.map(\.tagId))
    }

    @Test("태그를 만들었을 때, 이름을 맞춘 임시 태그가 되고 사람의 이름과는 겹쳐도 되어야 한다")
    func createsTemporaryTag() async throws {
        let tag = try await repository.createTag(name: " 공연 ", kind: .occasion)
        #expect(tag.name == "공연" && tag.kind == .occasion && tag.status == .temporary)
        #expect(try await repository.tags().contains(tag))
        #expect(try await repository.createTag(name: "엄마", kind: .topic).name == "엄마")
    }

    @Test("만들 수 없는 태그일 때, 이유를 알리고 목록은 그대로여야 한다")
    func rejectsTag() async throws {
        let tags = try await repository.tags()
        let sea = try #require(tags.first { $0.id == "tag-sea" })
        await #expect(throws: PhotoRepositoryError.tagNameTaken(sea)) { try await repository.createTag(name: "바다 ", kind: .mood) }
        await #expect(throws: PhotoRepositoryError.tagNameEmpty) { try await repository.createTag(name: " ", kind: .mood) }
        await #expect(throws: PhotoRepositoryError.tagNameTooLong) {
            try await repository.createTag(name: String(repeating: "가", count: 101), kind: .mood)
        }
        await #expect(throws: PhotoRepositoryError.invalidRequest) { try await repository.createTag(name: "아빠", kind: .person) }
        #expect(try await repository.tags() == tags)
    }

    @Test("여러 장에 붙였다가 되돌렸을 때, 바뀐 장 수로 확인하고 원래 붙어 있던 사진의 태그는 남아야 한다")
    func undoKeepsExistingTags() async throws {
        // photo-21에는 카페와 음식이, photo-20에는 음식만 붙어 있다.
        let before = Set(try await repository.photoTags())
        let change = try await repository.editTags(["tag-cafe": true], of: ["photo-20", "photo-21"], confirmedCount: 2)
        let id = try #require(change.id)
        #expect(change.changedCount == 1)
        #expect(Set(change.photoTags.filter { $0.photoId == "photo-20" }.map(\.tagId)) == ["tag-cafe", "tag-food"])
        #expect(Set(try await repository.photoTags()) == before.union([PhotoTag(photoId: "photo-20", tagId: "tag-cafe")]))

        let undone = try await repository.undoChange(id: id, confirmedCount: change.changedCount)
        #expect(undone.photos.map(\.id) == ["photo-20"])
        #expect(undone.photoTags == [PhotoTag(photoId: "photo-20", tagId: "tag-food")])
        #expect(Set(try await repository.photoTags()) == before)
        await #expect(throws: PhotoRepositoryError.alreadyUndone) { try await repository.undoChange(id: id, confirmedCount: 1) }
    }

    @Test("이미 그 상태일 때, 기록하지 않고 같은 태그가 두 번 붙지 않아야 한다")
    func sameStateIsNotRecorded() async throws {
        let before = try await repository.photoTags()
        let change = try await repository.editTags(["tag-food": true, "tag-sea": false], of: ["photo-20"], confirmedCount: nil)
        #expect(change.id == nil && change.changedCount == 0)
        #expect(try await repository.photoTags() == before)
    }

    @Test("요청이 맞지 않을 때, 한 장도 바꾸지 않고 이유를 알려야 한다")
    func rejectsEdit() async throws {
        let before = try await repository.photoTags()
        await repository.startPurging(["photo-03"])
        let cases: [([Chaenpics.Tag.ID: Bool], Set<Photo.ID>, Int?, PhotoRepositoryError)] = [
            (["tag-sea": true], ["photo-01", "photo-02"], nil, .confirmationRequired(targetCount: 2)),
            (["tag-sea": true], ["photo-01", "photo-02"], 1, .confirmationRequired(targetCount: 2)),
            (["tag-sea": true, "tag-none": true], ["photo-01"], nil, .tagNotFound(["tag-none"])),
            (["tag-sea": true], ["photo-01", "photo-none"], 2, .photoNotFound("photo-none")),
            (["tag-sea": true], ["photo-01", "photo-03"], 2, .photoPurging(["photo-03"])),
            ([:], ["photo-01"], nil, .invalidRequest),
            (Dictionary(uniqueKeysWithValues: (0...20).map { ("tag-\($0)", true) }), ["photo-01"], nil, .invalidRequest),
        ]
        for (choices, photoIds, count, error) in cases {
            await #expect(throws: error) { try await repository.editTags(choices, of: photoIds, confirmedCount: count) }
        }
        #expect(try await repository.photoTags() == before)
    }

    @Test("되돌리기 전에 같은 태그를 또 바꿨을 때, 되돌리지 않고 그 사진을 알려야 한다")
    func undoStopsWhenChangedLater() async throws {
        let change = try await repository.editTags(["tag-sea": true], of: ["photo-01"], confirmedCount: nil)
        _ = try await repository.editTags(["tag-sea": false], of: ["photo-01"], confirmedCount: nil)
        let id = try #require(change.id)
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-01"])) {
            try await repository.undoChange(id: id, confirmedCount: nil)
        }
        #expect(try await tagIds(of: "photo-01").contains("tag-sea") == false)
    }
}

@MainActor
struct TagEditorTests {
    private let base: MockPhotoRepository
    private let before: Set<PhotoTag>

    init() throws {
        let library = try MockLibrary.load()
        base = MockPhotoRepository(library: library)
        before = Set(library.photoTags)
    }

    private func loadedLibrary(_ editor: PhotoEditor) async -> Loader<PhotoLibrary> {
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        return loader
    }

    @Test("저장하는 동안 이어 눌렀을 때, 마지막에 고른 상태로 저장되고 원래 있던 태그와 다른 사진은 그대로여야 한다", .timeLimit(.minutes(1)))
    func savesLastChoice() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = await loadedLibrary(editor)

        // photo-21에는 카페와 음식이 붙어 있다.
        editor.setTag("tag-sea", isOn: true, for: "photo-21")
        await repository.editGate.waitForCalls(1)
        editor.setTag("tag-sea", isOn: false, for: "photo-21")
        editor.setTag("tag-cafe", isOn: false, for: "photo-21")
        editor.setTag("tag-sky", isOn: true, for: "photo-21")
        editor.setTag("tag-sky", isOn: false, for: "photo-21")
        editor.setTag("tag-sky", isOn: true, for: "photo-21")
        // 다른 사진은 앞 사진의 저장을 기다리지 않고, 섞이지도 않는다.
        editor.setTag("tag-best", isOn: true, for: "photo-22")
        try await waitUntil { editor.unsavedTags["photo-22"] == nil }
        let shown = loader.value?.info(of: "photo-21", unsavedTags: editor.unsavedTags["photo-21"] ?? [:])
        #expect(shown?.tags.map(\.id) == ["tag-food", "tag-sky"])
        await repository.editGate.open(1)
        try await waitUntil { editor.unsavedTags.isEmpty }

        let expected = before.subtracting([PhotoTag(photoId: "photo-21", tagId: "tag-cafe")]).union([
            PhotoTag(photoId: "photo-21", tagId: "tag-sky"), PhotoTag(photoId: "photo-22", tagId: "tag-best"),
        ])
        #expect(Set(try await base.photoTags()) == expected)
        #expect(await repository.editCalls.count == 3)
        loader.applySavedEdits()
        #expect(loader.value?.info(of: "photo-21")?.tags.map(\.id) == ["tag-food", "tag-sky"])
    }

    @Test("저장에 실패했을 때, 고른 태그가 남고 다시 저장하거나 다른 태그를 누르면 함께 저장되어야 한다", .timeLimit(.minutes(1)), arguments: [true, false])
    func failureKeepsChoices(isRetry: Bool) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-sea", isOn: true, for: "photo-01")
        try await waitUntil { editor.failedTagPhotoIds == ["photo-01"] }
        #expect(editor.unsavedTags == ["photo-01": ["tag-sea": true]])
        #expect(editor.savedEdits.isEmpty)

        if isRetry { editor.retryTags() } else { editor.setTag("tag-sky", isOn: true, for: "photo-01") }
        #expect(editor.failedTagPhotoIds.isEmpty)
        try await waitUntil { editor.unsavedTags.isEmpty }
        let added = isRetry ? ["tag-sea"] : ["tag-sea", "tag-sky"]
        #expect(Set(try await base.photoTags()) == before.union(added.map { PhotoTag(photoId: "photo-01", tagId: $0) }))
    }

    @Test("저장됐는데 응답만 받지 못하고 다시 떼었을 때, 뗀 상태로 저장되어야 한다", .timeLimit(.minutes(1)))
    func lostResponseThenRemove() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        editor.setTag("tag-sea", isOn: true, for: "photo-01")
        try await waitUntil { !editor.failedTagPhotoIds.isEmpty }
        // 화면이 아는 저장된 값은 떼어진 상태라, 같은 값이라고 보내지 않으면 서버에만 남는다.
        editor.setTag("tag-sea", isOn: false, for: "photo-01")
        try await waitUntil { editor.unsavedTags.isEmpty }
        #expect(Set(try await base.photoTags()) == before)
    }

    @Test("완전히 지우는 중인 사진일 때, 고른 태그를 버리고 알리며 안내를 닫을 수 있어야 한다", .timeLimit(.minutes(1)))
    func purgingDropsChoices() async throws {
        await base.startPurging(["photo-01"])
        let editor = PhotoEditor(repository: base)
        editor.setTag("tag-sea", isOn: true, for: "photo-01")
        try await waitUntil { editor.purgingTagPhotoIds == ["photo-01"] }
        #expect(editor.unsavedTags.isEmpty && editor.failedTagPhotoIds.isEmpty && editor.savedEdits.isEmpty)
        editor.dismissPurgingTagNotice()
        #expect(editor.purgingTagPhotoIds.isEmpty)
    }

    @Test("한 번에 보낼 수 있는 수보다 많이 골랐을 때, 나눠 보내 모두 저장되어야 한다", .timeLimit(.minutes(1)))
    func splitsManyTags() async throws {
        var tagIds: [String] = []
        for number in 1...25 { tagIds.append(try await base.createTag(name: "새 태그 \(number)", kind: .topic).id) }
        let repository = ScriptedRepository(base: base)
        let editor = PhotoEditor(repository: repository)
        for tagId in tagIds { editor.setTag(tagId, isOn: true, for: "photo-01") }
        try await waitUntil { editor.unsavedTags.isEmpty }
        #expect(Set(try await base.photoTags()) == before.union(tagIds.map { PhotoTag(photoId: "photo-01", tagId: $0) }))
        #expect(await repository.editCalls.count == 2)
    }

    @Test("새 태그를 만든 뒤 붙이기만 실패했을 때, 태그는 목록에 남고 다시 저장하면 새로 만들지 않고 붙어야 한다", .timeLimit(.minutes(1)))
    func attachFailureKeepsNewTag() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 2 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = await loadedLibrary(editor)
        let tagCount = try await base.tags().count

        let tag = try await editor.createTag(name: "바닷가", kind: .topic)
        editor.setTag(tag.id, isOn: true, for: "photo-01")
        try await waitUntil { !editor.failedTagPhotoIds.isEmpty }
        loader.applySavedEdits()
        #expect(loader.value?.tags.contains(tag) == true)
        #expect(loader.value?.info(of: "photo-01")?.tags.contains(tag) == false)
        #expect(loader.value?.info(of: "photo-01", unsavedTags: editor.unsavedTags["photo-01"] ?? [:])?.tags.contains(tag) == true)

        editor.retryTags()
        try await waitUntil { editor.unsavedTags.isEmpty }
        #expect(try await base.tags().count == tagCount + 1)
        #expect(Set(try await base.photoTags()) == before.union([PhotoTag(photoId: "photo-01", tagId: tag.id)]))
    }

    @Test("태그를 만들었는데 응답만 받지 못했을 때, 다시 만들면 이미 있는 그 태그를 돌려받아 고르고 목록에도 들어와야 한다", .timeLimit(.minutes(1)))
    func lostCreationResponse() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = await loadedLibrary(editor)
        let form = NewTagForm()
        form.name = "바닷가"

        #expect(await form.save(with: editor.createTag) == nil)
        #expect(form.errorMessage == "태그를 만들지 못했어요. 다시 시도해 주세요")
        #expect(form.name == "바닷가")
        let taken = try #require(await form.save(with: editor.createTag))
        #expect(taken.name == "바닷가" && form.errorMessage == nil)
        loader.applySavedEdits()
        let tags = try #require(loader.value?.tags)
        #expect(tags.taken(name: form.name) == taken && taken.status == .temporary)
        #expect(!form.canSave(in: tags))
        #expect(try await base.tags().filter { $0.name == "바닷가" }.count == 1)
    }

    @Test("태그를 바꿨을 때, 다시 읽지 않아도 폴더의 칩과 거르기에 반영되어야 한다", .timeLimit(.minutes(1)))
    func folderFollowsTags() async throws {
        let editor = PhotoEditor(repository: base)
        let model = FolderDetailModel(folderId: "folder-inbox", repository: base, editor: editor)
        await model.loader.load()
        #expect(model.loader.value?.tags.contains { $0.id == "tag-kongi" } == true)

        let tag = try await editor.createTag(name: "바닷가", kind: .topic)
        editor.setTag(tag.id, isOn: true, for: "photo-01")
        editor.setTag("tag-kongi", isOn: false, for: "photo-03")
        try await waitUntil { editor.unsavedTags.isEmpty }
        model.loader.applySavedEdits()
        let detail = try #require(model.loader.value)
        #expect(detail.tags.contains(tag) && !detail.tags.contains { $0.id == "tag-kongi" })
        #expect(detail.grid(filter: PhotoFilter(tagIds: [tag.id]), expandedStackIds: []).photoIds == ["photo-01"])
    }
}

@MainActor
struct TagSheetTests {
    @Test("태그 시트에서 새 태그를 만들 때, 비슷한 태그를 먼저 보여주고 그래도 만들면 임시로 붙으며 실패하면 다시 저장할 수 있어야 한다", .timeLimit(.minutes(1)))
    func createsAndRetries() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base, editStep: { $0 == 2 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-03", photoIds: ["photo-03"], origin: "받은 편지함", repository: repository, editor: editor, showsInfo: true
        ))
        try await screen.tap("태그 추가")
        try await screen.find("새 태그")
        // 시트 뒤의 정보 화면에도 같은 글이 있어 고른 칩인지로 가린다.
        let isSelected = { (label: String) in screen.elements.contains { $0.accessibilityLabel == label && $0.isSelected } }
        #expect(isSelected("콩이") && !isSelected("바다"))
        #expect(screen.exists("노을 · 임시"))

        try await screen.tap("새 태그")
        #expect(try await !screen.find("만들어서 붙이기").isEnabled)
        try await waitUntil { screen.window.descendant(UITextField.self) != nil }
        let field = try #require(screen.window.descendant(UITextField.self))
        field.insertText("바다")
        try await screen.find("이미 있는 태그예요")
        field.insertText("색")
        try await screen.find("비슷한 태그가 있어요")
        #expect(screen.exists("바다"))
        try await screen.tap("그래도 만들어서 붙이기")
        try await screen.find("태그를 저장하지 못했어요. 고른 것은 그대로 있어요")
        #expect(isSelected("바다색 · 임시"))
        try await screen.tap("다시 저장")
        try await waitUntil { editor.unsavedTags.isEmpty }
        try await waitUntil { !screen.exists("다시 저장") }
        #expect(isSelected("바다색 · 임시") && isSelected("콩이"))
    }
}
