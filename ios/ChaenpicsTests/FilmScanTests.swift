import Foundation
import Testing
@testable import Chaenpics

private let arrival = Date(timeIntervalSince1970: 1_790_000_000)

private func scan(
    _ index: Int, name: String? = nil, secondsAfter seconds: TimeInterval? = nil, exif: Date? = nil,
    screenshot: Bool = false, video: Bool = false
) -> FilmScanBatch.Item {
    FilmScanBatch.Item(
        id: "asset-\(index)", fileName: name ?? "roll08_\(index).jpg",
        addedAt: arrival.addingTimeInterval(seconds ?? TimeInterval(index * 5)),
        exifTakenAt: exif, isScreenshot: screenshot, isVideo: video
    )
}

struct FilmScanBatchTests {
    @Test("촬영 정보 없는 사진이 몇 초 간격으로 여러 장 들어왔을 때, 파일 이름 순서의 한 묶음이 되어야 한다")
    func groupsBurstInFileOrder() {
        let items = (1...12).map { scan($0) }.reversed()
        let batches = FilmScanBatch.detected(in: Array(items))

        #expect(batches.count == 1)
        #expect(batches.first?.itemIds == (1...12).map { "asset-\($0)" })
    }

    @Test("스크린샷, 메신저 사진, 동영상, 촬영 정보 있는 사진이 섞였을 때, 묶음에 들어오지 않아야 한다")
    func leavesOutNonScans() {
        let scans = (1...8).map { scan($0) }
        let others = [
            scan(20, screenshot: true),
            scan(21, video: true),
            scan(22, exif: arrival),
            scan(23, name: "KakaoTalk_Photo_2026-10-01-12-00-00.jpeg"),
            scan(24, name: "LINE_ALBUM_제주_1.jpg"),
            scan(25, name: "received_1234.jpeg"),
            scan(26, name: "WhatsApp Image 2026-10-01.jpeg"),
            scan(27, name: "telegram-cloud-photo-size.jpg"),
        ]
        let batches = FilmScanBatch.detected(in: scans + others)

        #expect(batches.map(\.itemIds) == [scans.map(\.id)])
    }

    @Test("기준보다 적게 들어왔을 때, 묶지 않아야 한다")
    func ignoresFewPhotos() {
        let items = (1..<FilmScanBatch.minimumCount).map { scan($0) }
        #expect(FilmScanBatch.detected(in: items).isEmpty)
    }

    @Test("한참 쉬었다가 또 들어왔을 때, 따로 묶여야 하고 쉰 시간이 기준 안이면 한 묶음이어야 한다")
    func splitsByArrivalGap() {
        let gap = FilmScanBatch.arrivalGap
        let first = (1...8).map { scan($0, secondsAfter: TimeInterval($0)) }
        let joined = (9...16).map { scan($0, secondsAfter: 8 + gap + TimeInterval($0 - 9)) }
        let apart = (17...24).map { scan($0, secondsAfter: 16 + gap * 2 + 1 + TimeInterval($0 - 17)) }

        let batches = FilmScanBatch.detected(in: first + joined + apart)

        #expect(batches.map(\.items.count) == [16, 8])
    }

    @Test("프레임 번호의 자릿수가 다를 때, 숫자 순서로 놓여야 한다")
    func sortsFileNamesNumerically() {
        let names = ["roll08_10.jpg", "roll08_2.jpg", "ROLL08_1.jpg", "roll08_9.jpg"]
        let items = names.enumerated().map { scan($0.offset, name: $0.element) } + (4...7).map { scan($0, name: "roll08_\($0 + 10).jpg") }
        let batch = FilmScanBatch.detected(in: items).first

        #expect(batch?.items.prefix(4).map(\.fileName) == ["ROLL08_1.jpg", "roll08_2.jpg", "roll08_9.jpg", "roll08_10.jpg"])
    }

    @Test("묶음에서 한 장을 뺐을 때, 그 사진만 빠지고 순서는 그대로여야 한다")
    func removesOnePhoto() throws {
        let batch = try #require(FilmScanBatch.detected(in: (1...9).map { scan($0) }).first)
        let removed = batch.removing("asset-3")

        #expect(removed.itemIds == batch.itemIds.filter { $0 != "asset-3" })
        #expect(removed.removing("not-in-batch") == removed)
    }
}

extension FilmScanBatchTests {
    @Test("두 롤을 쉬지 않고 이어 보냈을 때, 파일 이름의 끝 번호 앞부분이 다르면 롤마다 따로 묶여야 한다")
    func splitsRollsByFileNamePrefix() {
        let roll07 = (1...36).map { scan($0, name: "roll07_\($0).jpg", secondsAfter: TimeInterval($0)) }
        let roll08 = (1...36).map { scan(100 + $0, name: "Roll08_\($0).JPG", secondsAfter: 36 + TimeInterval($0)) }
        let batches = FilmScanBatch.detected(in: roll08 + roll07)

        #expect(batches.map(\.itemIds) == [roll07.map(\.id), roll08.map(\.id)])
    }

