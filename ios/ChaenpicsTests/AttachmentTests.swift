import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Chaenpics

struct LinkAddressTests {
    @Test("주소를 적었을 때, 아이디가 없는 웹 주소만 받아야 한다", arguments: [
        ("https://blog.example/jeju-2", true), ("HTTP://blog.example", true), ("https://blog.example/제주?q=바다 여행#1", true),
        ("blog.example", false), ("//blog.example", false), ("https://", false), ("", false), ("https:blog.example", false),
        ("javascript:alert(1)", false), ("stockroll://rolls/07", false), ("file:///etc/hosts", false),
        ("https://user:pw@example.com", false), ("https://bank.example@evil.example", false), ("https://bank.example\\@evil.example", false),
        ("https://a.example/" + String(repeating: "a", count: 2_030), true),
        ("https://a.example/" + String(repeating: "a", count: 2_031), false),
    ])
    func acceptsWebOnly(address: String, isAccepted: Bool) {
        #expect((URL(webAddress: address) != nil) == isAccepted)
        var draft = LinkDraft(nil)
        draft.address = " \(address)\n"
        #expect(draft.isEmpty || (draft.problem == nil) == isAccepted)
    }

    @Test("주소의 한 마디가 내 앱의 이름과 같을 때만, 이름 배지를 붙여야 한다", arguments: [
        ("https://stockroll.example/rolls/07", "stockroll"), ("https://app.StockRoll.example", "stockroll"),
        ("https://blog.example/stockroll", nil), ("https://notstockroll.example", nil),
    ])
    func findsMyApp(address: String, name: String?) throws {
        #expect(try #require(URL(webAddress: address)).myAppName == name)
    }

    @Test("링크의 라벨만 고쳤을 때는 앱 이름이 남고, 주소를 바꾸면 새 주소로 다시 정해야 한다")
    func keepsAppUnlessAddressChanges() throws {
        let url = try #require(URL(string: "https://old.example/7"))
        var draft = LinkDraft(PhotoLink(id: "link", photoId: "photo", url: url, label: "롤", app: "stockroll"))
        draft.label = "  "
        #expect(draft.content == LinkContent(address: "https://old.example/7", label: nil, app: "stockroll"))
        draft.address = "https://blog.example"
        #expect(draft.content.app == nil)
    }
}

/// `api/README.md`의 `/memos`, `/links`, 다시 보내기, 되돌리기와 같은 규칙인지.
struct MockAttachmentRepositoryTests {
    private let repository: MockPhotoRepository
    private let library: MockLibrary

    init() throws {
        library = try .load()
        repository = MockPhotoRepository(library: library)
    }

    @Test("메모와 링크를 고치고 지웠다가 되돌렸을 때, 원래 글로 돌아오고 다른 사진의 것은 그대로여야 한다")
    func undoRestores() async throws {
        let memo = try #require(library.memos.first { $0.id == "memo-1" })
        let edited = try await repository.editMemo(.update("memo-1", "고친 글"), changeId: "1")
        #expect(edited.items.map(\.body) == ["고친 글"])
        let removed = try await repository.editMemo(.remove("memo-1"), changeId: "2")
        #expect(removed.items.isEmpty)
        // 고친 것을 먼저 되돌리면, 그 뒤에 지운 것을 알린다.
        await #expect(throws: PhotoRepositoryError.changedLater(["photo-40"])) {
            try await repository.undoChange(id: "1", confirmedCount: nil)
        }
        #expect(try await repository.undoChange(id: "2", confirmedCount: nil).memos == edited.items)
        #expect(try await repository.undoChange(id: "1", confirmedCount: nil).memos == [memo])
        #expect(Set(try await repository.memos()) == Set(library.memos))

