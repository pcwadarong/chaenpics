import Foundation
import Testing
@testable import Chaenpics

private let today = try! Date("2026-12-21T03:00:00Z", strategy: .iso8601)
private let days30: TimeInterval = 30 * 24 * 60 * 60
private let stackIds: Set<Photo.ID> = ["photo-45", "photo-46", "photo-47", "photo-48", "photo-49"]
private let video = CleanupItem.ID(kind: .largeVideo, targetId: "photo-04")
private let group = CleanupItem.ID(kind: .similarGroup, targetId: "group-1")
/// `MockLibrary.pairRaw(with: "photo-57")`로 만든 RAW와 JPEG 묶음.
private let pairIds: Set<Photo.ID> = ["photo-57", "photo-57-raw"]

private extension MockLibrary {
    func photo(_ id: Photo.ID) throws -> Photo { try #require(photos.first { $0.id == id }) }

    mutating func replace(_ id: Photo.ID, _ values: [String: Any?]) throws {
        let index = try #require(photos.firstIndex { $0.id == id })
        photos[index] = try photos[index].changing(id: id, values)
    }

    /// `id` 앞에 RAW 짝("{id}-raw")을 넣어 RAW와 JPEG 묶음으로 만든다. 표지가 목록 뒤에 있어도 맨 앞에 오는지 보려고 앞에 넣는다.
    mutating func pairRaw(with id: Photo.ID, _ values: [String: Any?] = [:]) throws {
        try replace(id, ["bundleId": "bundle-\(id)"])
        let index = try #require(photos.firstIndex { $0.id == id })
        let rawId = "\(id)-raw"
        let defaults: [String: Any?] = [
            "mime": "image/x-adobe-dng", "fileName": "\(rawId).DNG", "bytes": 25_000_000,
            "sha256": String(repeating: "f", count: 64), "r2Key": "originals/\(rawId).dng",
        ]
        photos.insert(try photos[index].changing(id: rawId, defaults.merging(values) { $1 }), at: index)
    }

    func contents(members: [SimilarMember]? = nil, dismissed: [CleanupItem.ID] = []) -> CleanupContents {
        CleanupContents(
            photos: photos.filter { $0.deletedAt == nil }, folders: folders, similarMembers: members ?? similarMembers,
            dismissed: dismissed.map { DismissedCleanupItem(id: $0, dismissedAt: today) }, inboxId: "folder-inbox", readAt: today
        )
    }
}

private extension CleanupContents {
    func ids(_ kind: CleanupKind) -> [String] { items(kind).map(\.id.targetId) }
    var group: CleanupItem? { items(.similarGroup).first }
}

private extension MockPhotoRepository {
    func trash(_ ids: Set<Photo.ID>) async throws {
        _ = try await trashPhotos(ids, confirmedCount: ids.count, changeId: PhotoChange.newId())
    }

    var trashedIds: Set<Photo.ID> {
        get async throws { Set(try await trashedPhotos().map(\.id)) }
    }
}

/// 무엇을 모아 보여주고 용량을 어떻게 더하는지.
struct CleanupContentsTests {
    private var library: MockLibrary

    init() throws { library = try .load() }

