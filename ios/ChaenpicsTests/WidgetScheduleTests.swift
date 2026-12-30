import Foundation
import Testing
@testable import Chaenpics

private let seoul = TimeZone(identifier: "Asia/Seoul")!
private let utc = TimeZone(identifier: "UTC")!

private func photo(_ id: String, day: String = "2026-03-01") -> WidgetPhoto {
    WidgetPhoto(photoId: id, thumbnail: "\(id).jpg", day: day)
}

/// 2026-12-22 서울 09:00(00:00 UTC)에 만든 목록.
private func feeds(day: String = "2026-12-22", generatedAt: String = "2026-12-22T00:00:00Z") -> WidgetFeeds {
    WidgetFeeds(
        version: WidgetFeeds.currentVersion,
        generatedAt: try! Date(generatedAt, strategy: .iso8601),
        day: day,
        feeds: [
            WidgetFeed(
                source: .favorites, title: "즐겨찾기",
                onThisDay: [photo("fav-otd", day: "2025-12-22")], picks: [photo("fav-1"), photo("fav-2")]
            ),
            WidgetFeed(source: .folder(id: "folder-travel"), title: "여행", onThisDay: [], picks: [photo("travel-1")]),
            WidgetFeed(source: .tag(id: "tag-kong"), title: "콩이", onThisDay: [], picks: [photo("kong-1")]),
            WidgetFeed(source: .folder(id: "folder-empty"), title: "빈 폴더", onThisDay: [], picks: []),
        ]
    )
}

private func at(_ iso: String) -> Date { try! Date(iso, strategy: .iso8601) }

private extension [(date: Date, slot: WidgetSlot)] {
    var photoIds: [String?] {
        map { if case .photo(let shown) = $0.slot { shown.photo.photoId } else { nil } }
    }

    var firstShown: WidgetShownPhoto? {
        guard case .photo(let shown) = first?.slot else { return nil }
        return shown
    }
}

/// 위젯 편집에서 고른 값과 시각에 따라 어떤 사진을 보여주는지.
struct WidgetScheduleTests {
    /// 서울 12-22 07:10. 하루치 차례의 첫 칸이다(`WidgetSchedule.firstHour`).
    private let start = at("2026-12-21T22:10:00Z")

    @Test("편집에서 즐겨찾기, 폴더, 태그를 바꾸면 그곳의 사진이 나와야 한다")
    func selectionChangesPhotos() {
        let ids = [
            WidgetSelection(onThisDayFirst: false),
            WidgetSelection(source: .folder(id: "folder-travel")),
            WidgetSelection(source: .tag(id: "tag-kong")),
        ].map { WidgetSchedule.slots(feeds: feeds(), selection: $0, from: start, timeZone: seoul, count: 1).photoIds }
        #expect(ids == [["fav-1"], ["travel-1"], ["kong-1"]])
    }