        _ = try await repository.editLink(.remove("link-1"), changeId: "3")
        let undone = try await repository.undoChange(id: "3", confirmedCount: nil)
        #expect(Set(try #require(undone.links)) == Set(library.links.filter { $0.photoId == "photo-40" }))
        #expect(undone.memos == nil && undone.photoTags == nil)
        #expect(Set(try await repository.links()) == Set(library.links))
    }

    @Test("사진이 없는 날에 메모를 쓰고 고치고 지웠다가 되돌렸을 때, 그날에만 남고 사진과 다른 날은 그대로여야 한다")
    func dayMemoChangesOnlyItsDay() async throws {
        let day = AttachmentOwner.day("2026-10-05")
        let added = try await repository.editMemo(.add(day, "쉬는 날"), changeId: "1")
        let memo = try #require(added.items.first)
        #expect(added.items.count == 1 && memo.targetKind == .day && memo.targetId == "2026-10-05")
        #expect(try await repository.editMemo(.add(day, "쉬는 날"), changeId: "1").items == added.items)
        let edited = try await repository.editMemo(.update(memo.id, "비 온 날"), changeId: "2")
        #expect(edited.items.map(\.body) == ["비 온 날"] && edited.items.map(\.id) == [memo.id])
        #expect(try await repository.editMemo(.remove(memo.id), changeId: "3").items.isEmpty)
        #expect(try await repository.memos() == library.memos)

        await #expect(throws: PhotoRepositoryError.changedLater(["2026-10-05"])) {
            try await repository.undoChange(id: "2", confirmedCount: nil)
        }
        let undone = try await repository.undoChange(id: "3", confirmedCount: nil)
        #expect(undone.memos == edited.items && undone.photos.isEmpty)
        #expect(try await repository.memos() == library.memos + edited.items)
        #expect(try await repository.allPhotos() == library.photos.filter { $0.deletedAt == nil })
    }

    @Test("같은 변경 id로 다시 보냈을 때, 두 번 바꾸지 않고 지금 값을 주며 내용이 다르면 거절해야 한다")
    func replaysSameRequest() async throws {
        let first = try await repository.editMemo(.add(.photo("photo-01"), "글"), changeId: "1")
        let again = try await repository.editMemo(.add(.photo("photo-01"), "글"), changeId: "1")
        #expect(again.items == first.items && again.id == "1" && !again.isUndone)
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.editMemo(.add(.photo("photo-01"), "다른 글"), changeId: "1")
        }
        _ = try await repository.undoChange(id: "1", confirmedCount: nil)
        let undone = try await repository.editMemo(.add(.photo("photo-01"), "글"), changeId: "1")
        #expect(undone.isUndone && undone.items.isEmpty)
    }

    @Test("저장할 수 없는 메모와 링크일 때, 이유를 알리고 아무것도 바꾸지 않아야 한다")
    func rejects() async throws {
        await repository.startPurging(["photo-02"])
        let memos: [(AttachmentEdit<Memo>, PhotoRepositoryError)] = [
            (.add(.photo("photo-01"), " \n"), .memoEmpty),
            (.add(.photo("photo-01"), String(repeating: "가", count: 20_001)), .memoTooLong),
            (.add(.photo("photo-none"), "글"), .photoNotFound("photo-none")),
            (.add(.photo("photo-02"), "글"), .photoPurging(["photo-02"])),
            (.add(.day("2026-2-30"), "글"), .invalidRequest), (.add(.day("2026-02-30"), "글"), .invalidRequest),
            (.remove("memo-none"), .memoNotFound("memo-none")),
        ]
        for (edit, error) in memos {
            await #expect(throws: error) { try await repository.editMemo(edit, changeId: UUID().uuidString) }
        }
        let links: [(AttachmentEdit<PhotoLink>, PhotoRepositoryError)] = [
            (.add(.photo("photo-01"), LinkContent(address: "ftp://a.example", label: nil, app: nil)), .linkURLInvalid),
            (.add(.photo("photo-01"), LinkContent(address: "https://a.example", label: " ", app: nil)), .invalidRequest),
            (.add(.day("2026-10-02"), LinkContent(address: "https://a.example", label: nil, app: nil)), .invalidRequest),
            (.remove("link-none"), .linkNotFound("link-none")),
        ]
        for (edit, error) in links {
            await #expect(throws: error) { try await repository.editLink(edit, changeId: UUID().uuidString) }
        }
        #expect(try await repository.memos() == library.memos)
        #expect(try await repository.links() == library.links)
    }
}

/// 글이 사라지거나, 다른 사진에 저장되거나, 두 번 저장되지 않는지.
@MainActor
struct AttachmentFormTests {
    private let base: MockPhotoRepository
    private let library: MockLibrary

    init() throws {
        library = try .load()
        base = MockPhotoRepository(library: library)
    }

    private func memoForm(_ memoId: Memo.ID? = nil, of owner: AttachmentOwner) -> AttachmentForm<MemoDraft> {
        let memos = library.memos.filter { $0.owner == owner }
        return AttachmentForm(memos.first { $0.id == memoId }, of: owner, among: memos)
    }

    private func store(_ editor: PhotoEditor, _ owner: AttachmentOwner) -> AttachmentForm<MemoDraft>.Store {
        { try await editor.saveMemo($0, of: owner, unchangedFrom: $1, changeId: $2) }
    }