    @Test("목데이터를 읽었을 때, 분류마다 맞는 사진만 용량이 큰 것부터 나와야 한다")
    func collectsByKind() {
        let contents = library.contents()
        #expect(contents.ids(.largeVideo) == ["photo-04"])
        #expect(contents.ids(.similarGroup) == ["group-1"])
        #expect(contents.ids(.screenshot) == [
            "photo-17", "photo-16", "photo-15", "photo-14", "photo-05", "photo-13", "photo-12", "photo-11",
        ])
        #expect(contents.ids(.blogWaiting) == ["photo-27", "photo-26", "photo-25", "photo-24"])
        #expect(contents.ids(.blurry) == ["photo-49", "photo-57", "photo-33", "photo-09"])
    }

    @Test("동영상이 1분일 때는 아니고, 1분을 넘을 때만 큰 동영상이어야 한다")
    func largeVideoIsOverOneMinute() throws {
        var library = library
        try library.replace("photo-27", ["durationMs": 60_000])
        try library.replace("photo-38", ["durationMs": 60_001])
        #expect(library.contents().ids(.largeVideo) == ["photo-04", "photo-38"])
    }

    @Test("한 사진이 여러 분류에 걸렸을 때, 분류마다 나오지만 전체 용량에는 한 번만 더해야 한다")
    func countsSharedPhotoOnce() throws {
        let before = library.contents().totalBytes
        var library = library
        let old = today.addingTimeInterval(-days30 * 2).timeIntervalSinceReferenceDate
        // 큰 동영상이면서 블로그 대기, 묶음에서 지울 사진이면서 블로그 대기.
        try library.replace("photo-04", ["folderId": "folder-blog", "importedAt": old])
        try library.replace("photo-45", ["folderId": "folder-blog", "importedAt": old])
        let contents = library.contents()
        #expect(Set(contents.ids(.blogWaiting)).isSuperset(of: ["photo-04", "photo-45"]))
        #expect(contents.ids(.largeVideo) == ["photo-04"])
        #expect(contents.totalBytes == before)
    }

    @Test("한 분류에서만 다시 추천 안 하기로 했을 때, 다른 분류에는 남고 용량도 그대로여야 한다")
    func dismissalIsPerKind() throws {
        var library = library
        try library.replace("photo-04", ["folderId": "folder-blog", "importedAt": today.timeIntervalSinceReferenceDate - days30 * 2])
        let before = library.contents().totalBytes
        var contents = library.contents(dismissed: [video])
        #expect(contents.items(.largeVideo).isEmpty && contents.ids(.blogWaiting).contains("photo-04"))
        #expect(contents.totalBytes == before)
        let blog = CleanupItem.ID(kind: .blogWaiting, targetId: "photo-04")
        contents.setDismissed(blog, at: today + 1)
        #expect(contents.totalBytes == before - 1_240_004_948)
        #expect(contents.dismissedItems.map(\.id) == [blog, video], "최근에 정한 것이 먼저다")
    }

    @Test("사진이 휴지통에 있을 때, 목록과 용량과 다시 추천 안 하는 목록에 모두 나오지 않아야 한다")
    func trashedPhotosAreNotCounted() throws {
        var library = library
        let before = library.contents().totalBytes
        try library.replace("photo-04", ["deletedAt": today.timeIntervalSinceReferenceDate])
        let contents = library.contents()
        #expect(contents.items(.largeVideo).isEmpty)
        #expect(contents.totalBytes == before - 1_240_004_948)
        #expect(library.contents(dismissed: [video]).dismissedItems.isEmpty)
    }

    /// 시간대와 상관없이 같은지 보려고 UTC로도 돌린다.
    @Test("블로그 대기에 있는 사진을 가져온 지 정확히 30일일 때는 아니고, 1초라도 넘었을 때 나와야 한다")
    func blogWaitsOver30Days() throws {
        var library = library
        for (id, age) in [("photo-19", days30 - 1), ("photo-20", days30), ("photo-21", days30 + 1)] {
            try library.replace(id, ["importedAt": today.addingTimeInterval(-age).timeIntervalSinceReferenceDate])
        }
        let ids = library.contents().ids(.blogWaiting)
        #expect(ids.contains("photo-21") && !ids.contains("photo-20") && !ids.contains("photo-19"))
    }

    @Test("블로그 대기의 하위 폴더에 있을 때도 나오고, 다른 폴더 안의 같은 이름이면 나오지 않아야 한다")
    func blogIncludesSubfolders() throws {
        var library = library
        func folder(_ id: String, _ name: String, in parentId: String) -> Folder {
            Folder(id: id, parentId: parentId, name: name, sortOrder: 0, coverPhotoId: nil, offlinePinned: false, updatedAt: today)
        }
        library.folders += [folder("topic", "제주 글", in: "folder-blog"), folder("other", "블로그 대기", in: "folder-keep")]
        try library.replace("photo-55", ["folderId": "topic"])
        try library.replace("photo-56", ["folderId": "other"])
        let ids = library.contents().ids(.blogWaiting)
        #expect(ids.contains("photo-55") && !ids.contains("photo-56"))
    }

    @Test("선명도가 기준보다 낮을 때만 흐린 사진이고, 기준과 같거나 아직 재지 않았거나 영상, 스크린샷이면 나오지 않아야 한다")
    func blurryIsBelowThreshold() throws {
        var library = library
        let limit = SharpnessAnalyzer.blurryBelow
        try library.replace("photo-01", ["blurScore": limit])
        try library.replace("photo-02", ["blurScore": limit.nextDown])
        try library.replace("photo-09", ["blurScore": NSNull()])
        // 라이브 포토와 필름 스캔은 사진이다. 무늬 없는 한 색이어도(0) 흐린 사진에 넣는다.
        try library.replace("photo-03", ["blurScore": 0.0])
        try library.replace("photo-40", ["blurScore": 1.0])
        // 동영상과 화면 녹화는 첫 장면의 점수라 넣지 않는다.
        try library.replace("photo-38", ["blurScore": 1.0])
        try library.replace("photo-17", ["blurScore": 1.0])
        // 스크린샷은 무늬가 적은 화면이면 점수가 낮다. 스크린샷 분류에만 나온다.
        try library.replace("photo-05", ["blurScore": 1.0])
        let ids = Set(library.contents().ids(.blurry))
        #expect(ids.isSuperset(of: ["photo-02", "photo-03", "photo-40"]))
        #expect(ids.isDisjoint(with: ["photo-01", "photo-09", "photo-38", "photo-17", "photo-05"]))
    }

    @Test("흐린 사진이 묶음이나 블로그 대기에도 있을 때, 목록마다 나오지만 전체 용량에는 한 번만 더해야 한다")
    func blurryOverlapCountsOnce() throws {
        var library = library
        // 묶음에서 지울 사진이면서 흐린 사진(목데이터 그대로).
        try library.replace("photo-49", ["blurScore": 100.0])
        let before = library.contents().totalBytes
        try library.replace("photo-49", ["blurScore": 10.0])
        try library.replace("photo-24", ["blurScore": 10.0])
        let contents = library.contents()
        #expect(contents.ids(.blurry).contains("photo-49") && contents.ids(.blurry).contains("photo-24"))
        #expect(contents.group?.removablePhotos.contains { $0.id == "photo-49" } == true)
        #expect(contents.ids(.blogWaiting).contains("photo-24"))
        #expect(contents.totalBytes == before, "두 장 모두 이미 다른 목록에서 더했다")

        // 묶음에서 남길 사진은 묶음에서는 지우지 않지만, 흐리면 흐린 사진에서는 지울 수 있어 그만큼 늘어난다.
        try library.replace("photo-46", ["blurScore": 10.0])
        #expect(try library.contents().totalBytes == before + library.photo("photo-46").bytes)
    }

    @Test("흐린 사진을 다시 추천 안 하기로 했다가 되돌렸을 때, 흐린 사진에서만 빠졌다가 돌아와야 한다")
    func blurryDismissalIsUndone() throws {
        let blurry = CleanupItem.ID(kind: .blurry, targetId: "photo-49")
        var contents = library.contents()
        let before = contents
        contents.setDismissed(blurry, at: today)
        #expect(!contents.ids(.blurry).contains("photo-49"))
        #expect(contents.group?.photos.contains { $0.id == "photo-49" } == true, "묶음에는 남는다")
        #expect(contents.dismissedItems.map(\.id) == [blurry])
        #expect(contents.totalBytes == before.totalBytes, "묶음에서 지울 사진이라 용량은 그대로다")

        contents.setDismissed(blurry, at: nil)
        #expect(contents.ids(.blurry) == before.ids(.blurry) && contents.dismissedItems.isEmpty)
    }

    @Test("흐린 사진이 휴지통에 있을 때, 목록과 용량과 다시 추천 안 하는 목록에 나오지 않아야 한다")
    func trashedBlurryIsNotShown() throws {
        var library = library
        let before = library.contents().totalBytes
        try library.replace("photo-57", ["deletedAt": today.timeIntervalSinceReferenceDate])
        let contents = library.contents(dismissed: [CleanupItem.ID(kind: .blurry, targetId: "photo-57")])
        #expect(!contents.ids(.blurry).contains("photo-57"))
        #expect(contents.dismissedItems.isEmpty)
        #expect(library.contents().totalBytes == before - 2_870_509)
    }

    @Test("흐린 사진이 RAW와 JPEG 묶음일 때, 표지가 앞인 한 항목으로 나오고 두 장 모두 지울 대상이며 용량은 두 장을 더해야 한다")
    func blurryPairIsOneItem() throws {
        var library = library
        let before = library.contents().totalBytes
        try library.pairRaw(with: "photo-57", ["blurScore": 300.0])
        let contents = library.contents()
        let items = contents.items(.blurry).filter { $0.photos.contains { pairIds.contains($0.id) } }
        let item = try #require(items.first)
        #expect(items.count == 1 && item.id.targetId == "photo-57")
        #expect(item.photos.map(\.id) == ["photo-57", "photo-57-raw"] && item.isRawPair)
        #expect(Set(item.trashTarget.photos.map(\.id)) == pairIds && item.trashTarget.keptGroups.isEmpty)
        #expect(item.bytes == 2_870_509 + 25_000_000)
        #expect(contents.totalBytes == before + 25_000_000)
    }

    @Test("RAW와 JPEG의 선명도가 다를 때, 표지(RAW가 아닌 사진)의 점수로만 흐린 사진인지 정해야 한다")
    func pairUsesCoverScore() throws {
        var sharpCover = library
        try sharpCover.replace("photo-57", ["blurScore": 300.0])
        try sharpCover.pairRaw(with: "photo-57", ["blurScore": 1.0])
        #expect(sharpCover.contents().items(.blurry).allSatisfy { pairIds.isDisjoint(with: $0.photos.map(\.id)) })

        var blurryCover = library
        try blurryCover.pairRaw(with: "photo-57", ["blurScore": 300.0])
        #expect(blurryCover.contents().ids(.blurry).filter { pairIds.contains($0) } == ["photo-57"])
    }

    @Test("RAW와 JPEG 묶음을 다시 추천 안 하기로 했다가 되돌렸을 때, 두 장이 함께 빠졌다가 함께 돌아와야 한다")
    func pairDismissalIsPerPair() throws {
        var library = library
        try library.pairRaw(with: "photo-57")
        let id = CleanupItem.ID(kind: .blurry, targetId: "photo-57")
        var contents = library.contents()
        let before = contents
        contents.setDismissed(id, at: today)
        #expect(contents.items(.blurry).allSatisfy { pairIds.isDisjoint(with: $0.photos.map(\.id)) })
        #expect(contents.dismissedItems.map(\.id) == [id] && Set(contents.dismissedItems[0].photos.map(\.id)) == pairIds)
        #expect(contents.totalBytes == before.totalBytes - 2_870_509 - 25_000_000)

        contents.setDismissed(id, at: nil)
        #expect(contents.ids(.blurry) == before.ids(.blurry) && contents.totalBytes == before.totalBytes)
    }

    @Test("묶음으로 보기 전에 RAW 한 장만 다시 추천 안 하기로 했을 때, 묶음 전체가 빠지고 그 기록을 지워 되돌릴 수 있어야 한다")
    func pairFollowsEarlierDismissal() throws {
        var library = library
        try library.pairRaw(with: "photo-57")
        let rawId = CleanupItem.ID(kind: .blurry, targetId: "photo-57-raw")
        var contents = library.contents(dismissed: [rawId])
        #expect(contents.items(.blurry).allSatisfy { pairIds.isDisjoint(with: $0.photos.map(\.id)) })
        #expect(contents.dismissedItems.map(\.id) == [rawId] && contents.dismissedItems[0].photos.count == 2)

        contents.setDismissed(rawId, at: nil)
        #expect(contents.ids(.blurry).contains("photo-57") && contents.dismissedItems.isEmpty)
    }

    @Test("블로그 대기에 RAW와 JPEG 묶음이 있을 때, 표지를 가져온 때로 정한 한 항목만 나와야 한다")
    func blogPairIsOneItem() throws {
        var library = library
        // 짝은 방금 가져왔어도 표지가 30일을 넘었으면 함께 나온다.
        try library.pairRaw(with: "photo-24", ["importedAt": today.timeIntervalSinceReferenceDate])
        let items = library.contents().items(.blogWaiting).filter { $0.photos.contains { $0.id.hasPrefix("photo-24") } }
        #expect(items.map(\.id.targetId) == ["photo-24"] && items.first?.photos.count == 2)

        var fresh = library
        try fresh.replace("photo-24", ["importedAt": today.timeIntervalSinceReferenceDate])
        try fresh.replace("photo-24-raw", ["importedAt": today.addingTimeInterval(-days30 * 2).timeIntervalSinceReferenceDate])
        #expect(fresh.contents().items(.blogWaiting).allSatisfy { !$0.photos.contains { $0.id.hasPrefix("photo-24") } })
    }

    @Test("묶음을 보여줄 때, 추천해 둔 한 장을 남기고 나머지만 지울 대상과 용량에 넣어야 한다")
    func keepsRecommendedPhoto() throws {
        let item = try #require(library.contents().group)
        #expect(item.keptPhoto?.id == "photo-46" && item.photos.first?.id == "photo-46")
        #expect(Set(item.removablePhotos.map(\.id)) == stackIds.subtracting(["photo-46"]))
        #expect(item.bytes == library.photos.filter { stackIds.contains($0.id) && $0.id != "photo-46" }.reduce(0) { $0 + $1.bytes })
        #expect(item.trashTarget.keptPhotoIds == ["photo-46"])
    }

    @Test("추천해 둔 사진이 휴지통으로 갔을 때, 해상도, 촬영 정보, 비슷한 정도의 순서로 다시 정하고 한 장만 남으면 나오지 않아야 한다")
    func choosesNextPhotoToKeep() throws {
        var library = library
        library.photos.removeAll { $0.id == "photo-46" }
        #expect(library.contents().group?.keptPhoto?.id == "photo-47", "거리가 가장 가깝다")
        try library.replace("photo-47", ["exifJson": NSNull()])
        #expect(library.contents().group?.keptPhoto?.id == "photo-45", "촬영 정보가 있다")
        try library.replace("photo-49", ["width": 8_064])
        #expect(library.contents().group?.keptPhoto?.id == "photo-49", "해상도가 가장 크다")
        library.photos.removeAll { ["photo-45", "photo-47", "photo-48"].contains($0.id) }
        #expect(library.contents().items(.similarGroup).isEmpty)
    }

    @Test("한 사진이 묶음 두 개에 있을 때, 한 묶음에서 남긴 사진이 다른 묶음에서 지워지지 않아야 한다")
    func sharedMemberStaysInOneGroup() throws {
        let members = library.similarMembers + [
            SimilarMember(groupId: "group-2", photoId: "photo-46", distance: 0.1, keep: false),
            SimilarMember(groupId: "group-2", photoId: "photo-50", distance: 0, keep: true),
            SimilarMember(groupId: "group-2", photoId: "photo-51", distance: 0.2, keep: false),
        ]
        let items = library.contents(members: members).items(.similarGroup)
        #expect(items.count == 2)
        let keptIds = Set(items.compactMap(\.keptPhoto?.id))
        #expect(keptIds == ["photo-46", "photo-50"])
        #expect(keptIds.isDisjoint(with: items.flatMap(\.removablePhotos).map(\.id)))
    }

    @Test("묶음에서 지울 사진에 RAW 짝이 있을 때, 짝도 지울 대상과 장 수와 용량에 들어가야 한다")
    func groupTrashesPairOfRemoved() throws {
        var library = library
        let before = library.contents()
        let beforeBytes = try #require(before.group).bytes
        try library.pairRaw(with: "photo-47")
        let contents = library.contents()
        let item = try #require(contents.group)
        let removed = try library.photo("photo-47")
        #expect(item.photos.map(\.id).sorted() == stackIds.sorted(), "묶음 줄의 썸네일은 구성원만이다")
        #expect(item.pairedPhotos.map(\.id) == ["photo-47-raw"] && item.hasPairedPhoto(removed))
        #expect(Set(item.removablePhotos.map(\.id)) == stackIds.subtracting(["photo-46"]).union(["photo-47-raw"]))
        #expect(item.removablePhotos.count == 5 && item.trashTarget.changingIds.count == 5)
        #expect(item.trashTarget.keptPhotoIds == ["photo-46"])
        #expect(item.bytes == beforeBytes + 25_000_000)
        #expect(contents.totalBytes == before.totalBytes + 25_000_000)
    }

    @Test("남길 사진에 RAW 짝이 있을 때, 그 짝은 묶음 구성원이어도 지울 대상과 용량에 들어가지 않아야 한다", arguments: [false, true])
    func groupKeepsPairOfKept(_ pairIsMember: Bool) throws {
        var library = library
        let before = try #require(library.contents().group)
        try library.pairRaw(with: "photo-46")
        let members = library.similarMembers
            + (pairIsMember ? [SimilarMember(groupId: "group-1", photoId: "photo-46-raw", distance: 0.01, keep: false)] : [])
        let item = try #require(library.contents(members: members).group)
        #expect(item.keptPhoto?.id == "photo-46")
        #expect(item.photos.contains { $0.id == "photo-46-raw" } == pairIsMember)
        #expect(Set(item.removablePhotos.map(\.id)) == stackIds.subtracting(["photo-46"]))
        #expect(!item.trashTarget.changingIds.contains("photo-46-raw") && !item.trashTarget.changingIds.contains("photo-46"))
        #expect(item.bytes == before.bytes)
        // 줄에서도 짝이 남는 사진으로 보여야 시트의 장 수와 어긋나 보이지 않는다.
        let pair = try library.photo("photo-46-raw")
        let kept = try library.photo("photo-46")
        #expect(item.isKept(pair) && item.hasPairedPhoto(pair) && item.hasPairedPhoto(kept))
    }

    @Test("지울 사진의 짝이 다른 묶음의 구성원일 때, 그 묶음의 남길 사진이라도 짝으로 함께 지우거나 옮기지 않아야 한다")
    func groupLeavesPairInOtherGroup() throws {
        var library = library
        try library.pairRaw(with: "photo-47")
        let members = library.similarMembers + [
            SimilarMember(groupId: "group-2", photoId: "photo-47-raw", distance: 0, keep: true),
            SimilarMember(groupId: "group-2", photoId: "photo-50", distance: 0.1, keep: false),
        ]
        let items = library.contents(members: members).items(.similarGroup)
        let first = try #require(items.first { $0.id.targetId == "group-1" })
        let second = try #require(items.first { $0.id.targetId == "group-2" })
        #expect(first.pairedPhotos.isEmpty && second.pairedPhotos.isEmpty)
        #expect(!first.trashTarget.changingIds.contains("photo-47-raw") && !first.movablePhotos.contains { $0.id == "photo-47-raw" })
        #expect(second.keptPhoto?.id == "photo-47-raw" && second.trashTarget.changingIds == ["photo-50"])
    }

    @Test("짝이 없거나, 짝이 휴지통에 있거나, 짝도 구성원일 때, 사진마다 한 번만 지울 대상에 들어가야 한다")
    func groupSendsEachPhotoOnce() throws {
        var library = library
        // photo-45는 짝이 없다.
        try library.pairRaw(with: "photo-47")
        try library.pairRaw(with: "photo-48", ["deletedAt": today.timeIntervalSinceReferenceDate])
        try library.pairRaw(with: "photo-49")
        let members = library.similarMembers + [SimilarMember(groupId: "group-1", photoId: "photo-49-raw", distance: 0.3, keep: false)]
        let item = try #require(library.contents(members: members).group)
        let ids = item.trashTarget.photos.map(\.id)
        #expect(ids.count == Set(ids).count)
        #expect(Set(ids) == ["photo-45", "photo-47", "photo-47-raw", "photo-48", "photo-49", "photo-49-raw"])
        #expect(item.pairedPhotos.map(\.id) == ["photo-47-raw"], "휴지통의 짝과 구성원인 짝은 따로 넣지 않는다")
        #expect(item.bytes == item.trashTarget.photos.reduce(0) { $0 + $1.bytes })
    }

    @Test("묶음에 남길 사진과 그 짝만 남았을 때, 지울 것이 없어 목록에 나오지 않아야 한다")
    func groupOfKeptPairOnlyIsHidden() throws {
        var library = library
        try library.pairRaw(with: "photo-46")
        let members = [
            SimilarMember(groupId: "group-1", photoId: "photo-46", distance: 0, keep: true),
            SimilarMember(groupId: "group-1", photoId: "photo-46-raw", distance: 0.01, keep: false),
        ]
        let contents = library.contents(members: members)
        #expect(contents.items(.similarGroup).isEmpty && contents.dismissedItems.isEmpty)
    }
}