    @Test("\"n년 전 오늘 먼저\"를 켜면 그 사진이 먼저, 끄면 하루치 사진이 먼저 나와야 한다")
    func onThisDayFirstToggle() {
        let on = WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(), from: start, timeZone: seoul, count: 3
        )
        let off = WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(onThisDayFirst: false),
            from: start, timeZone: seoul, count: 3
        )
        #expect(on.photoIds == ["fav-otd", "fav-1", "fav-2"])
        #expect(off.photoIds == ["fav-1", "fav-2", "fav-otd"])
        #expect(on.firstShown?.yearsAgoText == "1년 전 오늘")
    }

    @Test("목록을 만든 날이 지나면 \"n년 전 오늘\"을 앞에 두지도, 그렇게 적지도 않아야 한다")
    func staleFeedIgnoresOnThisDay() {
        // 서울 기준 12-23 07:10. 목록은 12-22에 만들었다.
        func slots(onThisDayFirst: Bool) -> [(date: Date, slot: WidgetSlot)] {
            WidgetSchedule.slots(
                feeds: feeds(), selection: WidgetSelection(onThisDayFirst: onThisDayFirst),
                from: at("2026-12-22T22:10:00Z"), timeZone: seoul, count: 3
            )
        }
        #expect(slots(onThisDayFirst: true).photoIds == slots(onThisDayFirst: false).photoIds)
        for case .photo(let shown) in slots(onThisDayFirst: true).map(\.slot) { #expect(shown.yearsAgo == nil) }
    }

    @Test("같은 시각이라도 날짜는 기기 시간대로 정해야 한다", arguments: [(seoul, false), (utc, true)])
    func dayFollowsTimeZone(timeZone: TimeZone, fresh: Bool) {
        // UTC로는 12-22 16:00, 서울로는 12-23 01:00.
        let slots = WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(),
            from: at("2026-12-22T16:00:00Z"), timeZone: timeZone, count: 3
        )
        #expect(slots.contains { if case .photo(let s) = $0.slot { s.yearsAgo == 1 } else { false } } == fresh)
    }

    @Test("1시간마다 다음 사진으로 넘어가고, 다시 그려도 같은 시각에는 같은 사진이어야 한다")
    func hourlyAndStable() {
        let selection = WidgetSelection(onThisDayFirst: false)
        let slots = WidgetSchedule.slots(feeds: feeds(), selection: selection, from: start, timeZone: seoul, count: 4)
        #expect(slots.map(\.date) == [
            start, at("2026-12-21T23:00:00Z"), at("2026-12-22T00:00:00Z"), at("2026-12-22T01:00:00Z"),
        ])
        #expect(slots.photoIds == ["fav-1", "fav-2", "fav-otd", "fav-1"])

        let redrawn = WidgetSchedule.slots(
            feeds: feeds(), selection: selection, from: at("2026-12-22T00:30:00Z"), timeZone: seoul, count: 1
        )
        #expect(redrawn.photoIds == ["fav-otd"])
    }

    @Test("앱을 열고 닫아 그날 목록을 다시 써도 같은 시각에는 같은 사진이어야 한다")
    func rewrittenFeedKeepsPlace() {
        let at1300 = at("2026-12-22T04:00:00Z")
        let ids = ["2026-12-22T00:00:00Z", "2026-12-22T03:40:00Z"].map { generatedAt in
            WidgetSchedule.slots(
                feeds: feeds(generatedAt: generatedAt), selection: WidgetSelection(), from: at1300, timeZone: seoul, count: 3
            ).photoIds
        }
        #expect(ids[0] == ids[1])
    }

    @Test("자정을 넘어 \"n년 전 오늘\"이 앞에서 빠져도 같은 사진이 연달아 나오지 않아야 한다")
    func acrossMidnight() {
        // 서울 12-22 22:00부터 12-23 03:00까지.
        let ids = WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(), from: at("2026-12-22T13:00:00Z"), timeZone: seoul, count: 6
        ).photoIds
        #expect(zip(ids, ids.dropFirst()).allSatisfy { $0 != $1 })
    }

    @Test("썸네일이 없는 사진은 건너뛰어야 한다")
    func skipsMissingThumbnails() {
        let slots = WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(), from: start, timeZone: seoul, count: 2,
            hasThumbnail: { $0.photoId != "fav-otd" }
        )
        #expect(slots.photoIds == ["fav-1", "fav-2"])
    }

    @Test("목록이 없거나 고른 곳에 사진이 없으면 빈 상태를 보여야 한다")
    func emptyStates() {
        func empty(_ feeds: WidgetFeeds?, _ selection: WidgetSelection) -> WidgetEmpty? {
            guard case .empty(let empty) = WidgetSchedule.slots(
                feeds: feeds, selection: selection, from: start, timeZone: seoul
            ).first?.slot else { return nil }
            return empty
        }
        #expect(empty(nil, WidgetSelection()) == .notReady)
        #expect(empty(feeds(), WidgetSelection(source: .folder(id: "folder-empty"))) == .noPhotos)
        // 저장된 값을 알아보지 못하면 즐겨찾기로 바꾸지 않는다.
        #expect(empty(feeds(), WidgetSelection(source: nil)) == .noPhotos)
        // 고른 뒤에 숨긴 인물의 태그는 목록에서 빠진다.
        #expect(empty(feeds(), WidgetSelection(source: .tag(id: "tag-hidden"))) == .noPhotos)
        #expect(WidgetEmpty.noPhotos.message == "보여줄 사진이 없어요")
    }

    @Test("화면에 없는 고른 곳과 날짜를 VoiceOver가 읽어야 한다")
    func copy() throws {
        let travel = try #require(WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(source: .folder(id: "folder-travel")),
            from: start, timeZone: seoul, count: 1
        ).firstShown)
        #expect(travel.accessibilityLabel == "여행 폴더 사진, 2026년 3월 1일")
        #expect(travel.url?.absoluteString == "chaenpics://photo/travel-1?from=folder:folder-travel")

        let favorite = try #require(WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(), from: start, timeZone: seoul, count: 1
        ).firstShown)
        #expect(favorite.accessibilityLabel.hasPrefix("즐겨찾기 사진, "))
        #expect(favorite.accessibilityLabel.hasSuffix(", 1년 전 오늘"))

        let kong = try #require(WidgetSchedule.slots(
            feeds: feeds(), selection: WidgetSelection(source: .tag(id: "tag-kong")), from: start, timeZone: seoul, count: 1
        ).firstShown)
        #expect(kong.accessibilityLabel.hasPrefix("콩이 태그 사진, "))
    }

    @Test("편집에 저장한 글에서 고른 곳을 되살려야 한다", arguments: [
        WidgetSource.favorites, .folder(id: "folder-travel"), .tag(id: "tag-kong"),
    ])
    func sourceKeyRoundTrip(source: WidgetSource) {
        #expect(WidgetSource(key: source.key) == source)
        #expect(WidgetSource(key: "album:1") == nil)
    }

    @Test("n년 전 오늘은 달과 날이 같고 해가 앞선 날만이어야 한다")
    func yearsAgo() {
        #expect(WidgetSchedule.yearsAgo("2023-12-22", today: "2026-12-22") == 3)
        #expect(WidgetSchedule.yearsAgo("2026-12-22", today: "2026-12-22") == nil)
        #expect(WidgetSchedule.yearsAgo("2025-12-21", today: "2026-12-22") == nil)
    }
}