    private func bodies(of owner: AttachmentOwner) async throws -> [String] {
        try await base.memos().filter { $0.owner == owner }.map(\.body)
    }

    private func expectOthersUnchanged(except owner: AttachmentOwner) async throws {
        #expect(try await base.memos().filter { $0.owner != owner } == library.memos.filter { $0.owner != owner })
    }

    @Test("저장에 실패했을 때, 쓴 글이 남고 다시 저장하면 그 사진에만 한 번 저장되어야 한다", arguments: [
        ScriptedRepository.Step.fail, .succeedThenFail,
    ], ["처음 쓴 글", "더 고친 글"])
    func retryKeepsOneMemo(failure: ScriptedRepository.Step, secondText: String) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? failure : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = memoForm(of: .photo("photo-01"))
        form.draft.text = "처음 쓴 글"

        #expect(await !form.save(with: store(editor, .photo("photo-01"))))
        #expect(form.draft.text == "처음 쓴 글" && form.hasUnsavedText && form.isUncertain)
        #expect(form.errorMessage == "메모를 저장하지 못했어요. 쓴 글은 그대로 있어요")
        form.draft.text = secondText
        #expect(await form.save(with: store(editor, .photo("photo-01"))))
        #expect(!form.hasUnsavedText && !form.isUncertain)
        #expect(try await bodies(of: .photo("photo-01")) == [secondText])
        try await expectOthersUnchanged(except: .photo("photo-01"))
    }

    @Test("하루 메모의 응답을 잃고 다시 저장했을 때, 그날에 하나만 남고 다른 날과 사진의 메모는 그대로여야 한다", arguments: [
        "2026-10-05", "2026-10-02",
    ], ["처음 쓴 글", "더 고친 글"])
    func retryKeepsOneDayMemo(day: String, secondText: String) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let owner = AttachmentOwner.day(day)
        let before = try await bodies(of: owner)
        let form = memoForm(of: owner)
        form.draft.text = "처음 쓴 글"
        #expect(await !form.save(with: store(editor, owner)))
        #expect(form.draft.text == "처음 쓴 글" && form.hasUnsavedText && form.isUncertain)
        form.draft.text = secondText
        #expect(await form.save(with: store(editor, owner)))
        #expect(try await bodies(of: owner) == before + [secondText])
        try await expectOthersUnchanged(except: owner)
    }

    @Test("하루 메모를 지웠을 때, 그날에만 되돌리기가 나오고 응답을 잃어도 되돌리면 달력과 모아보기에 다시 보여야 한다", arguments: [
        ScriptedRepository.Step.normal, .fail, .succeedThenFail,
    ])
    func undoDayRemoval(step: ScriptedRepository.Step) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? step : .normal }, undoStep: { $0 == 1 ? step : .normal })
        let editor = PhotoEditor(repository: repository)
        let home = FolderHomeModel(repository: base, editor: editor)
        let memos = Loader(editor: editor) { [base] in try await MemoCollection(photos: base.allPhotos(), memos: base.memos()) }
        let days = Loader(editor: editor) { [base] in try await PhotoDays(photos: base.allPhotos(), memos: base.memos()) }
        await home.loader.load()
        await memos.load()
        await days.load()
        let owner = AttachmentOwner.day("2026-10-02")
        func dayMemoIds() throws -> [Memo.ID] {
            home.loader.applySavedEdits()
            memos.applySavedEdits()
            days.applySavedEdits()
            let ids = try #require(days.value).day(gmtDay("2026-10-02")).memos.map(\.id)
            #expect(memos.value?.entries.filter { $0.day != nil }.map(\.id) == ids)
            #expect(home.loader.value?.dayMemoCount == ids.count)
            return ids
        }
        #expect(try dayMemoIds() == ["memo-4"])

        let form = memoForm("memo-4", of: owner)
        if case .normal = step {} else { #expect(await !form.remove(with: store(editor, owner))) }
        #expect(await form.remove(with: store(editor, owner)))
        #expect(try dayMemoIds().isEmpty)
        #expect(editor.lastRemoved(.memo, of: .day("2026-10-03")) == nil)

        await editor.undo(try #require(editor.lastRemoved(.memo, of: owner)))
        if let failed = editor.lastRemoved(.memo, of: owner) { await editor.undo(failed) }
        #expect(editor.removedAttachments.isEmpty)
        #expect(try dayMemoIds() == ["memo-4"])
        #expect(Set(try await base.memos()) == Set(library.memos))
    }

    @Test("고친 글의 응답을 받지 못하고 또 고쳤을 때, 마지막 글로 남고 처음 글로 되돌려도 다시 저장할 수 있어야 한다", arguments: ["마지막 글", nil])
    func retryKeepsLastEdit(lastText: String?) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = memoForm("memo-1", of: .photo("photo-40"))
        let original = form.draft.text
        form.draft.text = "중간 글"
        #expect(await !form.save(with: store(editor, .photo("photo-40"))))
        form.draft.text = lastText ?? original
        #expect(await form.save(with: store(editor, .photo("photo-40"))))
        #expect(try await bodies(of: .photo("photo-40")) == [lastText ?? original])
        try await expectOthersUnchanged(except: .photo("photo-40"))
    }

    @Test("링크의 응답을 받지 못하고 주소와 라벨을 고쳤을 때, 링크는 하나만 생기고 서버가 다듬은 주소로 보여야 한다")
    func retryKeepsOneLink() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let before = library.links.filter { $0.photoId == "photo-40" }
        let form = AttachmentForm<LinkDraft>(nil, of: .photo("photo-40"), among: before)
        let store: AttachmentForm<LinkDraft>.Store = { try await editor.saveLink($0, of: .photo("photo-40"), unchangedFrom: $1, changeId: $2) }
        form.draft.address = "https://blog.example/1"
        #expect(await !form.save(with: store))
        form.draft.address = "https://blog.example/제주"
        form.draft.label = "제주"
        #expect(await form.save(with: store))
        let links = try await base.links().filter { $0.photoId == "photo-40" }
        #expect(Array(links.dropLast()) == before)
        #expect(links.last?.label == "제주" && links.last?.url.absoluteString == "https://blog.example/%EC%A0%9C%EC%A3%BC")
    }

    @Test("저장하는 동안과 저장한 뒤에 또 눌렀을 때, 메모가 하나만 생겨야 한다", .timeLimit(.minutes(1)))
    func repeatedTapsSaveOnce() async throws {
        let repository = ScriptedRepository(base: base, editStep: { _ in .wait })
        let editor = PhotoEditor(repository: repository)
        let form = memoForm(of: .photo("photo-01"))
        form.draft.text = "글"
        let saving = Task { await form.save(with: store(editor, .photo("photo-01"))) }
        await repository.editGate.waitForCalls(1)
        #expect(await !form.save(with: store(editor, .photo("photo-01"))))
        await repository.editGate.open(1)
        #expect(await saving.value)
        #expect(await !form.save(with: store(editor, .photo("photo-01"))))
        #expect(await repository.editCalls.count == 1)
        #expect(try await bodies(of: .photo("photo-01")) == ["글"])
    }

    @Test("저장할 수 없는 글일 때, 보내지 않고 이유를 알리며 글은 남아야 한다")
    func rejectsBeforeSending() async throws {
        let repository = ScriptedRepository(base: base)
        let editor = PhotoEditor(repository: repository)
        let memo = memoForm(of: .photo("photo-01"))
        memo.draft.text = " \n"
        #expect(!memo.canSave && !memo.hasUnsavedText)
        // 이모지 하나가 UTF-16으로 2자다.
        memo.draft.text = String(repeating: "🐶", count: 10_001)
        #expect(await !memo.save(with: store(editor, .photo("photo-01"))))
        #expect(memo.errorMessage == "메모는 20,000자까지 쓸 수 있어요. 지금은 20,002자예요")
        #expect(memo.hasUnsavedText)

        let link = AttachmentForm<LinkDraft>(nil, of: .photo("photo-01"), among: [])
        link.draft.address = "blog.example"
        #expect(await !link.save(with: { try await editor.saveLink($0, of: .photo("photo-01"), unchangedFrom: $1, changeId: $2) }))
        #expect(link.errorMessage?.hasPrefix("http://나 https://로 시작하는 주소만") == true)
        #expect(await repository.editCalls.count == 0)
    }

    @Test("완전히 지우는 중인 사진이거나 다른 곳에서 지운 메모일 때, 쓴 글이 남고 할 수 있는 일을 알려야 한다")
    func rejectedSaveKeepsText() async throws {
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        await loader.load()
        _ = try await base.editMemo(.remove("memo-1"), changeId: "elsewhere")
        let form = memoForm("memo-1", of: .photo("photo-40"))
        form.draft.text = "고친 글"
        #expect(await !form.save(with: store(editor, .photo("photo-40"))))
        #expect(form.errorMessage == "다른 곳에서 지운 메모예요. 다시 저장하면 새 메모로 남아요")
        loader.applySavedEdits()
        #expect(loader.value?.info(of: "photo-40")?.memos.isEmpty == true)
        #expect(await form.save(with: store(editor, .photo("photo-40"))))
        #expect(try await bodies(of: .photo("photo-40")) == ["고친 글"])

        await base.startPurging(["photo-21"])
        let purging = memoForm("memo-2", of: .photo("photo-21"))
        purging.draft.text = "고친 글"
        #expect(await !purging.save(with: store(editor, .photo("photo-21"))))
        #expect(purging.errorMessage == "완전히 지우는 중인 사진이라 메모를 바꿀 수 없어요")
        #expect(!purging.canSave && !purging.canRemove && purging.hasUnsavedText)
    }

    @Test("지우기에 실패한 뒤 글을 고쳐 저장했을 때, 앞의 지우기를 다시 보내지 않고 고친 글이 남아야 한다", arguments: [
        ScriptedRepository.Step.fail, .succeedThenFail,
    ])
    func savingAfterFailedRemoval(failure: ScriptedRepository.Step) async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? failure : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = memoForm("memo-1", of: .photo("photo-40"))
        #expect(await !form.remove(with: store(editor, .photo("photo-40"))))
        #expect(form.errorMessage == "메모를 지우지 못했어요. 다시 시도해 주세요")
        form.draft.text = "남길 글"
        let isSaved = await form.save(with: store(editor, .photo("photo-40")))
        if case .fail = failure {
            // 지워지지 않았으므로 같은 메모를 고친다.
            #expect(isSaved)
            #expect(try await base.memos().filter { $0.owner == .photo("photo-40") }.map(\.id) == ["memo-1"])
        } else {
            #expect(!isSaved)
            #expect(await form.save(with: store(editor, .photo("photo-40"))))
        }
        #expect(try await bodies(of: .photo("photo-40")) == ["남길 글"])
    }

    /// 대상이 없어졌다는 안내가 나온 뒤에, 처음 글 그대로여도 안내대로 저장할 수 있는지.
    private func expectSavesAsNew<Draft>(_ form: AttachmentForm<Draft>, with store: AttachmentForm<Draft>.Store) async {
        #expect(form.itemId == nil && form.canSave && form.hasUnsavedText)
        #expect(form.errorMessage == "다른 곳에서 지운 \(Draft.kind.name)예요. 다시 저장하면 새 \(Draft.kind.name)로 남아요")
        #expect(await form.save(with: store))
    }

    @Test("지우기의 응답을 받지 못하고 글을 그대로 저장했을 때, 닫기 전에 묻고 다시 저장하면 새로 남아야 한다")
    func savingSameTextAfterLostRemoval() async throws {
        let memoEditor = PhotoEditor(repository: ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }))
        let memo = memoForm("memo-1", of: .photo("photo-40"))
        let text = memo.draft.text
        #expect(await !memo.remove(with: store(memoEditor, .photo("photo-40"))))
        #expect(await !memo.save(with: store(memoEditor, .photo("photo-40"))))
        await expectSavesAsNew(memo, with: store(memoEditor, .photo("photo-40")))
        #expect(try await bodies(of: .photo("photo-40")) == [text])

        let linkEditor = PhotoEditor(repository: ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }))
        let links = library.links.filter { $0.photoId == "photo-21" }
        let original = try #require(links.first { $0.id == "link-3" })
        let link = AttachmentForm<LinkDraft>(original, of: .photo("photo-21"), among: links)
        let linkStore: AttachmentForm<LinkDraft>.Store = { try await linkEditor.saveLink($0, of: .photo("photo-21"), unchangedFrom: $1, changeId: $2) }
        #expect(await !link.remove(with: linkStore))
        #expect(await !link.save(with: linkStore))
        await expectSavesAsNew(link, with: linkStore)
        let saved = try await base.links().filter { $0.photoId == "photo-21" }
        #expect(saved.map(\.url) == links.map(\.url) && !saved.contains { $0.id == "link-3" })
    }

    @Test("다른 곳에서 지운 메모라는 안내를 본 뒤 처음 글로 돌려놓았을 때, 다시 저장할 수 있어야 한다")
    func savingOriginalTextAfterRemovalElsewhere() async throws {
        let editor = PhotoEditor(repository: base)
        _ = try await base.editMemo(.remove("memo-1"), changeId: "elsewhere")
        let form = memoForm("memo-1", of: .photo("photo-40"))
        let text = form.draft.text
        form.draft.text = "고친 글"
        #expect(await !form.save(with: store(editor, .photo("photo-40"))))
        form.draft.text = text
        #expect(form.canSave && form.hasUnsavedText)
        #expect(await form.save(with: store(editor, .photo("photo-40"))))
        #expect(try await bodies(of: .photo("photo-40")) == [text])
    }

    @Test("지우기의 응답을 받지 못하고 저장도 실패한 뒤 다시 지웠을 때, 되돌릴 수 있어야 한다")
    func removingAgainKeepsUndo() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : $0 == 2 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = memoForm("memo-1", of: .photo("photo-40"))
        #expect(await !form.remove(with: store(editor, .photo("photo-40"))))
        #expect(await !form.save(with: store(editor, .photo("photo-40"))))
        #expect(await form.remove(with: store(editor, .photo("photo-40"))))
        await editor.undo(try #require(editor.lastRemoved(.memo, of: .photo("photo-40"))))
        #expect(editor.removedAttachments.isEmpty)
        #expect(Set(try await base.memos()) == Set(library.memos))
    }

    @Test("링크의 응답을 받지 못한 사이 다른 기기가 같은 사진에 링크를 더했을 때, 그 링크를 덮어쓰지 않아야 한다")
    func keepsLinkAddedElsewhere() async throws {
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal })
        let editor = PhotoEditor(repository: repository)
        let form = AttachmentForm<LinkDraft>(nil, of: .photo("photo-01"), among: [])
        let store: AttachmentForm<LinkDraft>.Store = { try await editor.saveLink($0, of: .photo("photo-01"), unchangedFrom: $1, changeId: $2) }
        form.draft.address = "https://mine.example/1"
        #expect(await !form.save(with: store))
        let other = LinkContent(address: "https://other.example/keep", label: nil, app: nil)
        _ = try await base.editLink(.add(.photo("photo-01"), other), changeId: "elsewhere")
        form.draft.address = "https://mine.example/2"
        #expect(await form.save(with: store))
        // 어느 것이 내 링크인지 알 수 없어 앞의 것도 남는다. 남은 것은 지울 수 있지만 덮어쓴 것은 찾을 수 없다.
        let addresses = try await base.links().filter { $0.photoId == "photo-01" }.map(\.url.absoluteString)
        #expect(addresses == ["https://mine.example/1", "https://other.example/keep", "https://mine.example/2"])
    }

    @Test("링크의 라벨만 썼을 때도, 닫기 전에 묻고 저장하면 주소가 필요하다고 알려야 한다", arguments: [nil, "link-3"])
    func labelOnlyIsUnsaved(linkId: PhotoLink.ID?) async throws {
        let links = library.links.filter { $0.photoId == "photo-21" }
        let form = AttachmentForm<LinkDraft>(links.first { $0.id == linkId }, of: .photo("photo-21"), among: links)
        form.draft.address = ""
        form.draft.label = "새 라벨"
        #expect(form.hasUnsavedText)
        #expect(await !form.save(with: { _, _, _ in
            Issue.record("주소가 없는 링크를 보냈다")
            return []
        }))
        #expect(form.errorMessage?.hasPrefix("http://나 https://로 시작하는 주소만") == true)
        form.draft.label = " "
        #expect(!form.hasUnsavedText && !form.canSave)
    }

    @Test("지운 메모를 되돌렸을 때, 실패해도 다시 되돌릴 수 있고 응답만 받지 못했어도 메모가 다시 보여야 한다", arguments: [
        ScriptedRepository.Step.normal, .fail, .succeedThenFail,
    ])
    func undoRemoval(step: ScriptedRepository.Step) async throws {
        let repository = ScriptedRepository(base: base, undoStep: { $0 == 1 ? step : .normal })
        let editor = PhotoEditor(repository: repository)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        let home = FolderHomeModel(repository: base, editor: editor)
        let memos = Loader(editor: editor) { [base] in try await MemoCollection(photos: base.allPhotos(), memos: base.memos()) }
        await loader.load()
        await home.loader.load()
        await memos.load()
        func applyAll() {
            loader.applySavedEdits()
            home.loader.applySavedEdits()
            memos.applySavedEdits()
        }

        #expect(await memoForm("memo-1", of: .photo("photo-40")).remove(with: store(editor, .photo("photo-40"))))
        applyAll()
        #expect(loader.value?.info(of: "photo-40")?.memos.isEmpty == true)
        #expect(home.loader.value?.memoPhotoCount == 2)
        #expect(memos.value?.photoIds == ["photo-21", "photo-55"])
        #expect(editor.lastRemoved(.memo, of: .photo("photo-21")) == nil && editor.lastRemoved(.link, of: .photo("photo-40")) == nil)

        await editor.undo(try #require(editor.lastRemoved(.memo, of: .photo("photo-40"))))
        if case .normal = step {} else {
            let failed = try #require(editor.lastRemoved(.memo, of: .photo("photo-40")))
            #expect(failed.message == "메모를 되돌리지 못했어요. 다시 시도해 주세요")
            await editor.undo(failed)
        }
        applyAll()
        #expect(editor.removedAttachments.isEmpty)
        #expect(loader.value?.info(of: "photo-40")?.memos.map(\.id) == ["memo-1"])
        #expect(home.loader.value?.memoPhotoCount == 3)
        #expect(memos.value?.photoIds == ["photo-21", "photo-40", "photo-55"])
        #expect(Set(try await base.memos()) == Set(library.memos))
    }

    @Test("메모와 링크를 쓰고 고쳤을 때, 다시 읽지 않아도 사진 정보, 메모 모아보기, 폴더 홈에 바로 보여야 한다")
    func everyScreenFollows() async throws {
        let editor = PhotoEditor(repository: base)
        let loader = PhotoLibrary.loader(repository: base, editor: editor)
        let home = FolderHomeModel(repository: base, editor: editor)
        let memos = Loader(editor: editor) { [base] in try await MemoCollection(photos: base.allPhotos(), memos: base.memos()) }
        await loader.load()
        await home.loader.load()
        await memos.load()
        _ = try await editor.saveMemo(.add(.photo("photo-01"), "새 글"), of: .photo("photo-01"), changeId: "1")
        _ = try await editor.saveMemo(.update("memo-3", "고친 글"), of: .photo("photo-55"), changeId: "2")
        let content = LinkContent(address: "https://stockroll.example/8", label: "롤 #08", app: "stockroll")
        _ = try await editor.saveLink(.add(.photo("photo-01"), content), of: .photo("photo-01"), changeId: "3")
        loader.applySavedEdits()
        home.loader.applySavedEdits()
        memos.applySavedEdits()
        #expect(loader.value?.info(of: "photo-01")?.memos.map(\.body) == ["새 글"])
        #expect(loader.value?.info(of: "photo-01")?.links.map(\.app) == ["stockroll"])
        #expect(loader.value?.info(of: "photo-40")?.links.count == 2)
        #expect(home.loader.value?.memoPhotoCount == 4)
        #expect(memos.value?.entries.map(\.memo.body).prefix(2) == ["고친 글", "새 글"])
    }
}