/// 정리 화면에서 보내고, 옮기고, 다시 추천하지 않는 순서.
@MainActor
struct CleanupModelTests {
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

    @Test("분류에 항목이 없을 때, 그 분류의 카드는 빠지고 보던 분류는 남은 첫 분류로 옮겨야 한다")
    func hidesEmptyKinds() async throws {
        let screen = await open(MockPhotoRepository(library: library))
        let byKind = screen.model.itemsByKind
        // 날짜 추천은 폰에서 견준 뒤에야 항목이 생긴다(`DateSuggestionCleanupTests`).
        #expect(CleanupModel.visibleKinds(byKind) == CleanupKind.allCases.filter { $0 != .dateSuggestion })
        #expect(CleanupModel.shownKind(preferring: .blurry, among: CleanupModel.visibleKinds(byKind)) == .blurry)

        var empty = byKind
        empty[.largeVideo] = []
        empty[.blurry] = []
        empty[.copyPair] = []
        let visible = CleanupModel.visibleKinds(empty)
        #expect(visible == [.similarGroup, .screenshot, .blogWaiting])
        #expect(CleanupModel.shownKind(preferring: .largeVideo, among: visible) == .similarGroup)
        #expect(CleanupModel.shownKind(preferring: .blurry, among: visible) == .similarGroup)
        #expect(CleanupModel.shownKind(preferring: .screenshot, among: visible) == .screenshot)
    }

    @Test("모든 분류가 비었을 때, 보이는 분류가 없고 보던 분류를 그대로 가리켜야 한다")
    func showsNoKindWhenAllEmpty() {
        let visible = CleanupModel.visibleKinds(Dictionary(uniqueKeysWithValues: CleanupKind.allCases.map { ($0, []) }))
        #expect(visible.isEmpty)
        #expect(CleanupModel.shownKind(preferring: .screenshot, among: visible) == .screenshot)
    }

    @Test("묶음을 휴지통으로 보냈다가 되돌렸을 때, 남길 사진은 그대로고 목록과 용량이 처음과 같아야 한다")
    func trashesGroupAndUndoes() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let before = try screen.contents
        let item = try #require(before.group)
        let form = BatchForm(target: item.trashTarget, editor: screen.editor)
        #expect(form.target.detail == "비슷한 사진 5장 중 4장을 휴지통으로 보내고 1장을 남겨요. 30일이 지나면 원본까지 완전히 지워져요")
        #expect(form.target.confirmTitle == "4장 휴지통으로 보내기")

