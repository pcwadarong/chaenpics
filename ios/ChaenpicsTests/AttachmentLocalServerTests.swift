import Foundation
import Testing
@testable import Chaenpics

private struct LocalBearer: Login {
    func authorize(_ request: inout URLRequest) async throws {
        request.setValue("Bearer local", forHTTPHeaderField: "Authorization")
    }
}

/// 로컬 서버(`api/`의 `npm run dev`)에 태그, 메모, 링크, 정리 화면의 요청을 실제로 보낸다. 주소를 줄 때만 돈다.
/// `TEST_RUNNER_CHAENPICS_LOCAL_API=http://localhost:8787 xcodebuild ... test`
/// 서버의 본문 검사(zod `strictObject`)를 지나는지 본다. 바꾼 것은 되돌려서 다시 돌려도 시드가 그대로다.
/// 시드의 임시 태그(`tag-calm`)를 남기기로 바꾼 것만 남는다. 다시 돌려도 이미 고정이라 결과가 같다.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["CHAENPICS_LOCAL_API"] != nil))
struct AttachmentLocalServerTests {
    private let directory = URL.temporaryDirectory.appending(path: "attachment-local-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func repository() throws -> HTTPPhotoRepository {
        let base = try #require(URL(string: ProcessInfo.processInfo.environment["CHAENPICS_LOCAL_API"] ?? ""))
        return HTTPPhotoRepository(
            client: APIClient(baseURL: base, login: LocalBearer()), files: PhotoFileCache(directory: directory.appending(path: "files")),
            cache: nil, pending: PendingChangeStore(directory: directory.appending(path: "pending")), retryDelays: [.zero]
        )
    }

    @Test("태그를 만들어 붙이고 되돌리고, 메모와 링크를 더하고 고치고 지우고, 다시 추천 안 함을 켜고 끄면 서버가 모두 받아야 한다")
    func tagsMemosLinksAndDismissals() async throws {
        let repository = try repository()
        let name = "e2e-\(UUID().uuidString.prefix(8))"
        let tag = try await repository.createTag(name: name, kind: .mood)
        #expect(tag.name == name && tag.status == .temporary && tag.createdAt != nil)
        await #expect(throws: PhotoRepositoryError.tagNameTaken(tag)) {
            try await repository.createTag(name: name, kind: .topic)
        }

        let tagged = try await repository.editTags([tag.id: true], of: ["photo-02", "photo-03"], confirmedCount: 2, changeId: PhotoChange.newId())
        #expect(tagged.changedCount == 2 && tagged.photoTags.filter { $0.tagId == tag.id }.count == 2)
        let untagged = try await repository.undoChange(id: try #require(tagged.id), confirmedCount: 2)
        #expect(untagged.photoTags?.contains { $0.tagId == tag.id } == false)

        let added = try await repository.editMemo(.add(.photo("photo-02"), "로컬 서버 메모"), changeId: PhotoChange.newId())
        let memo = try #require(added.items.first { $0.body == "로컬 서버 메모" })
        let updated = try await repository.editMemo(.update(memo.id, "고친 메모"), changeId: PhotoChange.newId())
        #expect(updated.items.contains { $0.id == memo.id && $0.body == "고친 메모" })
        let removed = try await repository.editMemo(.remove(memo.id), changeId: PhotoChange.newId())
        #expect(!removed.items.contains { $0.id == memo.id })
        let day = try await repository.editMemo(.add(.day("2026-12-01"), "하루 메모"), changeId: PhotoChange.newId())
        let dayMemo = try #require(day.items.first { $0.body == "하루 메모" })
        #expect(dayMemo.owner == .day("2026-12-01"))
        _ = try await repository.editMemo(.remove(dayMemo.id), changeId: PhotoChange.newId())

        let linked = try await repository.editLink(
            .add(.photo("photo-02"), LinkContent(address: "https://example.com/한 글", label: nil, app: nil)), changeId: PhotoChange.newId()
        )
        let link = try #require(linked.items.first)
        // 서버가 한글과 공백을 %로 바꿔 저장한다.
        #expect(link.url.absoluteString == "https://example.com/%ED%95%9C%20%EA%B8%80" && link.label == nil)
        let relabeled = try await repository.editLink(
            .update(link.id, LinkContent(address: link.url.absoluteString, label: "메뉴", app: nil)), changeId: PhotoChange.newId()
        )
        #expect(relabeled.items.first { $0.id == link.id }?.label == "메뉴")
        _ = try await repository.editLink(.remove(link.id), changeId: PhotoChange.newId())

        let item = DismissedCleanupItem.ID(kind: .screenshot, targetId: "photo-03")
        try await repository.setDismissed(true, item)
        #expect(try await repository.dismissedCleanupItems().contains { $0.id == item })
        try await repository.setDismissed(false, item)
        let after = try await repository.dismissedCleanupItems()
        #expect(!after.contains { $0.id == item })
        await #expect(throws: PhotoRepositoryError.invalidRequest) {
            try await repository.setDismissed(true, .init(kind: .similarGroup, targetId: "group-none"))
        }
    }

    @Test("임시 태그를 남기고, 지운 뒤 되돌리고, 확인한 뒤 붙은 사진이 달라졌으면 지우지 않아야 한다")
    func temporaryTags() async throws {
        let repository = try repository()
        #expect(try await repository.keepTags(["tag-calm"]).first?.status == .fixed)

        let wave = try #require(try await repository.tags().first { $0.id == "tag-wave" })
        let photoIds = Set(try await repository.photoTags().filter { $0.tagId == "tag-wave" }.map(\.photoId))
        await #expect(throws: PhotoRepositoryError.tagsChanged(["tag-wave"])) {
            try await repository.deleteTags([TagUse(tag: wave, photoIds: photoIds.subtracting([photoIds.first!]))], changeId: PhotoChange.newId())
        }
        let deletion = try await repository.deleteTags([TagUse(tag: wave, photoIds: photoIds)], changeId: PhotoChange.newId())
        let left = try await repository.tags()
        #expect(deletion.photoIds == photoIds && !left.contains { $0.id == "tag-wave" })
        _ = try await repository.undoChange(id: deletion.id, confirmedCount: photoIds.count)
        #expect(try await repository.tags().contains { $0.id == "tag-wave" })
    }

    @Test("묶음에서 지울 때 남길 사진을 함께 보내고, 묶음 밖 사진이 섞이면 서버가 하나도 버리지 않아야 한다")
    func groupTrashKeepsOne() async throws {
        let repository = try repository()
        await #expect(throws: PhotoRepositoryError.notInGroup(["photo-02"])) {
            try await repository.trashPhotos(["photo-02", "photo-47"], keeping: [.init(groupId: "group-1", keptPhotoId: "photo-46", photoIds: ["photo-02", "photo-47"])], confirmedCount: 2, changeId: PhotoChange.newId())
        }
        #expect(try await repository.photo(id: "photo-47").deletedAt == nil)
        let trashed = try await repository.trashPhotos(["photo-47"], keeping: [.init(groupId: "group-1", keptPhotoId: "photo-46", photoIds: ["photo-47"])], confirmedCount: nil, changeId: PhotoChange.newId())
        #expect(trashed.changedCount == 1)
        _ = try await repository.undoChange(id: try #require(trashed.id), confirmedCount: nil)
        #expect(try await repository.photo(id: "photo-47").deletedAt == nil)
    }
}
