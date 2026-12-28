import Foundation
import Testing
@testable import Chaenpics

/// 여행 폴더의 블로그 글 주소(api/README "여행 폴더의 블로그 글 주소")의 주소 검사, 보내기, 되돌리기.
/// 목데이터: 맨 위 `여행` 아래 `2026.10 제주`(여행), 그 아래 `1일차`(여행 아님), 맨 위 `간직`(여행 아님).
@MainActor
struct FolderBlogTests {
    private static let address = "https://example.com/jeju"

    private static func folder(_ id: Folder.ID, in repository: any PhotoRepository) async throws -> Folder {
        try #require(try await repository.folders().first { $0.id == id })
    }

    // MARK: 주소

    @Test("https를 빼고 적었을 때, 보낼 주소는 https가 붙고 앞뒤 공백이 빠져야 한다")
    func addressAddsScheme() {
        #expect(FolderBlogAddress("  example.com/trip \n").text == "https://example.com/trip")
        #expect(FolderBlogAddress("http://example.com").text == "http://example.com")
        // 쌍점 뒤가 숫자면 포트다.
        #expect(FolderBlogAddress("example.com:8080/a").text == "https://example.com:8080/a")
        #expect(FolderBlogAddress("example.com/trip").problem == nil)
        #expect(FolderBlogAddress("   ").isEmpty)
    }

    @Test("서버가 거절할 주소일 때, 보내기 전에 까닭 하나로 막아야 한다")
    func addressProblems() {
        #expect(FolderBlogAddress("ftp://example.com").problem == .notWeb)
        #expect(FolderBlogAddress("javascript:alert(1)").problem == .notWeb)
        #expect(FolderBlogAddress("https://exa mple.com").problem == .hasSpace)
        #expect(FolderBlogAddress("https://example.com/a\tb").problem == .hasSpace)
        #expect(FolderBlogAddress("https://me:secret@example.com").problem == .hasAccount)
        #expect(FolderBlogAddress("https://").problem == .malformed)
        #expect(FolderBlogAddress("https://example.com/" + String(repeating: "a", count: 2_000)).problem == .tooLong)
    }

    @Test("한글이 든 주소일 때, 서버처럼 %로 바꾼 길이로 재서 적은 글자는 2,000자보다 적어도 막아야 한다")
    func addressLengthCountsPercentEncoding() {
        // 한글 한 글자는 %EA%B0%80처럼 9자다. 적은 그대로는 242자, 서버가 저장할 모양은 2,018자다.
        let korean = FolderBlogAddress("https://example.com/" + String(repeating: "가", count: 222))
        #expect(korean.text.utf16.count < FolderBlogAddress.maxLength)
        #expect(korean.problem == .tooLong)
        #expect(FolderBlogAddress("https://example.com/" + String(repeating: "가", count: 219)).problem == nil)
        #expect(FolderBlogAddress.Problem.tooLong.message == "주소가 너무 길어요")
    }

    @Test("남은 주소가 http나 https가 아닐 때, 앱은 열지 않아야 한다")
    func opensOnlyWeb() async throws {
        let jeju = try await Self.folder("folder-jeju", in: MockPhotoRepository(library: try .load()))
        #expect(jeju.linkingBlog(Self.address).blogLink?.absoluteString == Self.address)
        #expect(jeju.linkingBlog("javascript:alert(1)").blogLink == nil)
        #expect(jeju.linkingBlog("file:///etc/hosts").blogLink == nil)
        #expect(jeju.blogLink == nil)
    }

    // MARK: 저장소

    @Test("여행 폴더일 때만 붙이고, 여행 밖의 폴더에 남은 주소는 뺄 수만 있어야 한다")
    func onlyTripsLink() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let linked = try await repository.setFolderBlogUrl("folder-jeju", to: Self.address, changeId: PhotoChange.newId())
        #expect(linked.blogUrl == Self.address)
        #expect(try await Self.folder("folder-jeju", in: repository).blogUrl == Self.address)