        #expect(await form.save())
        #expect(try await repository.trashedIds == stackIds.subtracting(["photo-46"]))
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.items(.similarGroup).isEmpty)
        #expect(try screen.contents.totalBytes == before.totalBytes - item.bytes)

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(try await repository.trashedIds.isEmpty)
        #expect(try screen.contents.group == item && screen.contents.totalBytes == before.totalBytes)
    }

    @Test("묶음의 지울 사진과 남길 사진에 모두 RAW 짝이 있을 때, 지울 사진의 짝만 함께 보내고 되돌리면 모두 돌아와야 한다")
    func trashesGroupWithPairsAndUndoes() async throws {
        var library = library
        try library.pairRaw(with: "photo-46")
        try library.pairRaw(with: "photo-47")
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let before = try screen.contents
        let item = try #require(before.group)
        let form = BatchForm(target: item.trashTarget, editor: screen.editor)
        #expect(form.target.detail == "비슷한 사진 5장 중 4장을 휴지통으로 보내고 1장을 남겨요. 함께 찍은 RAW와 JPEG 짝 1장도 같이 보내요. "
            + "30일이 지나면 원본까지 완전히 지워져요")
        #expect(form.target.confirmTitle == "5장 휴지통으로 보내기")

        #expect(await form.save())
        let sent = stackIds.subtracting(["photo-46"]).union(["photo-47-raw"])
        #expect(try await repository.trashedIds == sent)
        #expect(screen.editor.batchChanges.last?.count == 5)
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.items(.similarGroup).isEmpty)
        #expect(try screen.contents.totalBytes == before.totalBytes - item.bytes)

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(try await repository.trashedIds.isEmpty)
        #expect(try screen.contents.group == item && screen.contents.totalBytes == before.totalBytes)
    }

    @Test("흐린 RAW와 JPEG 묶음을 휴지통으로 보냈다가 되돌렸을 때, 두 장이 함께 갔다가 함께 돌아와야 한다")
    func trashesRawPairAndUndoes() async throws {
        var library = library
        try library.pairRaw(with: "photo-57")
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let before = try screen.contents
        let item = try #require(before.items(.blurry).first { $0.id.targetId == "photo-57" })
        let form = BatchForm(target: item.trashTarget, editor: screen.editor)
        #expect(form.target.confirmTitle == "2장 휴지통으로 보내기")

        #expect(await form.save())
        #expect(try await repository.trashedIds == pairIds)
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.items(.blurry).allSatisfy { pairIds.isDisjoint(with: $0.photos.map(\.id)) })
        #expect(try screen.contents.totalBytes == before.totalBytes - item.bytes)

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(try await repository.trashedIds.isEmpty)
        #expect(try screen.contents.items(.blurry).contains(item))
    }

    @Test("RAW와 JPEG 두 장 모두에 다시 추천 안 함 기록이 있을 때, 다시 추천하기를 한 번 누르면 두 기록이 모두 지워지고 돌아와야 한다")
    func restoresPairWithBothRecords() async throws {
        var library = library
        try library.pairRaw(with: "photo-57")
        let repository = MockPhotoRepository(library: library)
        let ids = pairIds.sorted().map { CleanupItem.ID(kind: .blurry, targetId: $0) }
        for id in ids { try await repository.setDismissed(true, id) }
        let screen = await open(repository)
        let item = try #require(try screen.contents.dismissedItems.first)
        #expect(try screen.contents.dismissedItems.count == 1 && item.id.targetId == "photo-57")

        await screen.model.setDismissed(false, [item.id])
        #expect(try await repository.dismissedCleanupItems().isEmpty)
        #expect(try screen.contents.dismissedItems.isEmpty && screen.contents.ids(.blurry).contains("photo-57"))
        #expect(screen.model.failureMessage == nil)
    }

    @Test("확인하는 사이에 남길 사진이 휴지통으로 갔을 때, 나머지를 하나도 보내지 않고 이어서 누를 수도 없어야 한다")
    func stopsWhenKeptPhotoIsGone() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let form = BatchForm(target: try #require(try screen.contents.group).trashTarget, editor: screen.editor)
        try await repository.trash(["photo-46"])

        #expect(await !form.save())
        #expect(form.errorMessage?.contains("남기려던 사진") == true && !form.hasPhotosToChange)
        form.confirmAgain()
        #expect(await !form.save())
        #expect(try await repository.trashedIds == ["photo-46"])
        screen.model.loader.applySavedEdits()
        let item = try #require(try screen.contents.group)
        #expect(item.keptPhoto?.id == "photo-47" && item.photos.count == 4)
    }

    @Test("보내지 못해 다시 누르는 사이나 장 수를 다시 확인하는 사이에 남길 사진이 없어졌을 때도, 보내지 않아야 한다", arguments: [true, false])
    func stopsWhenKeptPhotoIsGoneLater(_ losesRequest: Bool) async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 && losesRequest ? .fail : .normal })
        let screen = await open(repository)
        let form = BatchForm(target: try #require(try screen.contents.group).trashTarget, editor: screen.editor)
        if !losesRequest { try await base.trash(["photo-45"]) }
        #expect(await !form.save())
        if !losesRequest { form.confirmAgain() }
        #expect(form.isConfirming && form.hasPhotosToChange)

        try await base.trash(["photo-46"])
        #expect(await !form.save())
        #expect(try await base.trashedIds == (losesRequest ? ["photo-46"] : ["photo-45", "photo-46"]))
    }

    @Test("남길 사진이 있는 것을 확인한 직후에 그 사진이 휴지통으로 갔을 때도, 나머지를 보내지 않아야 한다")
    func stopsWhenKeptPhotoGoesBetweenReads() async throws {
        let base = MockPhotoRepository(library: library)
        var repository = ScriptedRepository(base: base)
        let target = try #require(try await open(repository).contents.group).trashTarget
        let firstCheck = await repository.photoReads.count + 1
        repository.onPhotoRead = { read in
            if read == firstCheck { try? await base.trash(["photo-46"]) }
        }
        let form = BatchForm(target: target, editor: PhotoEditor(repository: repository))
        #expect(await !form.save())
        #expect(form.errorMessage?.contains("남기려던 사진") == true && !form.hasPhotosToChange)
        #expect(try await base.trashedIds == ["photo-46"])
    }

    @Test("보냈는데 응답만 받지 못한 뒤 남긴 사진도 없어졌을 때, 나머지가 이미 휴지통에 있을 수 있다고 알려야 한다")
    func tellsToCheckTrash() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 1 ? .succeedThenFail : .normal }))
        let form = BatchForm(target: try #require(try screen.contents.group).trashTarget, editor: screen.editor)
        #expect(await !form.save())
        try await base.trash(["photo-46"])
        #expect(await !form.save())
        #expect(form.errorMessage == "남기려던 사진도 휴지통으로 갔거나 지워졌어요. 먼저 보낸 사진이 이미 휴지통에 있을 수 있으니 휴지통을 확인해 주세요")
        // 시트를 닫으면 화면이 다시 읽는다.
        #expect(form.isUncertain && !form.hasPhotosToChange)
    }

    @Test("화면을 연 뒤 목록이 달라졌을 때, 본 사진 말고는 휴지통에 가지 않고 달라진 장 수를 다시 확인받아야 한다")
    func trashesOnlyPhotosSeen() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let seen = try #require(try screen.contents.group).trashTarget
        let videoForm = BatchForm(target: try #require(try screen.contents.items(.largeVideo).first).trashTarget, editor: screen.editor)
        try await repository.trash(["photo-04", "photo-45"])
        await screen.model.loader.load()

        #expect(await !videoForm.save())
        #expect(try await repository.trashedIds == ["photo-04", "photo-45"])
        let form = BatchForm(target: seen, editor: screen.editor)
        #expect(await !form.save() && !form.isConfirming)
        form.confirmAgain()
        #expect(form.target.confirmTitle == "3장 휴지통으로 보내기")
        #expect(await form.save())
        #expect(try await repository.trashedIds == stackIds.subtracting(["photo-46"]).union(["photo-04"]))
    }

    @Test("다른 폴더로 옮겼다가 되돌렸을 때, 블로그 대기 목록에서 빠졌다가 돌아와야 한다")
    func movesOutOfBlog() async throws {
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let item = try #require(try screen.contents.items(.blogWaiting).first)
        let form = MoveForm(photos: item.photos, model: screen.model, editor: screen.editor)
        form.pick(try #require(library.folders.first { $0.id == "folder-keep" }))
        #expect(await form.move())
        screen.model.loader.applySavedEdits()
        #expect(try !screen.contents.ids(.blogWaiting).contains(item.id.targetId))
        #expect(try await repository.photo(id: item.id.targetId).folderId == "folder-keep")

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(try screen.contents.items(.blogWaiting).first == item)
    }

    @Test("비슷한 사진 묶음을 옮길 때, 남길 사진과 지울 사진의 RAW 짝도 같은 폴더로 가고 사진 장 수로 확인받아야 한다")
    func movesGroupWithPairs() async throws {
        var library = library
        try library.pairRaw(with: "photo-46")
        try library.pairRaw(with: "photo-47")
        let repository = MockPhotoRepository(library: library)
        let screen = await open(repository)
        let item = try #require(try screen.contents.group)
        let moved = stackIds.union(["photo-46-raw", "photo-47-raw"])
        #expect(Set(item.movablePhotos.map(\.id)) == moved && item.movablePhotos.count == moved.count)
        let form = MoveForm(photos: item.movablePhotos, model: screen.model, editor: screen.editor)
        form.pick(try #require(library.folders.first { $0.id == "folder-keep" }))
        #expect(form.batch?.target.confirmTitle == "7장 옮기기")
        #expect(form.batch?.target.detail == "고른 사진 7장을 간직 폴더로 옮겨요. 그중 2장은 함께 보관한 RAW와 JPEG 짝이에요")
        #expect(await form.move())
        for id in moved { #expect(try await repository.photo(id: id).folderId == "folder-keep", "\(id)") }

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        for id in moved {
            let original = try #require(library.photos.first { $0.id == id }).folderId
            #expect(try await repository.photo(id: id).folderId == original, "\(id)")
        }
    }

    @Test("시트에서 새 폴더를 만들었을 때, 다시 읽기 전에도 옮길 곳에 바로 나와야 한다")
    func createsFolderWhileMoving() async throws {
        let screen = await open(MockPhotoRepository(library: library))
        let form = MoveForm(photos: try screen.contents.items(.largeVideo)[0].photos, model: screen.model, editor: screen.editor)
        try await form.createFolder(name: "영상")
        #expect(form.destination?.name == "영상" && form.rows.contains { $0.folder.name == "영상" })
    }

    @Test("다시 추천 안 함을 저장했을 때, 화면을 새로 열어도 나오지 않고 되돌리면 다시 나와야 한다")
    func dismissalSurvivesReopening() async throws {
        let repository = MockPhotoRepository(library: library)
        let first = await open(repository)
        let before = try first.contents
        await first.model.setDismissed(true, [video])
        await first.model.setDismissed(true, [group])
        #expect(try first.contents.items(.largeVideo).isEmpty)

        let second = await open(repository)
        #expect(try second.contents.items(.largeVideo).isEmpty && second.contents.items(.similarGroup).isEmpty)
        #expect(Set(try second.contents.dismissedItems.map(\.id)) == [video, group])
        #expect(try second.contents.totalBytes == first.contents.totalBytes)
        #expect(try await repository.trashedIds.isEmpty)

        await second.model.setDismissed(false, [video])
        await second.model.setDismissed(false, [group])
        let third = await open(repository)
        #expect(try third.contents.dismissedItems.isEmpty && third.contents.totalBytes == before.totalBytes)
        #expect(try third.contents.group == before.group)
    }

    @Test("다시 추천 안 함을 저장하지 못했을 때, 목록에 그대로 있고 알리며 다시 저장하면 빠져야 한다")
    func failedDismissalStays() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 1 || $0 == 3 ? .fail : .normal }))
        let before = try screen.contents.totalBytes
        await screen.model.setDismissed(true, [video])
        #expect(try screen.contents.ids(.largeVideo) == ["photo-04"] && screen.contents.dismissedItems.isEmpty)
        #expect(try screen.contents.totalBytes == before)
        #expect(screen.model.failureMessage == "다시 추천 안 함 1개를 저장하지 못했어요")
        #expect(try await base.dismissedCleanupItems().isEmpty)

        screen.model.retry()
        try await waitUntil { (try? screen.contents.dismissedItems.count) == 1 }
        #expect(screen.model.failureMessage == nil)

        await screen.model.setDismissed(false, [video])
        #expect(try screen.contents.dismissedItems.map(\.id) == [video] && screen.contents.items(.largeVideo).isEmpty)
        #expect(screen.model.failureMessage == "다시 추천하기 1개를 저장하지 못했어요")
    }

    @Test("저장됐는데 응답만 받지 못했을 때, 다시 읽으면 빠지고 실패 알림도 없어져야 한다")
    func lostResponseIsReconciled() async throws {
        let screen = await open(ScriptedRepository(
            base: MockPhotoRepository(library: library), editStep: { $0 == 1 ? .succeedThenFail : .normal }
        ))
        await screen.model.setDismissed(true, [video])
        #expect(screen.model.failureMessage != nil)
        await screen.model.loader.load()
        #expect(try screen.contents.items(.largeVideo).isEmpty && screen.model.failureMessage == nil)
    }

    @Test("다시 읽는 중에 다른 항목을 다시 추천 안 하기로 했을 때, 그 읽기가 버려져도 휴지통에 간 사진이 목록과 용량에 남지 않아야 한다", .timeLimit(.minutes(1)))
    func dismissalKeepsReading() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, step: { $0 == 2 ? .wait : .normal })
        let screen = await open(repository)
        try await base.trash(stackIds.subtracting(["photo-46"]))
        let reading = Task { await screen.model.loader.load() }
        await repository.gate.waitForCalls(1)
        await screen.model.setDismissed(true, [video])
        await repository.gate.open(1)
        await reading.value
        try await waitUntil { (try? screen.contents.group) == nil }
        let fresh = await open(base)
        #expect(try screen.contents.totalBytes == fresh.contents.totalBytes)
        #expect(try screen.contents.dismissedItems.map(\.id) == [video])
    }

    @Test("저장하는 중에는 보이는 목록에서만 빼 두고, 또 눌러도 한 번만 보내야 한다", .timeLimit(.minutes(1)))
    func dismissalHidesWhileSaving() async throws {
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), editStep: { _ in .wait })
        let screen = await open(repository)
        let saving = Task { await screen.model.setDismissed(true, [video]) }
        await repository.editGate.waitForCalls(1)
        #expect(screen.model.savingIds == [video])
        #expect(try screen.contents.ids(.largeVideo) == ["photo-04"] && screen.model.items(.largeVideo).isEmpty)
        await screen.model.setDismissed(true, [video])
        await repository.editGate.open(1)
        await saving.value
        #expect(await repository.editCalls.count == 1)
        #expect(try screen.contents.items(.largeVideo).isEmpty && screen.model.savingIds.isEmpty)
    }

    @Test("흐린 사진을 다시 추천 안 하기로 했을 때, 화면을 새로 열어도 흐린 사진에만 없고 되돌리면 다시 나와야 한다")
    func blurryDismissalSurvivesReopening() async throws {
        let repository = MockPhotoRepository(library: library)
        let blurry = CleanupItem.ID(kind: .blurry, targetId: "photo-49")
        let first = await open(repository)
        let before = try first.contents
        await first.model.setDismissed(true, [blurry])

        let second = await open(repository)
        #expect(try !second.contents.ids(.blurry).contains("photo-49"))
        #expect(try second.contents.group == before.group)
        #expect(try second.contents.dismissedItems.map(\.id) == [blurry])

        await second.model.setDismissed(false, [blurry])
        let third = await open(repository)
        #expect(try third.contents.ids(.blurry) == before.ids(.blurry) && third.contents.dismissedItems.isEmpty)
        #expect(try await repository.trashedIds.isEmpty)
    }

    @Test("없는 사진이나 묶음을 보냈을 때 거절하고, 사진을 완전히 지우면 그 기록도 없애며 인물 탭의 숨김과 섞이지 않아야 한다")
    func mockStoresDismissals() async throws {
        let repository = MockPhotoRepository(library: library, purgeWait: 0, now: { today })
        await #expect(throws: PhotoRepositoryError.photoNotFound("none")) {
            try await repository.setDismissed(true, .init(kind: .screenshot, targetId: "none"))
        }
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "none"))
        }
        let old = CleanupItem.ID(kind: .blogWaiting, targetId: "photo-26")
        try await repository.setDismissed(true, old)
        try await repository.setDismissed(true, video)
        #expect(try await repository.dismissedSuggestions().isEmpty)

        try await repository.trash(["photo-26"])
        let target = PurgeTarget(photos: try await repository.trashedPhotos())
        _ = try await repository.purgePhotos(target.deletedAtById, confirmedCount: 1)
        #expect(try await repository.dismissedCleanupItems().map(\.id) == [video])
    }
}

