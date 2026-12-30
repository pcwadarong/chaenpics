import Foundation
import Testing
@testable import Chaenpics

/// 위젯이 만드는 사진 주소(`PhotoDeepLink`)와, 앱이 그 주소로 열 사진을 정하는 것(`PhotoLinkOpener`).
@MainActor
struct PhotoLinkTests {
    // MARK: 주소

    @Test("사진 id로 만든 주소를 읽으면 같은 id가 나와야 한다", arguments: [
        "photo-01", "6f1c2a4e-0b7d-4f3e-9a51-2c8e7d1b3f60", "A_b-9",
    ])
    func roundTrip(id: String) throws {
        let url = try #require(PhotoDeepLink.url(photoId: id))
        #expect(url.absoluteString == "chaenpics://photo/\(id)")
        #expect(PhotoDeepLink.photoId(from: url) == id)
    }

    @Test("사진 주소 모양이 아니면 id를 읽지 않아야 한다", arguments: [
        "https://photo/photo-01",
        "chaenpics://folder/photo-01",
        "chaenpics://photo",
        "chaenpics://photo/",
        "chaenpics://photo/photo-01/",
        "chaenpics://photo/photo-01/raw",
        "chaenpics://photo?id=photo-01",
        "chaenpics://photo/photo-01?x=1",
        "chaenpics://photo/photo-01#top",
        "chaenpics://me@photo/photo-01",
        "chaenpics://photo:80/photo-01",
        "chaenpics://photo/..",
        "chaenpics://photo/photo%2F01",
        "chaenpics://photo/photo%2001",
        "chaenpics://photo/%EC%82%AC%EC%A7%84",
        "chaenpics://photo/" + String(repeating: "a", count: 65),
    ])
    func rejectsOtherShapes(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(PhotoDeepLink.photoId(from: url) == nil)
    }

    @Test("고른 곳을 붙인 주소를 읽으면 같은 사진과 고른 곳이 나와야 한다", arguments: [
        WidgetSource.favorites, .folder(id: "folder-jeju"), .tag(id: "tag-mom"),
    ])
    func roundTripWithSource(_ source: WidgetSource) throws {
        let url = try #require(PhotoDeepLink.url(photoId: "photo-01", source: source))
        #expect(url.absoluteString == "chaenpics://photo/photo-01?from=\(source.key)")
        #expect(PhotoDeepLink.link(from: url) == PhotoDeepLink.Link(photoId: "photo-01", source: source))
    }

    @Test("고른 곳이 없는 옛 주소도 그 사진을 읽어야 한다")
    func oldLink() throws {
        let url = try #require(URL(string: "chaenpics://photo/photo-01"))
        #expect(PhotoDeepLink.link(from: url) == PhotoDeepLink.Link(photoId: "photo-01", source: nil))
    }

    @Test("고른 곳이 읽을 수 없는 모양이면 사진도 읽지 않아야 한다", arguments: [
        "chaenpics://photo/photo-01?from=",
        "chaenpics://photo/photo-01?from=inbox",
        "chaenpics://photo/photo-01?from=folder:",
        "chaenpics://photo/photo-01?from=folder:a/b",
        "chaenpics://photo/photo-01?from=folder:a%2Fb",
        "chaenpics://photo/photo-01?from=tag:%EC%97%84%EB%A7%88",
        "chaenpics://photo/photo-01?from=favorites&x=1",
        "chaenpics://photo/photo-01?x=1&from=favorites",
        "chaenpics://photo/photo-01?from=favorites&from=tag:tag-mom",
        "chaenpics://photo/photo-01?FROM=favorites",
        "chaenpics://photo/photo-01?from=favorites#top",
    ])
    func rejectsBadSources(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(PhotoDeepLink.link(from: url) == nil)
    }

    @Test("고른 곳의 id 모양이 틀리면 주소를 만들지 않아야 한다", arguments: ["", "a/b", "a&b", "엄마"])
    func refusesBadSourceIds(_ id: String) {
        #expect(PhotoDeepLink.url(photoId: "photo-01", source: .folder(id: id)) == nil)
        #expect(PhotoDeepLink.url(photoId: "photo-01", source: .tag(id: id)) == nil)
    }

