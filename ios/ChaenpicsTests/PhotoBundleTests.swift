import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// RAW와 JPEG 묶음(같은 `bundleId`)이 그리드, 고르기, 사진 화면, 내보내기에서 어떻게 보이고 다뤄지는지.
/// 목데이터는 고치지 않고, 받은 편지함의 photo-06에 RAW 한 장을 붙여 쓴다.
@MainActor
struct PhotoBundleTests {
    private static let bundleId = "bundle-06"

    /// photo-06(HEIC)에 같은 묶음의 RAW를 더한 목데이터.
    private static func bundledLibrary() throws -> MockLibrary {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-06" })
        library.photos[index].bundleId = bundleId
        library.photos.insert(raw(of: library.photos[index]), at: index + 1)
        return library
    }

    private static func raw(of jpeg: Photo, id: String = "photo-06-raw") -> Photo {
        let sha256 = String(repeating: "ab", count: 32)
        return Photo(
            id: id, folderId: jpeg.folderId, sha256: sha256, r2Key: "originals/\(sha256).dng", thumbSmKey: jpeg.thumbSmKey,
            thumbLgKey: jpeg.thumbLgKey, mime: "image/x-adobe-dng", bytes: 25_000_000, width: jpeg.width, height: jpeg.height,
            durationMs: nil, kind: .photo, liveVideoKey: nil, bundleId: jpeg.bundleId, favorite: false, filmStock: nil, rollNo: nil,
            takenAtOriginal: jpeg.takenAtOriginal, takenAtOverride: nil, tzOffset: jpeg.tzOffset, lat: jpeg.lat, lng: jpeg.lng,
            locationOverride: nil, placeName: jpeg.placeName, source: .photoLibrary, sourceAssetId: jpeg.sourceAssetId,
            fileName: "IMG_4042.DNG", importedAt: jpeg.importedAt, exifJson: nil, deletedAt: nil
        )
    }

    // MARK: 그리드

    @Test("같은 묶음 번호의 사진은 JPEG가 표지인 한 칸이 되고, RAW가 먼저 와도 처음 나온 자리에 놓여야 한다")
    func cellsFoldBundle() throws {
        var jpeg = Photo.exported("jpeg", data: Data([1]))
        jpeg.bundleId = "b"
        let raw = Self.raw(of: jpeg, id: "raw")
        let other = Photo.exported("other", data: Data([2]))

        let cells = PhotoGridCell.cells([raw, other, jpeg])

        #expect(cells.map(\.id) == ["jpeg", "other"])
        #expect(cells[0].photos.map(\.id) == ["jpeg", "raw"], "칸을 고르면 둘 다 대상이다")
        #expect(cells[0].badgeText == "RAW")
        #expect(cells[1].badgeText == nil)
    }

    @Test("묶음에서 하나만 남으면 혼자 보이고, 남은 것이 RAW면 RAW 표시를 달아야 한다")
    func loneMembers() {
        var jpeg = Photo.exported("jpeg", data: Data([1]))
        jpeg.bundleId = "b"
        let raw = Self.raw(of: jpeg, id: "raw")

        #expect(PhotoGridCell.cells([jpeg]).map(\.badgeText) == [nil])
        #expect(PhotoGridCell.cells([raw]).map(\.badgeText) == ["RAW"])
    }

    @Test("폴더 그리드에서 묶음은 한 칸이고, 위에 적는 장 수와 고른 장 수는 사진 장수로 세야 한다")
    func folderGridCountsPhotos() throws {
        let library = try Self.bundledLibrary()
        let detail = try FolderDetail(
            folderId: "folder-inbox", folders: library.folders, photos: library.photos, tags: library.tags,
            photoTags: library.photoTags, similarGroups: library.similarGroups, similarMembers: library.similarMembers,
            inboxId: "folder-inbox"
        )
        let grid = detail.grid(filter: .init(), expandedStackIds: [])
        #expect(grid.photoCount == 11)
        #expect(grid.cells.count == 10)
        #expect(!grid.photoIds.contains("photo-06-raw"), "사진 화면도 표지만 넘긴다")

        var selection = PhotoSelection()
        let cell = try #require(grid.cells.first { $0.id == "photo-06" })
        selection.toggle(cell)
        let selected = selection.selected(in: grid.cells)
        #expect(selected.photos.map(\.id) == ["photo-06", "photo-06-raw"])
        #expect(selected.summary.hasPrefix("2장 선택"))
        #expect(BatchTarget(action: .trash, photos: selected.photos).changingPhotos.count == 2)
    }