/// 화면이 상태를 제대로 보여주는지.
@MainActor
struct CleanupScreenTests {
    private func screen(_ repository: any PhotoRepository) throws -> HostedScreen {
        try HostedScreen(CleanupScreen(repository: repository, editor: PhotoEditor(repository: repository)))
    }

    /// 정리 칸은 용량까지 읽어서 앞부분으로 찾는다.
    private func cell(_ prefix: String, in screen: HostedScreen) async throws -> NSObject {
        try await waitUntil { screen.elements.contains { $0.accessibilityLabel?.hasPrefix(prefix) == true } }
        return try #require(screen.elements.first { $0.accessibilityLabel?.hasPrefix(prefix) == true })
    }

    /// VoiceOver에서 칸을 두 번 누르면 고른다.
    private func pick(_ prefix: String, in screen: HostedScreen) async throws {
        #expect(try await cell(prefix, in: screen).activate())
    }

    /// 칸의 "크게 보기" 동작으로 사진을 연다.
    private func openLarge(_ prefix: String, in screen: HostedScreen) async throws {
        let action = try #require(try await cell(prefix, in: screen).accessibilityCustomActions?.first { $0.name == "크게 보기" })
        #expect(action.actionHandler?(action) == true)
    }

    private func photoCells(_ screen: HostedScreen) -> [NSObject] {
        screen.elements.filter { $0.accessibilityLabel?.contains(", 2026.") == true || $0.accessibilityLabel?.hasPrefix("사진, 2026.") == true }
    }

    @Test("휴지통으로 보내기가 거절됐을 때, 정리 탭이 다시 읽어 서버의 새 묶음을 보여야 한다", .timeLimit(.minutes(1)))
    func rereadsAfterTrashFailure() async throws {
        let library = try MockLibrary.load()
        let repository = ScriptedRepository(base: MockPhotoRepository(library: library), editStep: { _ in .refuseUnverified })
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(CleanupScreen(repository: repository, editor: editor))
        try await screen.find("정리하면 아낄 수 있는 용량이에요")
        try await Task.sleep(for: .milliseconds(300))
        let reads = await repository.photoReads.count

        let photo = try #require(library.photos.first { $0.id == "photo-04" })
        editor.batchSender.send(BatchForm(target: BatchTarget(action: .trash, photos: [photo]), editor: editor))
        await editor.batchSender.untilIdle()
        #expect(editor.batchSender.failures.count == 1)
        // 보내기 전 확인 한 번(목 저장소는 전체 읽기로 센다)과 실패 뒤 다시 읽기 한 번이다.
        try await waitUntil { await repository.photoReads.count == reads + 2 }
    }