    @Test("id 모양이 아니면 주소를 만들지 않아야 한다", arguments: ["", "a/b", "사진", "a b", String(repeating: "a", count: 65)])
    func refusesBadIds(_ id: String) {
        #expect(PhotoDeepLink.url(photoId: id) == nil)
    }

    // MARK: 열 사진

    @Test("있는 사진은 그 사진을 열어야 한다")
    func opensLivePhoto() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(await resolve("photo-01", in: repository) == .open("photo-01", in: nil))
    }

    @Test("없는 사진이나 id 모양이 틀린 주소는 찾을 수 없다고 알려야 한다")
    func missingPhoto() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(await resolve("photo-404", in: repository) == .notFound)
        let wrongShape = try #require(URL(string: "chaenpics://photo/..%2Fphoto-01"))
        #expect(await PhotoLinkOpener.resolve(wrongShape, in: repository) == .notFound)
        #expect(PhotoLinkOpener.Outcome.notFound.message == "사진을 찾을 수 없어요")
    }

    @Test("휴지통에 있는 사진은 열지 않고 휴지통에 있다고 알려야 한다")
    func trashedPhoto() async throws {
        var library = try MockLibrary.load()
        try trash("photo-01", in: &library)
        #expect(await resolve("photo-01", in: MockPhotoRepository(library: library)) == .trashed)
        #expect(PhotoLinkOpener.Outcome.trashed.message == "휴지통에 있는 사진이에요")
    }

    @Test("목록을 읽지 못하면 다시 누를 수 있게 불러오지 못했다고 알려야 한다")
    func readFailure() async throws {
        let repository = MockPhotoRepository(library: try .load(), trouble: .init(failedReadCount: 1))
        #expect(await resolve("photo-01", in: repository) == .failed)
        #expect(PhotoLinkOpener.Outcome.failed.message == "사진을 불러오지 못했어요")
        #expect(await resolve("photo-01", in: repository) == .open("photo-01", in: nil))
    }

    @Test("RAW+JPEG 묶음은 RAW를 눌러도 표지(JPEG)를 열어야 한다")
    func bundleOpensCover() async throws {
        let repository = MockPhotoRepository(library: try bundledLibrary())
        #expect(await resolve("photo-06-raw", in: repository) == .open("photo-06", in: nil))
        #expect(await resolve("photo-06", in: repository) == .open("photo-06", in: nil))
    }

    @Test("묶음의 표지만 휴지통에 있으면 남은 RAW를 열고, 모두 휴지통에 있으면 휴지통에 있다고 알려야 한다")
    func bundleWithTrashedCover() async throws {
        var library = try bundledLibrary()
        try trash("photo-06", in: &library)
        #expect(await resolve("photo-06", in: MockPhotoRepository(library: library)) == .open("photo-06-raw", in: nil))

        try trash("photo-06-raw", in: &library)
        #expect(await resolve("photo-06", in: MockPhotoRepository(library: library)) == .trashed)
    }

    // MARK: 넘겨 볼 목록

    @Test("즐겨찾기 위젯의 사진이 아직 즐겨찾기면 즐겨찾기 안에서 열어야 한다")
    func favoritesPlace() async throws {
        let repository = MockPhotoRepository(library: try .load())
        #expect(await resolve("photo-30", from: .favorites, in: repository) == .open("photo-30", in: .favorites))
    }

    @Test("폴더 위젯은 하위 폴더의 사진이면 그 사진이 바로 든 폴더를 위 폴더와 함께 열어야 한다")
    func folderPlaceIsDirectFolder() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let (travel, jeju, day1) = try (folder("folder-travel", in: library), folder("folder-jeju", in: library), folder("folder-jeju-day1", in: library))
        #expect(await resolve("photo-32", from: .folder(id: "folder-travel"), in: repository)
            == .open("photo-32", in: .folder(day1, parents: [travel, jeju])))
        #expect(await resolve("photo-28", from: .folder(id: "folder-jeju"), in: repository)
            == .open("photo-28", in: .folder(jeju, parents: [travel])))
        let inbox = try folder("folder-inbox", in: library)
        #expect(await resolve("photo-01", from: .folder(id: "folder-inbox"), in: repository) == .open("photo-01", in: .folder(inbox, parents: [])))
    }

    @Test("위젯을 만든 뒤 다른 폴더로 옮긴 사진은 지금 든 폴더에서 열어야 한다")
    func movedPhotoOpensCurrentFolder() async throws {
        let library = try MockLibrary.load()
        let archive = try folder("folder-archive", in: library)
        // photo-11은 아카이브에 있다. 위젯은 받은 편지함에서 골랐다.
        #expect(await resolve("photo-11", from: .folder(id: "folder-inbox"), in: MockPhotoRepository(library: library))
            == .open("photo-11", in: .folder(archive, parents: [])))
        // 고른 폴더를 지웠어도 지금 든 폴더를 연다.
        #expect(await resolve("photo-11", from: .folder(id: "folder-gone"), in: MockPhotoRepository(library: library))
            == .open("photo-11", in: .folder(archive, parents: [])))
    }

    @Test("즐겨찾기를 끈 사진은 즐겨찾기가 아니라 지금 든 폴더에서 열어야 한다")
    func unfavoritedOpensFolder() async throws {
        let library = try MockLibrary.load()
        let (travel, jeju) = try (folder("folder-travel", in: library), folder("folder-jeju", in: library))
        #expect(await resolve("photo-31", from: .favorites, in: MockPhotoRepository(library: library))
            == .open("photo-31", in: .folder(jeju, parents: [travel])))
    }

    @Test("태그나 인물 위젯은 그 태그가 아직 붙어 있으면 그 목록에서, 뗐거나 태그가 없어졌으면 지금 든 폴더에서 열어야 한다")
    func tagPlace() async throws {
        let library = try MockLibrary.load()
        let repository = MockPhotoRepository(library: library)
        let (travel, jeju) = try (folder("folder-travel", in: library), folder("folder-jeju", in: library))
        #expect(await resolve("photo-28", from: .tag(id: "tag-mom"), in: repository) == .open("photo-28", in: .tag("tag-mom")))
        #expect(await resolve("photo-28", from: .tag(id: "tag-sea"), in: repository) == .open("photo-28", in: .folder(jeju, parents: [travel])))
        #expect(await resolve("photo-28", from: .tag(id: "tag-gone"), in: repository) == .open("photo-28", in: .folder(jeju, parents: [travel])))
    }

    @Test("고른 곳이 있어도 휴지통에 있거나 없는 사진은 열지 않고 알려야 한다")
    func sourceKeepsNotices() async throws {
        var library = try MockLibrary.load()
        try trash("photo-30", in: &library)
        let repository = MockPhotoRepository(library: library)
        #expect(await resolve("photo-30", from: .favorites, in: repository) == .trashed)
        #expect(await resolve("photo-404", from: .favorites, in: repository) == .notFound)
    }

    @Test("고른 곳이 있는 RAW를 눌러도 표지를 그 폴더에서 열어야 한다")
    func bundleWithSource() async throws {
        let library = try bundledLibrary()
        let inbox = try folder("folder-inbox", in: library)
        #expect(await resolve("photo-06-raw", from: .folder(id: "folder-inbox"), in: MockPhotoRepository(library: library))
            == .open("photo-06", in: .folder(inbox, parents: [])))
    }

    @Test("폴더는 맨 위 폴더부터 한 겹씩 쌓아 뒤로 가면 위 폴더로 올라가야 한다")
    func folderPath() throws {
        let library = try MockLibrary.load()
        let (travel, jeju, day1) = try (folder("folder-travel", in: library), folder("folder-jeju", in: library), folder("folder-jeju-day1", in: library))
        #expect(FolderRoute.path(to: .folder(day1, parents: [travel, jeju])) == [
            .folder(travel, parents: []), .folder(jeju, parents: [travel]), .folder(day1, parents: [travel, jeju]),
        ])
        #expect(FolderRoute.path(to: .favorites) == [.favorites])
        #expect(FolderRoute.path(to: .tag("tag-mom")) == [.tag("tag-mom")])
    }

    // MARK: 목록 안의 칸

    @Test("접힌 비슷한 사진 묶음 안의 사진은 묶음을 펼친 뒤 그 칸을 열어야 한다")
    func stackedPhotoExpands() throws {
        let library = try MockLibrary.load()
        let day2 = try detail("folder-jeju-day2", in: library)
        // group-1은 photo-45~49를 photo-46을 대표로 접어 둔다.
        let collapsed = day2.grid(filter: PhotoFilter(), expandedStackIds: []).sections
        #expect(InPlaceOpening.target(of: "photo-47", in: collapsed) == .stack("group-1"))
        #expect(InPlaceOpening.target(of: "photo-46", in: collapsed) == .stack("group-1"))
        #expect(InPlaceOpening.target(of: "photo-50", in: collapsed) == .cell("photo-50"))

        let expanded = day2.grid(filter: PhotoFilter(), expandedStackIds: ["group-1"])
        #expect(InPlaceOpening.target(of: "photo-47", in: expanded.sections) == .cell("photo-47"))
        #expect(expanded.photoIds.contains("photo-47"), "넘겨 보는 목록에 그 사진이 들어 있어야 한다")
    }

    @Test("목록에 없는 사진은 칸을 찾지 않아야 한다. 그때는 그 사진 한 장만 연다")
    func missingCell() throws {
        let library = try MockLibrary.load()
        // 폴더 화면은 하위 폴더의 사진을 보이지 않는다.
        let jeju = try detail("folder-jeju", in: library).grid(filter: PhotoFilter(), expandedStackIds: [])
        #expect(InPlaceOpening.target(of: "photo-32", in: jeju.sections) == nil)
    }

    @Test("RAW와 함께 찍은 칸은 RAW로도 찾고 표지 칸을 열어야 한다")
    func bundledCell() throws {
        let library = try bundledLibrary()
        let sections = [PhotoGridSection(id: "photos", cells: PhotoGridCell.cells(library.photos.filter { $0.folderId == "folder-inbox" }))]
        #expect(InPlaceOpening.target(of: "photo-06-raw", in: sections) == .cell("photo-06"))
        #expect(InPlaceOpening.target(of: "photo-06", in: sections) == .cell("photo-06"))
    }

    @Test("어느 사진이든 찾은 칸은 그 사진이 든 칸이어야 한다. 다른 사진을 열지 않는다")
    func neverOtherPhoto() throws {
        let library = try MockLibrary.load()
        for folder in library.folders {
            let detail = try detail(folder.id, in: library)
            for expanded in [Set<SimilarGroup.ID>(), ["group-1"]] {
                let grid = detail.grid(filter: PhotoFilter(), expandedStackIds: expanded)
                let cells = Dictionary(uniqueKeysWithValues: grid.cells.map { ($0.id, $0) })
                for photo in library.photos {
                    switch InPlaceOpening.target(of: photo.id, in: grid.sections) {
                    case .cell(let id):
                        #expect(id == photo.id, "\(photo.id)를 찾아 \(id) 칸을 연다")
                        #expect(cells[id]?.photos.contains { $0.id == photo.id } == true)
                    case .stack(let stackId):
                        #expect(!expanded.contains(stackId))
                        #expect(cells.values.contains { $0.stack == .collapsed(id: stackId, photos: $0.photos) && $0.photos.contains { $0.id == photo.id } })
                    case nil:
                        #expect(photo.folderId != folder.id || photo.deletedAt != nil, "\(photo.id)는 \(folder.id)에 바로 들어 있다")
                    }
                }
            }
        }
    }

    @Test("사진 1만 장에서도 열 목록과 칸을 금방 찾아야 한다")
    func manyPhotos() async throws {
        var library = try MockLibrary.load()
        try library.addCopies(10_000)
        let repository = MockPhotoRepository(library: library)
        let inbox = try detail("folder-inbox", in: library)
        let start = ContinuousClock.now
        let outcome = await resolve("photo-many-9999", from: .folder(id: "folder-inbox"), in: repository)
        let sections = inbox.grid(filter: PhotoFilter(), expandedStackIds: []).sections
        let target = InPlaceOpening.target(of: "photo-many-9999", in: sections)
        let elapsed = ContinuousClock.now - start
        #expect(outcome == .open("photo-many-9999", in: .folder(try folder("folder-inbox", in: library), parents: [])))
        #expect(target == .cell("photo-many-9999"))
        #expect(elapsed < .seconds(1), "\(elapsed)")
    }

    // MARK: 알림

    @Test("같은 사진을 다시 눌러도 다시 열고, 열면 앞서 띄운 알림을 지워야 한다")
    func reopenSamePhoto() async throws {
        let opener = PhotoLinkOpener(repository: MockPhotoRepository(library: try .load())) { true }
        opener.show(.notFound)
        let firstNotice = try #require(opener.notice)
        #expect(firstNotice.message == "사진을 찾을 수 없어요")
        #expect(opener.opening == nil)
        opener.show(.notFound)
        #expect(opener.notice != firstNotice, "같은 문구여도 값이 달라야 사라지기까지 다시 센다")

        opener.show(.open("photo-01", in: nil))
        let first = try #require(opener.opening)
        #expect(opener.notice == nil)
        opener.show(.open("photo-01", in: nil))
        #expect(opener.opening?.photoId == "photo-01")
        #expect(opener.opening != first, "값이 같으면 화면이 바뀜을 보지 못해 다시 열지 않는다")
    }

    @Test("닫기를 막은 시트가 떠 있으면 사진을 열지 않고 마치고 다시 누르라고 알려야 한다")
    func blockedSheetKeepsScreen() async throws {
        var canDismiss = false
        let opener = PhotoLinkOpener(repository: MockPhotoRepository(library: try .load())) { canDismiss }
        opener.show(.open("photo-01", in: nil))
        #expect(opener.opening == nil)
        #expect(opener.notice?.message == "쓰던 것을 마치고 다시 눌러 주세요")
        #expect(opener.notice?.showsOverSheets == true, "탭 막대 위에 두면 막은 시트에 가린다")

        // 열 사진이 없는 알림은 시트를 닫지 않으니 그대로 알린다.
        opener.show(.trashed)
        #expect(opener.notice?.message == "휴지통에 있는 사진이에요")
        #expect(opener.notice?.showsOverSheets == false)

        canDismiss = true
        opener.show(.open("photo-01", in: nil))
        #expect(opener.opening?.photoId == "photo-01")
        #expect(opener.notice == nil)
    }

    @Test("고른 사진이 있으면 고른 것을 버리지 않고 마치고 다시 누르라고 알려야 한다")
    func selectingKeepsSelection() async throws {
        let opener = PhotoLinkOpener(repository: MockPhotoRepository(library: try .load())) { true }
        opener.hasPickedPhotos = true
        opener.show(.open("photo-01", in: .favorites))
        #expect(opener.opening == nil)
        #expect(opener.notice?.message == "고르기를 마치고 다시 눌러 주세요")
        #expect(opener.notice?.showsOverSheets == false, "시트가 없어 고르는 중 막대 위에 알린다")

        opener.hasPickedPhotos = false
        opener.show(.open("photo-01", in: .favorites))
        #expect(opener.opening?.photoId == "photo-01")
        #expect(opener.opening?.place == .favorites)
    }

    @Test("고르기만 켜고 아무것도 안 골랐으면 고른 것이 없어야 한다. 휴지통의 폴더 칸 화면은 늘 고르는 모양이라 위젯을 막으면 안 된다")
    func pickedOnlyWhenChosen() throws {
        #expect(!PhotoSelection.hasPicked(nil))
        var selection = PhotoSelection()
        #expect(!PhotoSelection.hasPicked(selection))
        let photo = try #require(try MockLibrary.load().photos.first)
        selection.toggle(PhotoGridCell(photo: photo))
        #expect(PhotoSelection.hasPicked(selection))
        selection.toggle(PhotoGridCell(photo: photo))
        #expect(!PhotoSelection.hasPicked(selection), "모두 빼면 다시 열 수 있다")
    }

    // MARK: 목록 화면이 연 뒤

    @Test("목록을 읽는 동안 그 위에 다른 화면을 쌓거나 목록을 떠나면 여는 요청을 버려야 한다")
    func coveredRequestIsDropped() throws {
        let library = try MockLibrary.load()
        let (travel, jeju) = try (folder("folder-travel", in: library), folder("folder-jeju", in: library))
        let route = FolderRoute.folder(jeju, parents: [travel])
        let parent = FolderRoute.folder(travel, parents: [])
        var opening = InPlaceOpening(route: route, photoId: "photo-28")
        #expect(opening.isKept(in: [parent, route]))
        // 읽는 동안 하위 폴더, 검색, 연결 보기로 들어갔다.
        #expect(!opening.isKept(in: [parent, route, .search(in: jeju)]))
        #expect(!opening.isKept(in: [parent, route, .tag("tag-mom")]))
        // 위 폴더로 돌아갔다.
        #expect(!opening.isKept(in: [parent]))
        // 연 뒤에는 사진 화면이 그 위에 있어도 돌아올 자리를 위해 들고 있는다.
        opening.hasOpened = true
        #expect(opening.isKept(in: [parent, route, .photo("photo-28", in: ["photo-28"], from: jeju.name)]))
        #expect(!opening.isKept(in: [parent]))
    }

    @Test("사진 화면에서 돌아올 때 한 번만 마지막 사진의 칸으로 가고, 하위 폴더나 검색에서 돌아올 때는 가지 않아야 한다")
    func returnRevealsOnce() {
        let list = FolderRoute.favorites
        let photo = FolderRoute.photo("photo-30", in: ["photo-30", "photo-42"], from: "즐겨찾기")
        var opening = InPlaceOpening(route: list, photoId: "photo-30")
        #expect(opening.takeReturn() == nil)
        opening.hasOpened = true
        opening.show("photo-30")
        // 목록을 빨리 읽어 목록이 처음 나타나는 것이 사진 화면을 연 뒤여도 그때 스크롤하지 않는다.
        #expect(opening.takeReturn() == nil)
        opening.show("photo-42")
        opening.pathChanged(from: [list, photo], to: [list])
        #expect(opening.takeReturn() == "photo-42")
        #expect(opening.takeReturn() == nil, "나타날 때와 길이 바뀔 때 둘 다 불려도 한 번만 스크롤한다")
        // 검색에 갔다 돌아온다.
        opening.pathChanged(from: [list], to: [list, .search(in: nil)])
        opening.pathChanged(from: [list, .search(in: nil)], to: [list])
        #expect(opening.takeReturn() == nil)
        // 사진 화면을 다시 열었다 닫는다.
        opening.show("photo-30")
        opening.pathChanged(from: [list, photo], to: [list])
        #expect(opening.takeReturn() == "photo-30")
    }

    @Test("연 사진 화면이 한 번도 보이지 않은 채 길에서 빠지면 한 번만 다시 열고, 보인 뒤에 닫았으면 다시 열지 않아야 한다")
    func reopensDroppedPhotoOnce() {
        let list = FolderRoute.favorites
        let photo = FolderRoute.photo("photo-30", in: ["photo-30"], from: "즐겨찾기")
        var opening = InPlaceOpening(route: list, photoId: "photo-30")
        opening.hasOpened = true
        opening.pathChanged(from: [list, photo], to: [list])
        #expect(!opening.hasOpened, "보이지 않고 빠졌으니 다시 연다")
        #expect(opening.takeReturn() == nil)
        opening.hasOpened = true
        opening.pathChanged(from: [list, photo], to: [list])
        #expect(opening.hasOpened, "두 번째로 빠지면 더 열지 않는다")

        var shown = InPlaceOpening(route: list, photoId: "photo-30")
        shown.hasOpened = true
        shown.show("photo-30")
        shown.pathChanged(from: [list, photo], to: [list])
        #expect(shown.hasOpened, "사용자가 닫은 사진은 다시 열지 않는다")
        #expect(shown.takeReturn() == "photo-30")
    }

    @Test("연결 보기는 위젯 태그의 전체 목록일 때만 칸을 넘겨야 한다. 가운데를 옮겼거나 좁혀 두었으면 옛 목록에서 열지 않는다")
    func connectionsWaitForWholeList() {
        let opening = InPlaceOpening(route: .tag("tag-mom"), photoId: "photo-28")
        #expect(opening.tagId == "tag-mom")
        #expect(opening.isWholeList(center: "tag-mom", neighbor: nil, trip: nil))
        #expect(!opening.isWholeList(center: "tag-kongi", neighbor: nil, trip: nil), "그래프에서 콩이를 가운데로 옮겼다")
        #expect(!opening.isWholeList(center: "tag-mom", neighbor: "tag-kongi", trip: nil), "같은 사람이어도 이웃으로 좁혔다")
        #expect(!opening.isWholeList(center: "tag-mom", neighbor: nil, trip: "folder-jeju"), "여행으로 좁혔다")
        #expect(InPlaceOpening(route: .favorites, photoId: "photo-30").tagId == nil)
    }

    @Test("로그인 전에 누른 주소는 맡아 두었다가 한 번만 꺼내야 한다")
    func inboxKeepsLastLink() throws {
        let inbox = PhotoLinkInbox()
        #expect(inbox.take() == nil)
        let first = try #require(URL(string: "chaenpics://photo/photo-01"))
        let last = try #require(URL(string: "chaenpics://photo/photo-02?from=favorites"))
        inbox.receive(first)
        inbox.receive(last)
        #expect(inbox.take() == last, "여러 번 누르면 마지막 것을 연다")
        #expect(inbox.take() == nil, "다시 로그인해도 예전에 누른 사진을 또 열지 않는다")
    }

    // MARK: 도움

    private func resolve(_ id: String, from source: WidgetSource, in repository: MockPhotoRepository) async -> PhotoLinkOpener.Outcome {
        guard let url = PhotoDeepLink.url(photoId: id, source: source) else { return .notFound }
        return await PhotoLinkOpener.resolve(url, in: repository)
    }

    private func folder(_ id: Folder.ID, in library: MockLibrary) throws -> Folder {
        try #require(library.folders.first { $0.id == id })
    }

    private func detail(_ id: Folder.ID, in library: MockLibrary) throws -> FolderDetail {
        try FolderDetail(
            folderId: id, folders: library.folders, photos: library.photos.filter { $0.deletedAt == nil }, tags: library.tags,
            photoTags: library.photoTags, similarGroups: library.similarGroups, similarMembers: library.similarMembers,
            inboxId: "folder-inbox"
        )
    }

    private func resolve(_ id: String, in repository: MockPhotoRepository) async -> PhotoLinkOpener.Outcome {
        guard let url = PhotoDeepLink.url(photoId: id) else { return .notFound }
        return await PhotoLinkOpener.resolve(url, in: repository)
    }

    private func trash(_ id: String, in library: inout MockLibrary) throws {
        let index = try #require(library.photos.firstIndex { $0.id == id })
        library.photos[index].deletedAt = .now
    }

    /// 받은 편지함의 photo-06(HEIC)에 같은 묶음의 RAW를 붙인다. RAW를 앞에 두어 순서로 표지가 정해지지 않게 한다.
    private func bundledLibrary() throws -> MockLibrary {
        var library = try MockLibrary.load()
        let index = try #require(library.photos.firstIndex { $0.id == "photo-06" })
        library.photos[index].bundleId = "bundle-06"
        let jpeg = library.photos[index]
        let sha256 = String(repeating: "ab", count: 32)
        let raw = Photo(
            id: "photo-06-raw", folderId: jpeg.folderId, sha256: sha256, r2Key: "originals/\(sha256).dng",
            thumbSmKey: jpeg.thumbSmKey, thumbLgKey: jpeg.thumbLgKey, mime: "image/x-adobe-dng", bytes: 25_000_000,
            width: jpeg.width, height: jpeg.height, durationMs: nil, kind: .photo, liveVideoKey: nil, bundleId: jpeg.bundleId,
            favorite: false, filmStock: nil, rollNo: nil, takenAtOriginal: jpeg.takenAtOriginal, takenAtOverride: nil,
            tzOffset: jpeg.tzOffset, lat: jpeg.lat, lng: jpeg.lng, locationOverride: nil, placeName: jpeg.placeName,
            source: .photoLibrary, sourceAssetId: jpeg.sourceAssetId, fileName: "IMG_4042.DNG", importedAt: jpeg.importedAt,
            exifJson: nil, deletedAt: nil
        )
        library.photos.insert(raw, at: index)
        return library
    }
}