    // MARK: 사진 화면

    @Test("사진 화면에서 묶음은 한 장으로 넘기고 JPEG와 RAW를 바꿔 볼 수 있으며, 이것만 지우면 다른 하나는 남아야 한다", .timeLimit(.minutes(1)))
    func photoScreenTrashesOnlyShown() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.find("IMG_4042.HEIC · \(library.photos.first { $0.id == "photo-06" }!.bytes.byteText)")
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == "10장 중 6번째" } }
        try await screen.tap("RAW")
        try await screen.find("IMG_4042.DNG · \(25_000_000.byteText)")
        // RAW를 보고 있어도 별은 표지의 것이고, 누르면 묶음 전체에 붙는다.
        try await screen.tap("즐겨찾기")
        try await waitUntil {
            let favorites = (try? await repository.allPhotos().filter(\.favorite).map(\.id)) ?? []
            return favorites.contains("photo-06") && favorites.contains("photo-06-raw")
        }

        try await screen.tap("이 묶음 삭제")
        try await screen.find("묶음 전체 지우기 · 2장")
        try await screen.tap("이것만 지우기 · RAW")
        try await screen.tap("1장 휴지통으로 보내기")

        try await waitUntil { (try? await repository.trashedPhotos().map(\.photo.id)) == ["photo-06-raw"] }
        let remaining = try await repository.allPhotos().map(\.id)
        #expect(remaining.contains("photo-06"), "RAW만 지워도 JPEG는 남는다")
        #expect(!remaining.contains("photo-06-raw"))
    }

    @Test("묶음 지우기에서 고른 것이 장 수 확인에 그대로 넘어가야 한다. 전체는 묶음의 사진 전부, 이것만은 보고 있는 한 장이다")
    func bundleTrashChoiceTargets() throws {
        let library = try Self.bundledLibrary()
        let members = library.photos.filter { $0.bundleId == Self.bundleId }
        #expect(members.map(\.id) == ["photo-06", "photo-06-raw"])
        let raw = try #require(members.last)
        let choice = BundleTrashChoice(members: members, shown: raw)

        #expect(choice.title(.all) == "묶음 전체 지우기 · 2장")
        #expect(choice.title(.shownOnly) == "이것만 지우기 · RAW")
        #expect(choice.target(.all) == BatchTarget(action: .trash, photos: members))
        #expect(choice.target(.shownOnly) == BatchTarget(action: .trash, photos: [raw]))
    }

    @Test("묶음에서 RAW를 고른 뒤 정보를 닫으면, 보이는 그림처럼 표지로 돌아가 이것만 지우기가 표지를 가리켜야 한다", .timeLimit(.minutes(1)))
    func closingInfoShowsCover() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("RAW")
        try await screen.find("IMG_4042.DNG · \(25_000_000.byteText)")
        try await screen.tap("정보 닫기")
        try await waitUntil { !screen.exists("정보") }
        try await screen.tap("이 묶음 삭제")
        try await screen.find("이것만 지우기 · HEIC")
        try await screen.cancelDialog()

        // 다시 열면 표지의 정보다.
        try await screen.tap("정보 보기")
        try await screen.find("IMG_4042.HEIC · \(library.photos.first { $0.id == "photo-06" }!.bytes.byteText)")
    }

    @Test("묶음에서 RAW를 고른 채 옆 사진으로 넘겨 정보를 닫고 돌아오면, 묶음은 표지로 돌아가 있어야 한다", .timeLimit(.minutes(1)))
    func closingElsewhereResetsChoice() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("RAW")
        try await screen.find("IMG_4042.DNG · \(25_000_000.byteText)")
        let position = try #require(screen.elements.first { $0.accessibilityValue?.hasPrefix("10장 중") == true })
        let value = position.accessibilityValue
        position.accessibilityIncrement()
        try await waitUntil { screen.elements.contains { $0.accessibilityValue?.hasPrefix("10장 중") == true && $0.accessibilityValue != value } }
        try await screen.tap("정보 닫기")
        try await waitUntil { !screen.exists("정보") }
        try #require(screen.elements.first { $0.accessibilityValue?.hasPrefix("10장 중") == true }).accessibilityDecrement()
        try await waitUntil { screen.elements.contains { $0.accessibilityValue == value } }

        try await screen.tap("정보 보기")
        try await screen.find("IMG_4042.HEIC · \(library.photos.first { $0.id == "photo-06" }!.bytes.byteText)")
    }

    /// 받은 편지함의 장 id. `raw`면 RAW만 보이는 그리드처럼 photo-06 자리에 RAW가 있다.
    private static func inbox(_ library: MockLibrary, raw: Bool) -> [Photo.ID] {
        library.photos.filter { $0.folderId == "folder-inbox" && $0.id != "photo-06-raw" }
            .map { raw && $0.id == "photo-06" ? "photo-06-raw" : $0.id }
    }

    private static let heicText = "IMG_4042.HEIC · \(2_807_422.byteText)"
    private static let rawText = "IMG_4042.DNG · \(25_000_000.byteText)"

    /// 삭제 메뉴를 열어 "이것만 지우기"의 형식을 보고 닫는다.
    private func expectTrashChoice(_ expected: String, on screen: HostedScreen) async throws {
        try await screen.tap("이 묶음 삭제")
        try await screen.find(expected)
        try await screen.cancelDialog()
        try await waitUntil { !screen.exists(expected) }
    }

    /// VoiceOver 조절 동작으로 한 장 넘긴다.
    private func turn(_ screen: HostedScreen, _ step: (NSObject) -> Void) async throws {
        let page = try #require(screen.elements.first { $0.accessibilityValue?.hasPrefix("10장 중") == true })
        let value = page.accessibilityValue
        step(page)
        try await waitUntil { screen.elements.contains { $0.accessibilityValue?.hasPrefix("10장 중") == true && $0.accessibilityValue != value } }
    }

    @Test("RAW를 눌러 들어오면, 넘겼다 돌아오거나 정보를 열었다 닫아도 화면을 나갈 때까지 막대와 정보가 그 RAW를 가리켜야 한다", .timeLimit(.minutes(1)))
    func enteredRawStaysUntilLeaving() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06-raw", photoIds: Self.inbox(library, raw: true), origin: "받은 편지함",
            repository: repository, editor: PhotoEditor(repository: repository), showsInfo: false
        ), pushed: true)

        try await expectTrashChoice("이것만 지우기 · RAW", on: screen)
        try await turn(screen) { $0.accessibilityIncrement() }
        try await turn(screen) { $0.accessibilityDecrement() }
        try await expectTrashChoice("이것만 지우기 · RAW", on: screen)

        // 정보를 열면 같은 RAW이고, 정보에서 HEIC를 골라도 닫으면 다시 RAW다.
        try await screen.tap("정보 보기")
        try await screen.find(Self.rawText)
        try await screen.tap("HEIC")
        try await screen.find(Self.heicText)
        try await screen.tap("정보 닫기")
        try await waitUntil { !screen.exists("정보") }
        try await expectTrashChoice("이것만 지우기 · RAW", on: screen)
        try await screen.tap("정보 보기")
        try await screen.find(Self.rawText)
    }

    @Test("정보를 연 채 RAW를 고르고 넘겼다 돌아오면, 막대와 정보가 같은 RAW를 가리켜야 한다", .timeLimit(.minutes(1)))
    func choiceWhileOpenSurvivesTurning() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: Self.inbox(library, raw: false), origin: "받은 편지함",
            repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("RAW")
        try await screen.find(Self.rawText)
        try await turn(screen) { $0.accessibilityIncrement() }
        try await turn(screen) { $0.accessibilityDecrement() }
        try await screen.find(Self.rawText)
        try await expectTrashChoice("이것만 지우기 · RAW", on: screen)
    }

    @Test("HEIC로 들어와 이것만 지운 뒤 되돌리면, 다시 지울 때도 HEIC를 가리켜야 한다", .timeLimit(.minutes(1)))
    func enteredFileSurvivesTrashAndUndo() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: Self.inbox(library, raw: false), origin: "받은 편지함",
            repository: repository, editor: editor, showsInfo: false
        ), pushed: true)

        try await screen.tap("이 묶음 삭제")
        try await screen.tap("이것만 지우기 · HEIC")
        try await screen.tap("1장 휴지통으로 보내기")
        try await waitUntil { (try? await repository.trashedPhotos().map(\.photo.id)) == ["photo-06"] }
        // 남은 RAW가 장을 잇는다. 누른 HEIC가 없으니 RAW를 가리킨다. 장 수 확인 시트가 내려가야 다음 메뉴가 뜬다.
        try await waitUntil { screen.barElement("이 사진 삭제") != nil }
        try await waitUntil { screen.window.rootViewController?.presentedViewController == nil }

        let change = try #require(editor.batchChanges.last)
        try await editor.undo(change)
        try await waitUntil { screen.barElement("이 묶음 삭제") != nil }
        try await expectTrashChoice("이것만 지우기 · HEIC", on: screen)
        try await screen.tap("정보 보기")
        try await screen.find(Self.heicText)
    }

    @Test("사진 화면에서 묶음 전체 지우기를 고르면, 두 장의 장 수 확인을 거쳐 둘 다 휴지통으로 가야 한다", .timeLimit(.minutes(1)))
    func photoScreenTrashesWholeBundle() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("이 묶음 삭제")
        try await screen.tap("묶음 전체 지우기 · 2장")
        try await screen.tap("2장 휴지통으로 보내기")
        try await waitUntil { Set((try? await repository.trashedPhotos().map(\.photo.id)) ?? []) == ["photo-06", "photo-06-raw"] }
    }

    @Test("묶음 지우기 메뉴를 취소하거나 바깥을 누르면, 장 수 확인도 열리지 않고 아무것도 지워지지 않아야 한다", .timeLimit(.minutes(1)))
    func cancellingBundleTrashKeepsPhotos() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let inbox = library.photos.filter { $0.folderId == "folder-inbox" }.map(\.id)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: inbox, origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("이 묶음 삭제")
        try await screen.find("묶음 전체 지우기 · 2장")
        try await screen.cancelDialog()
        try await waitUntil { !screen.exists("묶음 전체 지우기 · 2장") }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!screen.elements.contains { $0.accessibilityLabel?.hasSuffix("휴지통으로 보내기") == true })
        #expect(try await repository.trashedPhotos().isEmpty)
        #expect(try await repository.allPhotos().map(\.id).contains("photo-06-raw"))
        // 닫은 뒤에도 다시 누르면 메뉴가 열린다.
        try await screen.tap("이 묶음 삭제")
        try await screen.find("묶음 전체 지우기 · 2장")
    }

    @Test("RAW만 보이는 그리드에서 RAW를 누르면 그 RAW를 보여야 하고, 태그는 묶음 전체에 붙어야 한다", .timeLimit(.minutes(1)))
    func entersOnTappedRaw() async throws {
        let library = try Self.bundledLibrary()
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06-raw", photoIds: ["photo-06-raw"], origin: "인물", repository: repository, editor: editor, showsInfo: true
        ), pushed: true)

        try await screen.find("IMG_4042.DNG · \(25_000_000.byteText)")
        #expect(screen.element("RAW")?.accessibilityTraits.contains(.selected) == true)

        // 태그는 보고 있는 RAW가 아니라 묶음 전체에 붙는다. 한쪽만 붙으면 태그로 거른 그리드에서 두 칸으로 갈라진다.
        let tag = try #require(library.tags.first { tag in
            tag.kind == .topic && !library.photoTags.contains { $0.tagId == tag.id && $0.photoId == "photo-06" }
        })
        try await screen.tap("태그 추가")
        try await screen.tap(tag.chipTitle)
        try await waitUntil {
            let tagged = (try? await repository.photoTags().filter { $0.tagId == tag.id }.map(\.photoId)) ?? []
            return tagged.contains("photo-06") && tagged.contains("photo-06-raw")
        }
    }

    @Test("묶음의 즐겨찾기가 한쪽만 저장에 실패하면, 탭 아래에 1장 실패로 알리고 다시 저장으로 둘 다 맞춰야 한다", .timeLimit(.minutes(1)))
    func partialFavoriteFailure() async throws {
        let library = try Self.bundledLibrary()
        let base = MockPhotoRepository(library: library)
        // 첫 번째 저장만 끊긴다. 두 사진의 저장은 따로 가서 어느 쪽이 먼저인지는 정하지 않는다.
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(VStack(spacing: 0) {
            PhotoScreen(photoId: "photo-06", photoIds: ["photo-06"], origin: "받은 편지함", repository: repository, editor: editor, showsInfo: true)
            SaveNotices(editor: editor)
        }, pushed: true)

        try await screen.tap("즐겨찾기")
        try await waitUntil { editor.failedFavoriteIds.count == 1 && editor.unsavedFavorites.count == 1 }
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.contains("즐겨찾기 1장을 저장하지 못했어요") == true } }
        // 표지의 별은 고른 대로 켜져 보인다. 저장하지 못한 쪽도 고른 값을 들고 있다.
        #expect(screen.exists("즐겨찾기 해제"))

        try await screen.tap("다시 저장")
        try await waitUntil {
            let favorites = (try? await base.allPhotos().filter(\.favorite).map(\.id)) ?? []
            return favorites.contains("photo-06") && favorites.contains("photo-06-raw")
        }
        #expect(editor.failedFavoriteIds.isEmpty)
    }

    @Test("묶음의 날짜를 저장할 때, 보여준 장 수가 대상과 같으면 둘 다 바뀌고 다르면 아무것도 바뀌지 않아야 한다")
    func savesBundleDate() async throws {
        let repository = MockPhotoRepository(library: try Self.bundledLibrary())
        let editor = PhotoEditor(repository: repository)
        let edits = PhotoEdits(takenAtOverride: .set(try Date("2026-10-05T12:00:00Z", strategy: .iso8601)))
        let photoIds = ["photo-06", "photo-06-raw"]

        await #expect(throws: PhotoRepositoryError.self) { try await editor.save(edits, for: photoIds, confirmedCount: 1) }
        #expect(try await Self.changedDateIds(in: repository).isEmpty)
        #expect(editor.savedEdits.isEmpty)

        try await editor.save(edits, for: photoIds, confirmedCount: 2)
        #expect(try await Self.changedDateIds(in: repository) == Set(photoIds))
    }

    private static func changedDateIds(in repository: MockPhotoRepository) async throws -> Set<Photo.ID> {
        Set(try await repository.allPhotos().filter { ["photo-06", "photo-06-raw"].contains($0.id) && $0.takenAtOverride != nil }.map(\.id))
    }

    @Test("사진 화면에서 묶음의 날짜를 바꾸고 파일 날짜로 되돌릴 때, 2장이라고 보이고 둘 다 바뀌어야 한다", .timeLimit(.minutes(1)))
    func changesBundleDateOnScreen() async throws {
        let repository = MockPhotoRepository(library: try Self.bundledLibrary())
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: ["photo-06"], origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("날짜 바꾸기")
        try await screen.find("RAW와 함께 찍은 사진 2장의 날짜를 같이 바꿔요")
        try await waitUntil { screen.window.descendant(UIDatePicker.self) != nil }
        let picker = try #require(screen.window.descendant(UIDatePicker.self))
        picker.date = try Date("2026-10-05T12:00:00Z", strategy: .iso8601)
        picker.sendActions(for: .valueChanged)
        try await waitUntil { screen.element("2장 모두 이 날짜로 바꾸기")?.isEnabled == true }
        try await screen.tap("2장 모두 이 날짜로 바꾸기")
        try await waitUntil { (try? await Self.changedDateIds(in: repository))?.count == 2 }
        try await waitUntil { !screen.exists("RAW와 함께 찍은 사진 2장의 날짜를 같이 바꿔요") }

        try await screen.tap("날짜 바꾸기")
        try await screen.tap("2장 모두 파일 날짜로 되돌리기 · 2026.12.14")
        try await waitUntil { (try? await Self.changedDateIds(in: repository))?.isEmpty == true }
    }

    @Test("묶음을 지우고 답을 받지 못한 채 시트를 닫으면, 다시 읽어 지운 사진은 사라지고 남은 RAW는 보여야 한다", .timeLimit(.minutes(1)), arguments: [
        ("묶음 전체 지우기 · 2장", "2장 휴지통으로 보내기", "사진을 찾을 수 없어요"),
        ("이것만 지우기 · HEIC", "1장 휴지통으로 보내기", "IMG_4042.DNG · \(25_000_000.byteText)"),
    ])
    func reloadsAfterUncertainTrash(choice: String, confirm: String, shown: String) async throws {
        let base = MockPhotoRepository(library: try Self.bundledLibrary())
        let repository = ScriptedRepository(base: base, editStep: { _ in .succeedThenFail })
        let screen = try HostedScreen(PhotoScreen(
            photoId: "photo-06", photoIds: ["photo-06"], origin: "받은 편지함", repository: repository, editor: PhotoEditor(repository: repository), showsInfo: true
        ), pushed: true)

        try await screen.tap("이 묶음 삭제")
        try await screen.tap(choice)
        try await screen.tap(confirm)
        try await screen.find("휴지통으로 보내지 못했어요. 다시 시도해 주세요")
        try await screen.tap("닫기")

        try await screen.find(shown)
        // 막대의 이름은 화면보다 한 박자 늦게 바뀐다.
        try await waitUntil { !screen.exists("이 묶음 삭제") }
    }

    // MARK: 내보내기

    private let workspace = URL.temporaryDirectory.appending(path: "export-bundle-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func bundle() -> (jpeg: Photo, raw: Photo, originals: TestOriginals) {
        let image = imageData(.jpeg), rawBytes = Data((0..<500).map { UInt8($0 % 251) })
        var jpeg = Photo.exported("jpeg", data: image)
        jpeg.bundleId = "b"
        var raw = Photo.exported("raw", data: rawBytes, fileExtension: "dng", mime: "image/x-adobe-dng", fileName: "jpeg.DNG")
        raw.bundleId = "b"
        return (jpeg, raw, TestOriginals(data: ["jpeg": image, "raw": rawBytes]))
    }

    @Test("원본 화질이면 JPEG와 RAW를 같은 이름의 두 파일로, 이름이 겹쳐도 같은 번호로 넣어야 한다")
    func originalExportsTwoFilesWithSameName() async throws {
        let (jpeg, raw, originals) = bundle()
        let single = Photo.exported("single", data: imageData(.jpeg, width: 100, height: 80))
        var data = originals.data
        data["single"] = try await TestOriginals(data: ["single": imageData(.jpeg, width: 100, height: 80)]).data["single"]
        let result = try await PhotoExporter(originals: TestOriginals(data: data), folders: [], workspace: workspace)
            .export([single, raw, jpeg], settings: ExportSettings(quality: .original, packaging: .each))

        // 같은 시각의 다른 사진이 먼저 "20261002_1437.jpg"를 가져가서, 묶음은 둘 다 _2가 붙어야 짝이 맞는다.
        #expect(result.files.map(\.lastPathComponent).sorted() == ["20261002_1437.jpg", "20261002_1437_2.dng", "20261002_1437_2.jpg"])
        #expect(result.failures.isEmpty)
        result.discard()
    }

    @Test("압축이면 JPEG만 넣고 RAW는 받지도 알리지도 않으며, 예상 용량에서도 빼야 한다")
    func compressedExportsJPEGOnly() async throws {
        let (jpeg, raw, originals) = bundle()
        let settings = ExportSettings(quality: .compressed(maxEdge: 1080), packaging: .each)
        let result = try await PhotoExporter(originals: originals, folders: [], workspace: workspace).export([jpeg, raw], settings: settings)

        #expect(result.exported.map(\.photoId) == ["jpeg"])
        #expect(result.failures.isEmpty)
        #expect(settings.exported([jpeg, raw]).map(\.id) == ["jpeg"])
        #expect(settings.exported([raw]).map(\.id) == ["raw"], "표지 없이 혼자 남은 RAW는 그대로 넣는다")
        result.discard()
    }
}