    @Test("흐린 사진에 RAW와 JPEG 묶음이 있을 때, 한 칸으로 보이고 고르면 두 장을 세어야 한다", .timeLimit(.minutes(1)))
    func showsRawPairAsOneCell() async throws {
        var library = try MockLibrary.load()
        try library.pairRaw(with: "photo-57")
        let screen = try screen(MockPhotoRepository(library: library))
        var labels: [String] { screen.elements.compactMap(\.accessibilityLabel) }
        try await waitUntil { labels.contains { $0.hasPrefix("흐린 사진, 흔들림·초점 나감 4장, ") } }
        try await screen.tap(try #require(labels.first { $0.hasPrefix("흐린 사진, ") }))
        try await waitUntil { labels.contains { $0.contains(", RAW와 JPEG, ") } }
        #expect(photoCells(screen).count == 4, "\(labels)")
        #expect(labels.count { $0.contains(", RAW와 JPEG, ") } == 1)

        try await pick(try #require(labels.first { $0.contains(", RAW와 JPEG, ") }), in: screen)
        try await waitUntil { labels.contains { $0.hasPrefix("2장 선택 · ") } }
    }

    @Test("다시 추천 안 함을 저장하지 못했다가 다시 저장했을 때, 실패한 동안은 남아 있고 그 뒤에 모아 보는 화면에서 되돌릴 수 있어야 한다",
          .timeLimit(.minutes(1)))
    func dismissesAndRestores() async throws {
        let screen = try screen(MockPhotoRepository(library: .load(), trouble: .init(failedEditCount: 1)))
        let title = "동영상, 2026.12.16 · 여의도"
        try await pick(title, in: screen)
        for label in ["고른 것 다시 추천 안 함", "고른 사진 이동", "고른 사진 삭제", "고르기 해제"] {
            #expect(try await screen.find(label).accessibilityFrame.height >= 44, "\(label)")
        }
        try await screen.tap("고른 것 다시 추천 안 함")
        try await screen.find("다시 추천 안 함 1개를 저장하지 못했어요")
        _ = try await cell(title, in: screen)
        #expect(!screen.exists("다시 추천 안 하기로 한 항목 1개"))
        #expect(!screen.exists("고른 사진 삭제"), "저장하지 못해 돌아온 칸은 고른 것에 남지 않는다")

        try await screen.tap("다시 저장")
        try await screen.tap("다시 추천 안 하기로 한 항목 1개")
        try await pick("큰 동영상, \(title)", in: screen)
        try await screen.tap("고른 것 다시 추천하기")
        try await screen.find("다시 추천 안 하기로 한 항목이 없어요")
        try await screen.back(to: "정리")
        _ = try await cell(title, in: screen)
    }

    @Test("비슷한 사진을 묶음째 골라 지웠을 때, 남길 사진은 빼고 장 수를 확인받은 뒤 되돌리기가 나와야 한다", .timeLimit(.minutes(1)))
    func trashesSimilarPhotos() async throws {
        let screen = try screen(MockPhotoRepository(library: .load()))
        try await screen.tap("비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB")
        let kept = try await cell("사진, 2026.10.03 · 서귀포, 남길 사진", in: screen)
        #expect(try #require(screen.element("비슷한 사진, 30분 안에 찍음 1묶음, 12.6MB")).isSelected)
        try await screen.tap("이 묶음에서 남길 사진 빼고 4장 고르기")
        var labels: [String] { screen.elements.compactMap(\.accessibilityLabel) }
        // 창 아래의 칸은 그리지 않아 장 수는 막대로 보고, 보이는 칸은 남길 사진만 빼고 골랐는지 본다.
        try await waitUntil { labels.contains { $0.hasPrefix("4장 선택 · ") } }
        #expect(labels.contains { $0.hasPrefix("4장 선택 · ") }, "\(labels)")
        let cells = photoCells(screen)
        #expect(cells.count >= 2)
        #expect(cells.map(\.isSelected) == cells.map { $0.accessibilityLabel?.contains(", 남길 사진,") == false })
        #expect(!kept.isSelected)
        try await screen.tap("고른 사진 삭제")
        try await screen.find("사진 4장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
        try await screen.tap("사진 4장 삭제")
        try await screen.find("사진 4장을 휴지통으로 보냈어요")
        // 비어 버린 분류는 카드가 사라지고 남은 첫 분류(큰 동영상)로 옮겨 간다.
        try await waitUntil { !screen.elements.contains { $0.accessibilityLabel?.hasPrefix("비슷한 사진, ") == true } }
        try await screen.find("큰 동영상 · 1개")
        #expect(screen.exists("되돌리기"))
    }

    @Test("정리 탭의 사진 정보에서 태그를 눌렀을 때, 연결 보기가 열리고 다른 탭에서 그 사람을 합친 뒤 돌아오면 남은 사람이 보여야 한다",
          .timeLimit(.minutes(1)))
    func opensConnections() async throws {
        var library = try MockLibrary.load()
        library.photoTags.append(PhotoTag(photoId: "photo-04", tagId: "tag-jimin"))
        let repository = MockPhotoRepository(library: library)
        let editor = PhotoEditor(repository: repository)
        let screen = try HostedScreen(CleanupScreen(repository: repository, editor: editor))
        try await openLarge("동영상, 2026.12.16 · 여의도, 12분 34초", in: screen)
        try await screen.tap("정보 보기")
        try await screen.find("지민")
        // 화면이 넘어가는 중에는 손가락으로 누를 수 없다. 앞 화면이 사라진 뒤에 누른다.
        try await waitUntil { !screen.exists("정리하면 아낄 수 있는 용량이에요") }
        try await screen.tap("지민")
        try await screen.find("가운데 지민, 3장")
        // 이름 바꾸기와 합치기는 되돌리기 알림이 있는 인물 탭에서만 한다.
        #expect(!screen.exists("이름 · 숨기기"))

        let people = PeopleModel(repository: repository, editor: editor)
        await people.loader.load()
        let jimin = try #require(people.loader.value?.person("tag-jimin")).tag
        try await people.save(.person(jimin), as: .existing("tag-mom"), confirmedCount: 3, changeId: "merge")
        try await screen.back(to: "사진")
        try await screen.find("태그 추가")
        try await screen.find("엄마")
        // 넘어가는 중에는 연결 보기의 지민이 아직 있다.
        try await waitUntil { !screen.elements.contains { $0.accessibilityLabel?.hasPrefix("가운데 ") == true } }
        #expect(!screen.exists("지민"))
        try await screen.back(to: "정리")
        try await screen.find("정리하면 아낄 수 있는 용량이에요")
    }
}

private let secondGroupMembers = [
    SimilarMember(groupId: "group-2", photoId: "photo-36", distance: 0, keep: true),
    SimilarMember(groupId: "group-2", photoId: "photo-37", distance: 0.1, keep: false),
    SimilarMember(groupId: "group-2", photoId: "photo-39", distance: 0.2, keep: false),
]

/// 그리드에서 고른 것과 실제로 지울 사진. 고른 것과 지워지는 것이 다르면 안 된다.
struct CleanupSelectionTests {
    private var library: MockLibrary

    init() throws { library = try .load() }

    private var twoGroups: [CleanupItem] {
        library.contents(members: library.similarMembers + secondGroupMembers).items(.similarGroup)
            .sorted { $0.id.targetId < $1.id.targetId }
    }

    @Test("비슷한 사진 묶음 둘에서 모두 고르기를 했을 때, 묶음마다 남길 사진만 빼고 남길 사진을 묶음별로 지켜야 한다")
    func selectAllKeepsEachGroupsKeptPhoto() throws {
        let items = twoGroups
        var selection = CleanupSelection()
        selection.selectAll(items)

        let target = try #require(selection.trashTarget(in: items))
        #expect(Set(target.photos.map(\.id)) == ["photo-45", "photo-47", "photo-48", "photo-49", "photo-37", "photo-39"])
        #expect(target.keptGroups.map(\.groupId) == ["group-1", "group-2"])
        #expect(target.keptGroups.map(\.keptPhotoId) == ["photo-46", "photo-36"])
        #expect(Set(target.keptGroups[0].photoIds) == ["photo-45", "photo-47", "photo-48", "photo-49"])
        #expect(target.usesKeptGroups)
        #expect(selection.picksAll(of: items))
        #expect(target.detail == "비슷한 사진 묶음 2개에서 6장을 휴지통으로 보내요. 나머지 묶음 2개는 남길 사진을 남겨요. "
            + "30일이 지나면 원본까지 완전히 지워져요")
        // 삭제 버튼의 확인 창은 글이 잘리지 않게 짧다. 남길 사진이 모두 남으면 한 장을 지울 때와 같다.
        #expect(target.trashMessage == "사진 \(target.changingPhotos.count)장을 휴지통으로 보내요. 30일 동안 되돌릴 수 있어요.")
    }

    @Test("남길 사진까지 직접 골랐을 때, 그 묶음은 남길 사진 없이 모두 지우고 시트에 그렇게 적어야 한다")
    func pickingKeptPhotoDeletesWholeGroup() throws {
        let items = twoGroups
        var selection = CleanupSelection()
        selection.toggle("photo-46", of: items[0])
        selection.toggle("photo-37", of: items[1])

        let target = try #require(selection.trashTarget(in: items))
        #expect(Set(target.photos.map(\.id)) == stackIds.union(["photo-37"]))
        #expect(target.keptGroups.map(\.keptPhotoId) == [nil, "photo-36"])
        #expect(target.detail.contains("남길 사진까지 고른 묶음 1개는 남는 사진 없이 모두 지워요"))
        #expect(target.trashMessage == "사진 \(target.changingPhotos.count)장을 휴지통으로 보내요. 묶음 1개에는 남는 사진이 없어요.")

        let one = try #require(CleanupSelection.picking(["photo-46"], of: items[0]).trashTarget(in: [items[0]]))
        #expect(one.detail == "비슷한 사진 5장을 남길 사진까지 모두 휴지통으로 보내요. 이 묶음에 남는 사진이 없어요. "
            + "30일이 지나면 원본까지 완전히 지워져요")
        #expect(one.usesKeptGroups)
        #expect(one.trashMessage == "사진 \(one.changingPhotos.count)장을 휴지통으로 보내요. 이 묶음에는 남는 사진이 없어요.")
    }

    @Test("묶음에서 몇 장만 골랐을 때, 고른 사진만 지우고 묶음 전체 고르기를 두 번 누르면 남길 사진까지 모두 빠져야 한다")
    func picksPartOfGroup() throws {
        let item = try #require(library.contents().group)
        var selection = CleanupSelection()
        selection.toggle("photo-47", of: item)
        let target = try #require(selection.trashTarget(in: [item]))
        #expect(target.photos.map(\.id) == ["photo-47"] && target.keptPhotoIds == ["photo-46"] && !target.usesKeptGroups)
        #expect(target.detail == "비슷한 사진 5장 중 1장을 휴지통으로 보내고 4장을 남겨요. 30일이 지나면 원본까지 완전히 지워져요")

        selection.toggle("photo-46", of: item)
        selection.toggleAll(of: item)
        #expect(selection.picksAll(of: item))
        selection.toggleAll(of: item)
        #expect(selection.isEmpty && selection.trashTarget(in: [item]) == nil)
    }

    @Test("구성원의 RAW 짝은 고른 구성원과 함께 가고, 짝인 두 구성원은 함께 체크되어야 한다")
    func pairsFollowPickedMember() throws {
        var library = library
        try library.pairRaw(with: "photo-47")
        try library.replace("photo-48", ["bundleId": "bundle-48"])
        try library.replace("photo-49", ["bundleId": "bundle-48"])
        let item = try #require(library.contents().group)
        var selection = CleanupSelection()
        selection.toggle("photo-47", of: item)
        selection.toggle("photo-48", of: item)

        #expect(selection.contains("photo-49", of: item))
        let target = try #require(selection.trashTarget(in: [item]))
        #expect(Set(target.photos.map(\.id)) == ["photo-47", "photo-47-raw", "photo-48", "photo-49"])
        selection.toggle("photo-49", of: item)
        #expect(!selection.contains("photo-48", of: item))
        #expect(selection.trashTarget(in: [item])?.photos.map(\.id).sorted() == ["photo-47", "photo-47-raw"])
    }

    @Test("한 장짜리 RAW와 JPEG 항목을 고르면, 한 칸이지만 두 장을 함께 지워야 한다")
    func rawPairIsOneCell() throws {
        var library = library
        try library.pairRaw(with: "photo-57")
        let item = try #require(library.contents().items(.blurry).first { $0.id.targetId == "photo-57" })
        #expect(item.cells.count == 1)
        var selection = CleanupSelection()
        selection.toggle(item.cells[0].id, of: item)
        let target = try #require(selection.trashTarget(in: [item]))
        #expect(Set(target.photos.map(\.id)) == pairIds && target.keptGroups.isEmpty)
    }

    @Test("다시 읽어 칸이 없어지거나 남길 사진이 바뀌면, 그 고른 것을 버려 다른 사진이 지워지지 않아야 한다")
    func limitDropsStalePicks() throws {
        let before = try #require(library.contents().group)
        var selection = CleanupSelection()
        selection.toggle("photo-45", of: before)
        selection.toggle("photo-47", of: before)

        // 남길 사진이 photo-45로 바뀌었다. 고른 photo-45가 남길 사진이 되어 묶음 전체가 지워지면 안 된다.
        let members = library.similarMembers.map {
            SimilarMember(groupId: $0.groupId, photoId: $0.photoId, distance: $0.distance, keep: $0.photoId == "photo-45")
        }
        let after = try #require(library.contents(members: members).group)
        #expect(after.keptPhoto?.id == "photo-45")
        #expect(selection.trashTarget(in: [after]) == nil)
        selection.limit(to: [after])
        #expect(selection.isEmpty)

        let screenshots = library.contents().items(.screenshot)
        selection.selectAll(screenshots)
        selection.limit(to: Array(screenshots.dropFirst()))
        #expect(selection.itemIds(in: screenshots) == Array(screenshots.dropFirst()).map(\.id))
    }

    @Test("옆으로 끌었을 때, 시작한 칸부터 지금 칸까지 고르고 되돌아오면 지나간 칸이 처음대로여야 한다")
    func dragsRange() {
        let items = library.contents().items(.screenshot)
        let cells = items.flatMap(\.cellsInOrder)
        var selection = CleanupSelection()
        selection.drag(from: cells[0], to: cells[3], in: cells)
        #expect(selection.itemIds(in: items) == Array(items.prefix(4)).map(\.id))
        selection.drag(from: cells[0], to: cells[1], in: cells)
        #expect(selection.itemIds(in: items) == Array(items.prefix(2)).map(\.id))
        selection.endDrag()
        selection.drag(from: cells[1], to: cells[2], in: cells)
        #expect(selection.itemIds(in: items) == [items[0].id])
    }

    @Test("꾹 누른 채 끌었을 때, 누른 칸부터 고르고 이미 고른 칸에서 시작하면 끄는 동안 빼야 한다")
    func pressThenDrag() {
        let items = library.contents().items(.screenshot)
        let cells = items.flatMap(\.cellsInOrder)
        var selection = CleanupSelection()
        selection.press(cells[1])
        #expect(selection.itemIds(in: items) == [items[1].id])
        selection.drag(from: cells[1], to: cells[3], in: cells)
        #expect(selection.itemIds(in: items) == Array(items[1...3]).map(\.id))
        // 시작한 칸이 그려지지 않아 다른 칸을 시작으로 넘겨도 처음 칸부터다.
        selection.drag(from: cells[3], to: cells[2], in: cells)
        #expect(selection.itemIds(in: items) == Array(items[1...2]).map(\.id))
        selection.endDrag()

        selection.press(cells[1])
        selection.endDrag()
        #expect(selection.itemIds(in: items) == Array(items[1...2]).map(\.id), "꾹 누르기만 하면 빼지 않는다")
        selection.press(cells[1])
        selection.drag(from: cells[1], to: cells[2], in: cells)
        #expect(selection.itemIds(in: items).isEmpty)
    }

    @Test("묶음에서 한 장만 골라도, 다시 추천 안 함과 이동은 묶음 전체여야 한다")
    func dismissAndMoveUseWholeGroup() throws {
        let item = try #require(library.contents().group)
        var selection = CleanupSelection()
        selection.toggle("photo-47", of: item)
        #expect(selection.itemIds(in: [item]) == [group])
        #expect(Set(selection.movablePhotos(in: [item]).map(\.id)) == stackIds)
    }
}

/// 확인하면 바로 목록에서 빠지고 뒤에서 저장한다. 실패하면 다시 나온다.
@MainActor
struct CleanupBackgroundSaveTests {
    @MainActor
    private struct Screen {
        let model: CleanupModel
        let editor: PhotoEditor
    }