    @Test("앞부분이 같은 이름이 대소문자만 다를 때, 한 묶음이어야 한다")
    func keepsSamePrefixIgnoringCase() {
        let items = (1...8).map { scan($0, name: $0.isMultiple(of: 2) ? "SCAN_\($0).jpg" : "scan_\($0).tif") }
        #expect(FilmScanBatch.detected(in: items).map(\.items.count) == [8])
    }

    @Test("이웃 간격은 짧아도 들어온 시간이 1시간을 넘게 이어질 때, 1시간 안쪽까지만 한 묶음이어야 한다")
    func capsBatchSpan() {
        let nineMinutes = (0..<8).map { scan($0, secondsAfter: TimeInterval($0 * 9 * 60)) }
        #expect(FilmScanBatch.detected(in: nineMinutes).isEmpty)

        let fiveMinutes = (0..<30).map { scan($0, secondsAfter: TimeInterval($0 * 5 * 60)) }
        #expect(FilmScanBatch.detected(in: fiveMinutes).map(\.items.count) == [13, 13])
    }
}

struct FilmScanDefaultsTests {
    private let base: Photo

    init() throws {
        base = try #require(try MockLibrary.load().photos.first)
    }

    private func photo(
        _ id: String, rollNo: String? = nil, filmStock: String? = nil, importedDay: Int,
        folderId: String = "folder-a", takenAt: String? = nil, tzOffset: Int = 540, trashed: Bool = false
    ) throws -> Photo {
        let imported = Date(timeIntervalSince1970: 1_790_000_000 + TimeInterval(importedDay) * 86_400)
        var values: [String: Any?] = [
            "rollNo": rollNo, "filmStock": filmStock, "folderId": folderId, "tzOffset": tzOffset,
            "importedAt": imported.timeIntervalSinceReferenceDate, "takenAtOverride": nil,
            "deletedAt": trashed ? imported.timeIntervalSinceReferenceDate : nil,
        ]
        if let takenAt {
            values["takenAtOriginal"] = try Date(takenAt, strategy: .iso8601).timeIntervalSinceReferenceDate
        }
        return try base.changing(id: id, values)
    }

    @Test("직전 롤이 07일 때, 다음 롤 번호는 앞의 0을 지킨 08이어야 한다")
    func nextRollKeepsZero() throws {
        let photos = [
            try photo("old", rollNo: "12", filmStock: "Gold 200", importedDay: 0),
            try photo("latest", rollNo: "07", filmStock: "Portra 400", importedDay: 10),
        ]
        #expect(FilmScanDefaults.nextRollNo(after: photos) == "08")
        #expect(FilmScanDefaults.nextRollNo(after: []) == FilmScanDefaults.firstRollNo)
    }

    @Test("롤 번호 끝이 숫자일 때, 끝의 숫자만 하나 올리고 아니면 비워 둬야 한다")
    func incrementsTrailingNumber() {
        #expect(FilmScanDefaults.incremented("09") == "10")
        #expect(FilmScanDefaults.incremented("99") == "100")
        #expect(FilmScanDefaults.incremented("7") == "8")
        #expect(FilmScanDefaults.incremented("A007") == "A008")
        #expect(FilmScanDefaults.incremented("제주") == nil)
        #expect(FilmScanDefaults.incremented("") == nil)
        #expect(FilmScanDefaults.incremented("99999999999999999999") == nil)
    }

    @Test("필름 종류를 여러 번 썼을 때, 최근에 가져온 것부터 한 번씩 나와야 한다")
    func ordersFilmStocksByRecent() throws {
        let photos = [
            try photo("1", filmStock: "Gold 200", importedDay: 1),
            try photo("2", filmStock: "Portra 400", importedDay: 2),
            try photo("3", filmStock: "ColorPlus 200", importedDay: 3),
            try photo("4", filmStock: " gold 200 ", importedDay: 4),
            try photo("5", filmStock: "", importedDay: 5),
            try photo("6", filmStock: "Trashed 100", importedDay: 6, trashed: true),
            try photo("7", importedDay: 7),
        ]
        #expect(FilmScanDefaults.recentFilmStocks(in: photos) == ["gold 200", "ColorPlus 200", "Portra 400"])
    }

