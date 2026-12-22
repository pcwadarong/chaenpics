import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

/// 촬영 정보 없는 스캔 파일. `imageData`는 늘 찍은 시각을 넣어서 따로 그린다.
private func scanData(_ seed: Int, takenAt: String? = nil) -> Data {
    let context = CGContext(
        data: nil, width: 60 + seed, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(red: Double(seed % 7) / 7, green: 0.5, blue: 0.3, alpha: 1)
    context.fill([CGRect(x: 0, y: 0, width: 60 + seed, height: 40)])
    let metadata = CGImageMetadataCreateMutable()
    if let takenAt {
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyExifDictionary, kCGImagePropertyExifDateTimeOriginal, takenAt as CFString
        )
    }
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImageAndMetadata(destination, context.makeImage()!, metadata, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

/// 2026-12-18 03:10:00 UTC. 에어드롭으로 들어온 시각.
private let arrival = Date(timeIntervalSince1970: 1_797_563_400)

private func libraryItem(
    _ id: String, name: String, secondsAfter seconds: Int, kind: Photo.Kind = .photo, exif: String? = nil
) -> MockPhotoLibrary.Item {
    MockPhotoLibrary.Item(
        asset: LibraryAsset(id: id, kind: kind, takenAt: arrival.addingTimeInterval(TimeInterval(seconds)), width: 60, height: 40, duration: nil),
        files: [(LibraryResource(role: .original, fileName: name, uti: "public.jpeg"), scanData(seconds, takenAt: exif))]
    )
}

/// 롤 08의 스캔 10장. 파일 이름 순서와 들어온 순서를 일부러 다르게 둔다.
private func roll08() -> [MockPhotoLibrary.Item] {
    (1...10).map { frame in libraryItem("scan-\(frame)", name: "roll08_\(frame).jpg", secondsAfter: (11 - frame) * 3) }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct FilmImportTests {
    private let directory = URL.temporaryDirectory.appending(path: "film-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func model(
        _ library: MockPhotoLibrary, server: FakeUploadServer, filmLibrary: FilmImportForm.Library? = nil
    ) -> (ImportModel, UploadQueue) {
        let queue = UploadQueue(directory: directory, library: library, server: server)
        let model = ImportModel(
            library: library, queue: queue,
            server: { ImportModel.ServerPhotos() }, resume: { _ in },
            filmLibrary: { filmLibrary }
        )
        return (model, queue)
    }

    private static func mockLibrary() throws -> FilmImportForm.Library {
        let library = try MockLibrary.load()
        return FilmImportForm.Library(photos: library.photos, folders: library.folders, inboxId: "folder-inbox")
    }

    // MARK: 묶기

    @Test("촬영 정보 없는 사진이 한꺼번에 들어오면 파일 순서의 한 묶음이 되고, 스크린샷과 찍은 시각이 있는 사진과 라이브는 빠져야 한다")
    func detectsBatchAmongNewPhotos() async throws {
        let others = [
            libraryItem("shot", name: "IMG_0001.PNG", secondsAfter: 5, kind: .screenshot),
            libraryItem("camera", name: "IMG_0002.JPG", secondsAfter: 6, exif: "2026:12:18 12:10:00"),
            libraryItem("live", name: "IMG_0003.HEIC", secondsAfter: 7, kind: .live),
            libraryItem("kakao", name: "KakaoTalk_Photo_1.jpeg", secondsAfter: 8),
        ]
        let (model, _) = model(MockPhotoLibrary(roll08() + others), server: FakeUploadServer())
        await model.load()

        #expect(model.newPhotos?.fresh.count == 14)
        #expect(model.filmScans.map(\.itemIds) == [(1...10).map { "scan-\($0)" }])
    }

    @Test("가져온 뒤 새로 들어온 사진의 파일을 읽지 못하면, 이미 큐에 넣은 사진의 묶음을 남기지 않아야 한다")
    func readFailureClearsOldBatch() async throws {
        let library = MockPhotoLibrary(roll08())
        let (model, _) = model(library, server: FakeUploadServer())
        await model.load()
        let form = await model.filmImportForm(for: try #require(model.filmScans.first))

        // 롤 08을 큐에 넣는 사이 롤 09가 들어왔고, 그 파일은 읽지 못한다.
        for frame in 1...10 { await library.append(libraryItem("roll9-\(frame)", name: "roll09_\(frame).jpg", secondsAfter: 600 + frame)) }
        await library.failFilmScanReads(true)
        await model.importFilm(try #require(form.plan))

        #expect(model.newPhotos?.fresh.map(\.id).sorted() == (1...10).map { "roll9-\($0)" }.sorted())
        #expect(model.filmScans.isEmpty, "큐에 넣은 롤 08의 묶음이 카드에 남으면 안 된다")
    }

    @Test("들어온 시각으로 먼저 거른 사진만 읽어도, 파일을 다 읽은 것과 같은 묶음이어야 한다")
    func prefilterKeepsEveryBatch() {
        // 8장 묶음, 10분 간격으로 흩어진 7장, 50분 뒤에 5장. 두 번째와 세 번째는 묶일 수 없다.
        let times = (0..<8).map { $0 * 20 } + (1...7).map { 1_000 + $0 * 600 } + (0..<5).map { 9_000 + $0 * 10 }
        let items = times.enumerated().map { index, seconds in
            FilmScanBatch.Item(
                id: "a\(index)", fileName: "roll01_\(index).jpg", addedAt: arrival.addingTimeInterval(TimeInterval(seconds)),
                exifTakenAt: nil, isScreenshot: false, isVideo: false
            )
        }
        let possible = FilmScanBatch.possibleIds(items.map { ($0.id, $0.addedAt) })
        let all = FilmScanBatch.detected(in: items)

        #expect(Set(all.flatMap(\.itemIds)).isSubset(of: possible))
        #expect(FilmScanBatch.detected(in: items.filter { possible.contains($0.id) }) == all)
        #expect(!possible.contains("a19"), "5장뿐인 마지막 무리는 파일을 열지 않는다")
    }

    // MARK: 입력

    @Test("기간을 넣으면 파일 순서대로 날이 나뉘고, 그날 안에서는 파일 순서대로 1초씩 늦어야 한다")
    func rangeFollowsFileOrder() throws {
        let items = roll08()
        let batch = try #require(FilmScanBatch.detected(in: items.map {
            FilmScanBatch.Item(id: $0.asset.id, fileName: $0.files[0].resource.fileName, addedAt: $0.asset.takenAt!,
                               exifTakenAt: nil, isScreenshot: false, isVideo: false)
        }).first)
        let form = FilmImportForm(batch: batch, assets: items.map(\.asset), library: nil)
        form.setDay("2026-10-01", for: .first)
        form.setDay("2026-10-03", for: .last)

        let plan = try #require(form.plan)
        #expect(plan.film.map(\.asset.id) == (1...10).map { "scan-\($0)" })
        #expect(plan.film.map(\.info.takenDay) == ["2026-10-01", "2026-10-01", "2026-10-01", "2026-10-01",
                                                   "2026-10-02", "2026-10-02", "2026-10-02",
                                                   "2026-10-03", "2026-10-03", "2026-10-03"])
        #expect(plan.film.map(\.info.frameInDay) == [0, 1, 2, 3, 0, 1, 2, 0, 1, 2])

        let clocks = plan.film.compactMap { FilmScanDates.takenAt(day: $0.info.takenDay!, frameInDay: $0.info.frameInDay, tzOffset: 540) }
        #expect(clocks == clocks.sorted(), "찍은 시각의 순서가 파일 순서와 같다")
        #expect(clocks.first.map { $0.addingTimeInterval(540 * 60).gmtClock } == "12:00")
    }

    @Test("날을 고르지 않으면 찍은 날을 바꾸지 않고, 끝보다 늦은 시작을 고르면 끝도 그날로 옮겨야 한다")
    func daysAreOptionalAndOrdered() throws {
        let items = roll08()
        let form = FilmImportForm(batch: FilmScanBatch(items: []), assets: [], library: nil)
        #expect(form.plan == nil, "필름 사진이 없으면 가져올 것이 없다")

        let batch = FilmScanBatch(items: items.map {
            FilmScanBatch.Item(id: $0.asset.id, fileName: $0.files[0].resource.fileName, addedAt: arrival,
                               exifTakenAt: nil, isScreenshot: false, isVideo: false)
        })
        let undated = FilmImportForm(batch: batch, assets: items.map(\.asset), library: nil)
        #expect(try #require(undated.plan).film.allSatisfy { $0.info.takenDay == nil })

        undated.setDay("2026-10-05", for: .first)
        undated.setDay("2026-10-07", for: .last)
        undated.setDay("2026-10-09", for: .first)
        #expect(undated.dayRange == "2026-10-09"..."2026-10-09")
        undated.setDay("2026-10-02", for: .last)
        #expect(undated.dayRange == "2026-10-02"..."2026-10-02")
    }

    @Test("이 앱의 필름 정보로 롤 번호와 필름이 채워지고, 같은 날짜의 사진이 있는 폴더를 추천하며 바꾸면 고른 폴더를 써야 한다")
    func defaultsComeFromLibrary() throws {
        let library = try Self.mockLibrary()
        let batch = FilmScanBatch(items: [FilmScanBatch.Item(id: "s", fileName: "s.jpg", addedAt: arrival, exifTakenAt: nil, isScreenshot: false, isVideo: false)])
        let form = FilmImportForm(batch: batch, assets: [LibraryAsset(id: "s", kind: .photo, takenAt: arrival, width: 1, height: 1, duration: nil)], library: library)

        #expect(form.rollNo == FilmScanDefaults.nextRollNo(after: library.photos))
        #expect(form.recentStocks.contains("Portra 400"))
        #expect(form.filmStock == form.recentStocks.first)
        #expect(form.folder?.id == "folder-inbox", "날을 고르기 전에는 받은 편지함")
        #expect(!form.isFolderSuggested)

        // 목데이터의 롤 07은 찍은 곳 기준 2026-10-02에 1일차 폴더에 있다.
        form.setDay("2026-10-02", for: .first)
        #expect(form.isFolderSuggested)
        #expect(form.folderPath == "여행 / 2026.10 제주 / 1일차")

        form.chooseFolder(try #require(form.tree?.folder("folder-keep")))
        form.setDay("2026-10-03", for: .first)
        #expect(form.folder?.id == "folder-keep", "고른 폴더는 날을 바꿔도 그대로다")
        #expect(!form.isFolderSuggested)

        form.typeStock()
        form.typedStock = "  Ektar 100 "
        #expect(form.filmStock == "Ektar 100")
        form.typedStock = "  "
        #expect(form.filmStock == nil)
        form.pickStock("Portra 400")
        form.pickStock("Portra 400")
        #expect(form.filmStock == nil, "고른 칩을 다시 누르면 고르지 않은 것이다")
    }

    // MARK: 가져오기

    @Test("가져오면 롤 정보는 필름 사진에만, 파일 바이트는 그대로, 뺀 사진은 일반 사진으로 받은 편지함에 기록돼야 한다")
    func importsFilmAndRemovedPhotos() async throws {
        let items = roll08()
        let server = FakeUploadServer()
        let (model, queue) = model(MockPhotoLibrary(items), server: server, filmLibrary: try Self.mockLibrary())
        await model.load()
        let batch = try #require(model.filmScans.first)
        let form = await model.filmImportForm(for: batch)
        form.rollNo = "08"
        form.pickStock("Gold 200")
        form.setDay("2026-10-01", for: .first)
        form.setDay("2026-10-02", for: .last)
        form.chooseFolder(try #require(form.tree?.folder("folder-keep")))
        form.remove("scan-3")
        let plan = try #require(form.plan)
        #expect(plan.assets.count == 10)

        await model.importFilm(plan)
        try await queue.run(known: KnownOriginals())

        let stored = await server.photos
        #expect(stored.count == 10)
        for item in items {
            let data = item.files[0].data
            let photo = try #require(stored[data.sha256], "\(item.asset.id)의 원본 해시가 사진 앱의 바이트 그대로다")
            #expect(await server.objects["original/\(data.sha256)"] == data)
            #expect(photo.body.sourceAssetId == item.asset.id, "사진 앱에서 지울지 가를 때 쓰는 id가 남는다")
            if item.asset.id == "scan-3" {
                #expect(photo.folderId == "folder-inbox")
                #expect(photo.body.source == nil && photo.body.kind == .photo)
                #expect(photo.body.rollNo == nil && photo.body.filmStock == nil && photo.body.takenAtOverride == nil)
            } else {
                #expect(photo.folderId == "folder-keep")
                #expect(photo.body.source == .filmScan && photo.body.kind == .filmScan)
                #expect(photo.body.rollNo == "08" && photo.body.filmStock == "Gold 200")
                let override = try #require(photo.body.takenAtOverride)
                #expect(photo.body.takenAtOriginal == item.asset.takenAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded(.down)) },
                        "파일의 날짜는 그대로 두고 바꾼 날짜는 따로 남긴다")
                let localDay = override.addingTimeInterval(TimeInterval(photo.body.tzOffset * 60)).gmtDay
                #expect(localDay == plan.filmInfo[item.asset.id]?.takenDay, "찍은 곳 기준 날이 고른 날이다")
            }
        }
        // 9장을 이틀에: 파일 순서 1, 2, 4, 5, 6이 첫날, 7, 8, 9, 10이 둘째 날이다.
        let firstDay = (1...10).filter { $0 != 3 }.prefix(5).map { "scan-\($0)" }
        #expect(firstDay.allSatisfy { plan.filmInfo[$0]?.takenDay == "2026-10-01" })
    }

    @Test("고른 폴더를 가져오는 사이에 지웠으면, 롤 정보는 지키고 받은 편지함에 기록해야 한다")
    func fallsBackToInboxWhenFolderIsGone() async throws {
        let items = roll08()
        let server = FakeUploadServer()
        let (model, queue) = model(MockPhotoLibrary(items), server: server, filmLibrary: try Self.mockLibrary())
        await model.load()
        let form = await model.filmImportForm(for: try #require(model.filmScans.first))
        form.chooseFolder(try #require(form.tree?.folder("folder-keep")))
        await model.importFilm(try #require(form.plan))
        await server.deleteFolder("folder-keep")

        try await queue.run(known: KnownOriginals())

        let stored = await server.photos.values
        #expect(stored.count == 10)
        #expect(stored.allSatisfy { $0.folderId == "folder-inbox" && $0.body.source == .filmScan })
        #expect(await queue.summary.recorded == 10)
    }

    @Test("서버에 보내는 본문에 필름 정보와 출처가 snake_case로, 일반 사진은 null과 photo_library로 들어가야 한다")
    func encodesFilmFields() throws {
        var photo = NewPhoto(
            sha256: "a", md5: "b", fileName: "roll08_1.jpg", mime: "image/jpeg", bytes: 1, width: 1, height: 1,
            durationMs: nil, kind: .photo, takenAtOriginal: arrival, tzOffset: 540, lat: nil, lng: nil, sourceAssetId: "x"
        )
        func json(_ photo: NewPhoto) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: APIClient.encoder.encode(PhotoRecordBody(photo: photo, folderId: "f"))) as? [String: Any])
        }
        let plain = try json(photo)
        #expect(plain["source"] as? String == "photo_library")
        #expect(plain["roll_no"] is NSNull && plain["film_stock"] is NSNull && plain["taken_at_override"] is NSNull)

        photo = photo.filmScan(FilmScanInfo(rollNo: "08", filmStock: "Portra 400", takenDay: "2026-10-01", frameInDay: 2))
        let film = try json(photo)
        #expect(film["source"] as? String == "film_scan")
        #expect(film["kind"] as? String == "film_scan")
        #expect(film["roll_no"] as? String == "08")
        #expect(film["film_stock"] as? String == "Portra 400")
        #expect(film["taken_at_override"] is String)
        #expect(photo.takenAtOverride == FilmScanDates.takenAt(day: "2026-10-01", frameInDay: 2, tzOffset: 540))
    }
}