    private var library: MockLibrary

    init() throws {
        library = try .load()
        library.similarMembers += secondGroupMembers
    }

    private func open(_ repository: any PhotoRepository) async -> Screen {
        let editor = PhotoEditor(repository: repository)
        let model = CleanupModel(repository: repository, editor: editor, now: { today })
        await model.loader.load()
        return Screen(model: model, editor: editor)
    }

    @MainActor
    private func trashAll(_ kind: CleanupKind, on screen: Screen) throws -> BatchForm {
        var selection = CleanupSelection()
        selection.selectAll(screen.model.items(kind))
        let form = BatchForm(target: try #require(selection.trashTarget(in: screen.model.items(kind))), editor: screen.editor)
        screen.editor.batchSender.send(form)
        return form
    }

    @Test("두 묶음을 한 번에 지웠을 때, 저장하는 동안 목록에서 빠지고 남길 사진만 남으며 한 번에 되돌려야 한다", .timeLimit(.minutes(1)))
    func trashesTwoGroupsInBackgroundAndUndoesOnce() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let screen = await open(repository)
        _ = try trashAll(.similarGroup, on: screen)

        await repository.editGate.waitForCalls(1)
        #expect(screen.model.items(.similarGroup).isEmpty)
        #expect(!CleanupModel.visibleKinds(screen.model.itemsByKind).contains(.similarGroup))
        await repository.editGate.open(1)
        await screen.editor.batchSender.untilIdle()
        // 화면에서는 `loads`가 저장된 수정을 넣는다.
        screen.model.loader.applySavedEdits()
        #expect(screen.model.trashingIds.isEmpty)

        let sent: Set<Photo.ID> = ["photo-45", "photo-47", "photo-48", "photo-49", "photo-37", "photo-39"]
        #expect(try await base.trashedIds == sent)
        #expect(screen.editor.batchChanges.count == 1 && screen.editor.batchChanges.last?.count == 6)
        #expect(screen.model.items(.similarGroup).isEmpty && screen.editor.batchSender.failures.isEmpty)

        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        screen.model.loader.applySavedEdits()
        #expect(try await base.trashedIds.isEmpty)
        #expect(screen.model.items(.similarGroup).count == 2)
    }