    @Test("고른 기간에 찍은 사진이 있는 폴더가 여럿일 때, 많은 폴더부터 나오고 받은 편지함과 휴지통은 빠져야 한다")
    func suggestsFoldersWithSameDays() throws {
        let photos = [
            try photo("a1", importedDay: 0, folderId: "jeju", takenAt: "2026-10-01T03:00:00Z"),
            try photo("a2", importedDay: 0, folderId: "jeju", takenAt: "2026-10-02T03:00:00Z"),
            try photo("b1", importedDay: 0, folderId: "keep", takenAt: "2026-10-03T03:00:00Z"),
            try photo("in", importedDay: 0, folderId: "inbox", takenAt: "2026-10-02T03:00:00Z"),
            try photo("t1", importedDay: 0, folderId: "trash", takenAt: "2026-10-02T03:00:00Z", trashed: true),
            try photo("out", importedDay: 0, folderId: "other", takenAt: "2026-10-04T03:00:00Z"),
            // UTC로는 9월 30일 밤이지만 찍은 곳(+9시간)에서는 10월 1일 아침이다.
            try photo("edge", importedDay: 0, folderId: "keep", takenAt: "2026-09-30T23:30:00Z"),
            try photo("edge2", importedDay: 0, folderId: "keep", takenAt: "2026-10-03T14:30:00Z"),
            // UTC로는 10월 3일이지만 찍은 곳에서는 10월 4일 새벽이다.
            try photo("late", importedDay: 0, folderId: "late", takenAt: "2026-10-03T15:30:00Z"),
        ]
        let folders = FilmScanDefaults.suggestedFolderIds(for: "2026-10-01"..."2026-10-03", in: photos, inboxId: "inbox")

        #expect(folders == ["keep", "jeju"])
        #expect(FilmScanDefaults.suggestedFolderIds(for: "2026-10-05"..."2026-10-05", in: photos, inboxId: "inbox").isEmpty)
    }
}

struct FilmScanDatesTests {
    @Test("36장을 10.01~10.03에 넣을 때, 파일 순서대로 12장씩 나뉘어야 한다")
    func splitsEvenly() {
        let days = FilmScanDates.days(count: 36, from: "2026-10-01", through: "2026-10-03")
        let expected = Array(repeating: "2026-10-01", count: 12) + Array(repeating: "2026-10-02", count: 12)
            + Array(repeating: "2026-10-03", count: 12)
        #expect(days == expected)
    }

    @Test("장 수가 날 수로 나누어떨어지지 않을 때, 남는 장은 기간에 고르게 흩어지고 날짜는 순서대로여야 한다")
    func spreadsRemainder() throws {
        let six = try #require(FilmScanDates.days(count: 6, from: "2026-10-01", through: "2026-10-04"))
        #expect(six == ["2026-10-01", "2026-10-01", "2026-10-02", "2026-10-03", "2026-10-03", "2026-10-04"])

        let days = try #require(FilmScanDates.days(count: 10, from: "2026-10-30", through: "2026-11-01"))
        #expect(days == ["2026-10-30", "2026-10-30", "2026-10-30", "2026-10-30",
                         "2026-10-31", "2026-10-31", "2026-10-31",
                         "2026-11-01", "2026-11-01", "2026-11-01"])
        #expect(days == days.sorted())
    }

    @Test("하루만 고르거나 날짜가 잘못됐을 때, 모두 그날이거나 nil이어야 한다")
    func handlesSingleDayAndBadInput() {
        #expect(FilmScanDates.days(count: 3, from: "2026-10-01", through: "2026-10-01") == ["2026-10-01", "2026-10-01", "2026-10-01"])
        #expect(FilmScanDates.days(count: 0, from: "2026-10-01", through: "2026-10-02") == [])
        #expect(FilmScanDates.days(count: 3, from: "2026-10-03", through: "2026-10-01") == nil)
        #expect(FilmScanDates.days(count: 3, from: "어제", through: "2026-10-01") == nil)
    }

    @Test("날보다 사진이 적을 때, 순서를 지키며 기간 안에 흩어져야 한다")
    func spreadsFewPhotos() {
        #expect(FilmScanDates.days(count: 2, from: "2026-10-01", through: "2026-10-04") == ["2026-10-01", "2026-10-03"])
    }

    @Test("찍은 시각을 만들 때, 찍은 곳의 날짜가 나눈 날짜와 같고 시각 순서가 파일 순서와 같아야 한다")
    func makesOrderedTakenAts() throws {
        let base = try #require(try MockLibrary.load().photos.first)
        for tzOffset in [540, 0, -600, 840] {
            let days = try #require(FilmScanDates.days(count: 36, from: "2026-12-30", through: "2027-01-01"))
            let takenAts = try #require(
                FilmScanDates.takenAts(count: 36, from: "2026-12-30", through: "2027-01-01", tzOffset: tzOffset)
            )
            let photo = try base.changing(id: "scan", ["tzOffset": tzOffset])

            #expect(takenAts.map { photo.localDay(of: $0) } == days, "\(tzOffset)")
            #expect(takenAts == takenAts.sorted() && Set(takenAts).count == takenAts.count, "\(tzOffset)")
            #expect(photo.localTimeText(of: takenAts[0]) == "2026.12.30 12:00", "\(tzOffset)")
        }
    }
}