@MainActor
struct AttachmentSheetTests {
    private func screen(_ repository: any PhotoRepository, _ photoId: Photo.ID) throws -> HostedScreen {
        try HostedScreen(PhotoScreen(
            photoId: photoId, photoIds: [photoId], origin: "받은 편지함",
            repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ))
    }

    @Test("쓰던 메모를 두고 닫을 때, 먼저 묻고 계속 쓰면 글이 남으며, 저장됐는지 모르는 채로 닫으면 저장된 값을 보여줘야 한다", .timeLimit(.minutes(1)))
    func asksBeforeClosing() async throws {
        let base = MockPhotoRepository(library: try .load())
        let repository = ScriptedRepository(base: base, editStep: { _ in .succeedThenFail })
        let screen = try screen(repository, "photo-01")
        try await screen.tap("메모 추가")
        #expect(try await !screen.find("저장").isEnabled)
        try await waitUntil { screen.window.descendant(UITextView.self) != nil }
        let sheet = try #require(screen.window.rootViewController?.presentedViewController)
        #expect(!sheet.isModalInPresentation)
        try #require(screen.window.descendant(UITextView.self)).insertText("쓰던 글")
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        // 쓰던 글이 있으면 쓸어 내려도 닫히지 않는다. 묻는 건 닫기 버튼이 맡는다.
        #expect(sheet.isModalInPresentation)
        #expect(!screen.exists("메모 지우기"))
        try await screen.tap("닫기")
        try await screen.find("저장하지 않은 글이 있어요. 닫으면 사라져요")
        try await screen.tap("계속 쓰기")
        try await waitUntil { screen.window.descendant(UITextView.self)?.text == "쓰던 글" }
        try await screen.tap("저장")
        try await screen.find("메모를 저장하지 못했어요. 쓴 글은 그대로 있어요")
        #expect(screen.window.descendant(UITextView.self)?.text == "쓰던 글")
        try await screen.tap("닫기")
        try await screen.tap("저장하지 않고 닫기")
        // 응답만 받지 못했고 실제로는 저장돼 있었다.
        try await screen.find("쓰던 글")
        try await waitUntil { !screen.exists("메모 추가") }
        #expect(try await base.memos().filter { $0.targetId == "photo-01" }.count == 1)
    }