        await #expect(throws: PhotoRepositoryError.folderNotTrip) {
            try await repository.setFolderBlogUrl("folder-jeju-day1", to: Self.address, changeId: PhotoChange.newId())
        }
        await #expect(throws: PhotoRepositoryError.folderNotTrip) {
            try await repository.setFolderBlogUrl("folder-keep", to: Self.address, changeId: PhotoChange.newId())
        }
        // `여행`의 이름을 바꾸면 그 아래는 여행이 아니다. 붙어 있던 주소는 그대로 두고 빼기만 된다.
        _ = try await repository.renameFolder("folder-travel", to: "다녀온 곳")
        await #expect(throws: PhotoRepositoryError.folderNotTrip) {
            try await repository.setFolderBlogUrl("folder-jeju", to: "https://example.com/other", changeId: PhotoChange.newId())
        }
        #expect(try await Self.folder("folder-jeju", in: repository).blogUrl == Self.address)
        _ = try await repository.setFolderBlogUrl("folder-jeju", to: nil, changeId: PhotoChange.newId())
        #expect(try await Self.folder("folder-jeju", in: repository).blogUrl == nil)
    }

    @Test("같은 변경 id로 다시 보냈을 때, 처음 답을 주고 두 번 쓰지 않아야 한다")
    func resendSameChange() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let changeId = PhotoChange.newId()
        let first = try await repository.setFolderBlogUrl("folder-jeju", to: Self.address, changeId: changeId)
        let again = try await repository.setFolderBlogUrl("folder-jeju", to: Self.address, changeId: changeId)
        #expect(first == again)
        await #expect(throws: PhotoRepositoryError.changeIdReused) {
            try await repository.setFolderBlogUrl("folder-jeju", to: nil, changeId: changeId)
        }
    }

    // MARK: 보내기와 되돌리기

    @Test("붙이기가 저장됐을 때, 되돌리기 알림이 남고 되돌리면 붙이기 전으로 돌아가야 한다")
    func linkThenUndo() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let linker = FolderBlogLinker(repository: repository)
        let jeju = try await Self.folder("folder-jeju", in: repository)

        #expect(await linker.send(jeju, url: Self.address))
        let done = try #require(linker.done.last)
        #expect(done.summary == "블로그 글을 연결했어요")
        #expect(done.undoPrompt(in: linker).detail == "2026.10 제주 폴더의 블로그 글을 빼요")
        #expect(linker.changeCount == 1)

        try await linker.undo(done)
        #expect(try await Self.folder("folder-jeju", in: repository).blogUrl == nil)
        #expect(linker.done.isEmpty)
        #expect(linker.changeCount == 2)
    }

    @Test("그사이 다른 기기가 주소를 또 바꿨을 때, 되돌리기는 아무것도 바꾸지 않고 폴더가 바뀌었다고 알려야 한다")
    func undoBlockedByLaterChange() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let linker = FolderBlogLinker(repository: repository)
        let jeju = try await Self.folder("folder-jeju", in: repository)
        #expect(await linker.send(jeju, url: Self.address))
        let done = try #require(linker.done.last)
        _ = try await repository.setFolderBlogUrl("folder-jeju", to: "https://example.com/later", changeId: PhotoChange.newId())

        let form = UndoForm(laterChange: done.undoPrompt(in: linker).laterChange)
        #expect(!(await form.undo(with: { try await linker.undo(done) }, fileName: { _ in nil })))
        #expect(form.errorMessage == "그 뒤에 폴더가 바뀌어 하나도 되돌리지 않았어요")
        #expect(try await Self.folder("folder-jeju", in: repository).blogUrl == "https://example.com/later")
    }

    @Test("인터넷이 없어 저장하지 못했을 때, 보이던 주소로 돌아가고 알림창에 까닭을 남겨야 한다")
    func offlineRevertsShownAddress() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library, trouble: .init(failedEditCount: 1))
        let editor = PhotoEditor(repository: repository)
        let loader = Loader(editor: editor) { [repository] in
            try await FolderDetail(
                folderId: "folder-travel", folders: repository.folders(), photos: repository.allPhotos(), tags: [], photoTags: [],
                similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
            )
        }
        await loader.load()
        let jeju = try await Self.folder("folder-jeju", in: repository)

        await loader.linkBlog(jeju, to: Self.address)

        let trip = try #require(loader.value?.trips.flatMap(\.trips).first { $0.id == "folder-jeju" })
        #expect(trip.card.folder.blogUrl == nil)
        #expect(editor.folderBlogLinker.failure == .init(title: "블로그 글을 연결하지 못했어요", message: "다시 시도해 주세요"))
        #expect(editor.folderBlogLinker.done.isEmpty)
    }

    @Test("여행 목록을 다시 읽었을 때, 저장한 주소가 그 여행에 보여야 한다")
    func savedAddressShowsInTripList() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let editor = PhotoEditor(repository: repository)
        let loader = Loader(editor: editor) { [repository] in
            try await FolderDetail(
                folderId: "folder-travel", folders: repository.folders(), photos: repository.allPhotos(), tags: [], photoTags: [],
                similarGroups: [], similarMembers: [], inboxId: "folder-inbox"
            )
        }
        await loader.load()
        let jeju = try await Self.folder("folder-jeju", in: repository)

        await loader.linkBlog(jeju, to: Self.address)
        await loader.load()

        let trip = try #require(loader.value?.trips.flatMap(\.trips).first { $0.id == "folder-jeju" })
        #expect(trip.card.folder.blogLink?.absoluteString == Self.address)
    }

    @Test("메뉴는 여행이면 붙이기나 바꾸기를, 주소가 있으면 빼기를 두어야 한다")
    func menuItems() async throws {
        let jeju = try await Self.folder("folder-jeju", in: MockPhotoRepository(library: try .load()))
        let empty = FolderBlogMenu(folder: jeju, isTrip: true, edit: {}, unlink: {})
        #expect(empty.edit != nil && empty.unlink == nil)
        let linked = FolderBlogMenu(folder: jeju.linkingBlog(Self.address), isTrip: true, edit: {}, unlink: {})
        #expect(linked.edit != nil && linked.unlink != nil)
        let leftOver = FolderBlogMenu(folder: jeju.linkingBlog(Self.address), isTrip: false, edit: {}, unlink: {})
        #expect(leftOver.edit == nil && leftOver.unlink != nil)
    }
}