    @Test("저장하지 못했을 때, 칸이 다시 나오고 알리며 다시 보내면 같은 사진만 지워야 한다", .timeLimit(.minutes(1)))
    func failedTrashComesBack() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 1 ? .fail : .normal }))
        let shown = screen.model.items(.screenshot)
        _ = try trashAll(.screenshot, on: screen)

        await screen.editor.batchSender.untilIdle()
        // 답을 잃어 다시 물은 값이 저장된 수정으로 들어온다. 화면에서는 `loads`가 넣는다.
        screen.model.loader.applySavedEdits()
        // 보내는 동안 비었던 분류가 실패해 돌아오면 카드도 돌아온다.
        #expect(CleanupModel.visibleKinds(screen.model.itemsByKind).contains(.screenshot))
        let failure = try #require(screen.editor.batchSender.failures.first)
        #expect(screen.model.items(.screenshot) == shown && screen.editor.batchSender.canRetry(failure))
        #expect(try await base.trashedIds.isEmpty)

        screen.editor.batchSender.retry(failure)
        await screen.editor.batchSender.untilIdle()
        screen.model.loader.applySavedEdits()
        #expect(screen.model.trashingIds.isEmpty && screen.editor.batchSender.failures.isEmpty)
        #expect(try await base.trashedIds == Set(shown.flatMap(\.photos).map(\.id)))
        #expect(screen.model.items(.screenshot).isEmpty)
    }

    @Test("확인한 뒤 저장하기 전에 다른 곳에서 한 장을 지웠을 때, 아무것도 지우지 않고 알리며 다시 보내지 않아야 한다", .timeLimit(.minutes(1)))
    func changedTargetIsNotSent() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(base)
        var selection = CleanupSelection()
        let items = screen.model.items(.screenshot)
        selection.selectAll(items)
        let form = BatchForm(target: try #require(selection.trashTarget(in: items)), editor: screen.editor)
        try await base.trash(["photo-11"])

        screen.editor.batchSender.send(form)
        await screen.editor.batchSender.untilIdle()
        let failure = try #require(screen.editor.batchSender.failures.first)
        #expect(try await base.trashedIds == ["photo-11"])
        #expect(!screen.editor.batchSender.canRetry(failure))
    }

    @Test("확인한 뒤 다른 곳에서 한 묶음의 남길 사진을 지웠을 때, 다른 묶음까지 아무것도 지우지 않아야 한다", .timeLimit(.minutes(1)))
    func keptPhotoGoneStopsAllGroups() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(base)
        var selection = CleanupSelection()
        let items = screen.model.items(.similarGroup)
        selection.selectAll(items)
        let form = BatchForm(target: try #require(selection.trashTarget(in: items)), editor: screen.editor)
        try await base.trash(["photo-36"])

        screen.editor.batchSender.send(form)
        await screen.editor.batchSender.untilIdle()
        #expect(try await base.trashedIds == ["photo-36"])
        #expect(screen.editor.batchSender.failures.first?.failureMessage.contains("남기려던 사진") == true)
    }

    @Test("한 항목을 보내는 동안 다른 것을 골라 지워도, 앞의 것은 고를 수 없고 차례로 보내며 둘 다 따로 되돌려야 한다", .timeLimit(.minutes(1)))
    func picksNextWhileSaving() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let screen = await open(repository)
        let first = try #require(screen.model.items(.screenshot).first)
        let firstForm = BatchForm(
            target: try #require(CleanupSelection.picking([first.cells[0].id], of: first).trashTarget(in: [first])),
            editor: screen.editor
        )
        screen.editor.batchSender.send(firstForm)
        await repository.editGate.waitForCalls(1)

        let rest = screen.model.items(.screenshot)
        #expect(!rest.contains { $0.id == first.id })
        let second = rest[0]
        let secondForm = BatchForm(
            target: try #require(CleanupSelection.picking([second.cells[0].id], of: second).trashTarget(in: [second])),
            editor: screen.editor
        )
        screen.editor.batchSender.send(secondForm)
        #expect(!screen.model.items(.screenshot).contains { $0.id == second.id })
        // 둘째는 줄에서 첫째가 끝나기를 기다린다.
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await base.trashedIds.isEmpty)
        await repository.editGate.open(1)
        await screen.editor.batchSender.untilIdle()
        screen.model.loader.applySavedEdits()
        #expect(screen.model.trashingIds.isEmpty)

        #expect(try await base.trashedIds == Set((first.photos + second.photos).map(\.id)))
        // 되돌리기는 그 묶음만 되돌린다.
        #expect(screen.editor.batchChanges.count == 2)
        try await screen.editor.undo(try #require(screen.editor.batchChanges.first))
        #expect(try await base.trashedIds == Set(second.photos.map(\.id)))
        try await screen.editor.undo(try #require(screen.editor.batchChanges.last))
        #expect(try await base.trashedIds.isEmpty)
    }

    @Test("묶음의 일부를 보내는 동안, 남길 사진은 목록에 남고 그 묶음을 다시 지워도 남길 사진은 대상이 아니며 용량은 바로 줄어야 한다",
          .timeLimit(.minutes(1)))
    func keptPhotoStaysWhileSending() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .wait : .normal })
        let screen = await open(repository)
        let before = try #require(screen.model.totalBytes)
        let group = try #require(screen.model.items(.similarGroup).first)
        let kept = try #require(group.keptPhoto)
        let removable = group.cells.filter { $0.id != kept.id }
        #expect(removable.count >= 2)
        let firstTarget = try #require(CleanupSelection.picking([removable[0].id], of: group).trashTarget(in: [group]))
        screen.editor.batchSender.send(BatchForm(target: firstTarget, editor: screen.editor))
        await repository.editGate.waitForCalls(1)

        let sending = Set(firstTarget.changingIds)
        let rest = try #require(screen.model.items(.similarGroup).first { $0.id == group.id })
        #expect(rest.keptPhoto == kept && rest.photos.allSatisfy { !sending.contains($0.id) })
        #expect(screen.model.totalBytes == before - firstTarget.changingPhotos.reduce(0) { $0 + $1.bytes })

        var selection = CleanupSelection()
        selection.selectAll([rest])
        let secondTarget = try #require(selection.trashTarget(in: [rest]))
        #expect(!secondTarget.changingIds.contains(kept.id))
        screen.editor.batchSender.send(BatchForm(target: secondTarget, editor: screen.editor))
        await repository.editGate.open(1)
        await screen.editor.batchSender.untilIdle()
        #expect(try await !base.trashedIds.contains(kept.id))
        #expect(try await base.trashedIds == sending.union(secondTarget.changingIds))
    }

    @Test("보내기가 실패하면 칸과 용량이 원래대로 돌아와야 한다", .timeLimit(.minutes(1)))
    func failedTrashRestoresBytes() async throws {
        let base = MockPhotoRepository(library: library)
        let repository = ScriptedRepository(base: base, editStep: { $0 == 1 ? .waitThenRefuse : .normal })
        let screen = await open(repository)
        let before = try #require(screen.model.totalBytes)
        let shown = screen.model.items(.screenshot)
        _ = try trashAll(.screenshot, on: screen)
        await repository.editGate.waitForCalls(1)
        #expect(screen.model.items(.screenshot).isEmpty)
        #expect(try #require(screen.model.totalBytes) < before)

        await repository.editGate.open(1)
        await screen.editor.batchSender.untilIdle()
        screen.model.loader.applySavedEdits()
        #expect(screen.model.items(.screenshot) == shown && screen.model.totalBytes == before)
    }

    @Test("여러 항목을 다시 추천 안 함으로 할 때 일부만 저장되면, 저장한 것만 빠지고 되돌리기는 그것을 모두 되돌려야 한다", .timeLimit(.minutes(1)))
    func batchDismissalHandlesPartialFailure() async throws {
        let base = MockPhotoRepository(library: library)
        let screen = await open(ScriptedRepository(base: base, editStep: { $0 == 2 ? .fail : .normal }))
        let ids = Array(screen.model.items(.screenshot).prefix(3)).map(\.id)

        await screen.model.setDismissed(true, ids)
        let saved = try #require(screen.model.dismissal)
        #expect(saved.count == 2 && Set(saved).isSubset(of: ids))
        let failed = try #require(Set(ids).subtracting(saved).first)
        #expect(screen.model.items(.screenshot).contains { $0.id == failed })
        #expect(screen.model.failureMessage == "다시 추천 안 함 1개를 저장하지 못했어요")
        #expect(Set(try await base.dismissedCleanupItems().map(\.id)) == Set(saved))

        screen.model.undoDismissal()
        try await waitUntil { (try? await base.dismissedCleanupItems().isEmpty) == true && screen.model.savingIds.isEmpty }
        #expect(screen.model.dismissal == nil)
        for id in saved { #expect(screen.model.items(.screenshot).contains { $0.id == id }) }
    }

    @Test("다시 추천 안 함 알림의 시간이 다 됐을 때, 그사이 뜬 새 알림은 닫지 않아야 한다")
    func expiringOldDismissalKeepsNewer() async throws {
        let screen = await open(MockPhotoRepository(library: library))
        let ids = Array(screen.model.items(.screenshot).prefix(2)).map(\.id)
        await screen.model.setDismissed(true, [ids[0]])
        let first = try #require(screen.model.dismissal)
        await screen.model.setDismissed(true, [ids[1]])
        let second = try #require(screen.model.dismissal)

        screen.model.expireDismissal(first)
        #expect(screen.model.dismissal == second)
        screen.model.expireDismissal(second)
        #expect(screen.model.dismissal == nil)
    }
}

extension CleanupSelection {
    static func picking(_ cells: [Photo.ID], of item: CleanupItem) -> CleanupSelection {
        var selection = CleanupSelection()
        for cell in cells { selection.toggle(cell, of: item) }
        return selection
    }
}