    @Test("메모를 쓰는 동안 뒤의 사진이 옆 사진으로 넘어갔을 때, 쓰던 글은 그대로이고 처음 연 사진에만 저장되어야 한다", .timeLimit(.minutes(1)))
    func memoStaysWithOpenedPhoto() async throws {
        let base = MockPhotoRepository(library: try .load())
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-01", photoIds: ["photo-01", "photo-02"], origin: "받은 편지함",
            repository: base, editor: PhotoEditor(repository: base), showsInfo: true
        ))
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == "2장 중 1번째" } }
        // 시트가 뒤를 가리면 VoiceOver가 넘기는 사진을 찾지 못해, 시트를 열기 전에 잡아 둔다.
        let pager = try #require(screen.elements.first { $0.accessibilityValue == "2장 중 1번째" })
        try await screen.tap("메모 추가")
        try await waitUntil { screen.window.descendant(UITextView.self) != nil }
        try #require(screen.window.descendant(UITextView.self)).insertText("첫 사진의 글")
        pager.accessibilityIncrement()
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        #expect(screen.window.descendant(UITextView.self)?.text == "첫 사진의 글")
        try await screen.tap("저장")
        try await waitUntil { screen.window.descendant(UITextView.self) == nil }
        // 뒤의 사진은 정말 넘어가 있었다.
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == "2장 중 2번째" } }

        let memos = try await base.memos()
        #expect(memos.filter { $0.targetId == "photo-01" }.map(\.body) == ["첫 사진의 글"])
        #expect(!memos.contains { $0.targetId == "photo-02" })
    }

    @Test("링크를 지웠을 때, 정보 화면에서 되돌릴 수 있고 글을 고치던 중이면 지우기 전에 물어야 한다", .timeLimit(.minutes(1)))
    func removesAndRestores() async throws {
        let base = MockPhotoRepository(library: try .load())
        let screen = try screen(base, "photo-21")
        try await screen.tap("cafe.example 링크 고치기")
        try await screen.tap("링크 지우기")
        try await screen.find("링크를 지웠어요")
        #expect(try await !base.links().contains { $0.id == "link-3" })
        try await screen.tap("지운 링크 되돌리기")
        try await screen.find("cafe.example 링크 고치기")
        try await waitUntil { !screen.exists("링크를 지웠어요") }

        try await waitUntil { screen.window.descendant(UITextField.self) == nil }
        try await screen.tap("cafe.example 링크 고치기")
        try await waitUntil { screen.window.descendant(UITextField.self) != nil }
        try #require(screen.window.descendant(UITextField.self)).insertText("2")
        try await waitUntil { screen.element("저장")?.isEnabled == true }
        try await screen.tap("링크 지우기")
        try await screen.find("저장하지 않고 지우기")
        #expect(try await base.links().contains { $0.id == "link-3" })
        try await screen.tap("저장하지 않고 지우기")
        try await screen.find("링크를 지웠어요")
    }
    @Test("웹 주소가 아닌 링크가 저장돼 있을 때, 눌러도 열리지 않고 고칠 수는 있어야 한다", .timeLimit(.minutes(1)))
    func opensWebOnly() async throws {
        var library = try MockLibrary.load()
        let unsafe = try #require(URL(string: "stockroll://rolls/07"))
        // 서버가 한글을 바꿔 저장하면 보낼 수 있는 길이를 넘을 수 있다. 그래도 열려야 한다.
        let long = try #require(URL(string: "https://blog.example/" + String(repeating: "%EC", count: 1_000)))
        library.links = [
            PhotoLink(id: "unsafe", photoId: "photo-21", url: unsafe, label: "앱 주소", app: nil),
            PhotoLink(id: "long", photoId: "photo-21", url: long, label: "긴 주소", app: nil),
        ]
        let screen = try screen(MockPhotoRepository(library: library), "photo-21")
        #expect(try await !screen.find("앱 주소").isEnabled)
        #expect(try await screen.find("긴 주소").isEnabled)
        #expect(try await screen.find("앱 주소 링크 고치기").isEnabled)
    }
}
