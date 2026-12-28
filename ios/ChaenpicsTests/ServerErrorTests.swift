import Foundation
import Testing
@testable import Chaenpics

struct ServerErrorTests {
    private static func mapped(_ status: Int, _ json: String) -> any Error {
        ServerError.decode(status: status, data: Data(json.utf8))
    }

    /// api/README에 적힌 오류 본문이 화면이 이미 다루는 오류로 옮겨지는지.
    @Test(arguments: [
        (404, #"{"error":"photo_not_found","photo_ids":["photo-01","photo-02"]}"#, PhotoRepositoryError.photoNotFound("photo-01")),
        (404, #"{"error":"folder_not_found","folder_ids":["folder-x"]}"#, .folderNotFound("folder-x")),
        (404, #"{"error":"tag_not_found","tag_ids":["tag-a","tag-b"]}"#, .tagNotFound(["tag-a", "tag-b"])),
        (409, #"{"error":"tags_changed","tag_ids":["tag-wave"]}"#, .tagsChanged(["tag-wave"])),
        (409, #"{"error":"not_cleanup_target","tag_ids":["tag-calm"]}"#, .tagsChanged(["tag-calm"])),
        (404, #"{"error":"similar_group_not_found","group_ids":["group-1"]}"#, .invalidRequest),
        (404, #"{"error":"memo_not_found","memo_id":"memo-1"}"#, .memoNotFound("memo-1")),
        (404, #"{"error":"link_not_found","link_id":"link-1"}"#, .linkNotFound("link-1")),
        (404, #"{"error":"change_not_found","change_id":"c-1"}"#, .changeNotFound("c-1")),
        (409, #"{"error":"change_id_reused","change_id":"c-1"}"#, .changeIdReused),
        (409, #"{"error":"changed_later","photo_ids":["photo-03"]}"#, .changedLater(["photo-03"])),
        (409, #"{"error":"changed_later","photo_ids":[],"day":"2026-10-02"}"#, .changedLater([])),
        (409, #"{"error":"faces_changed"}"#, .facesChanged),
        (503, #"{"error":"environment_unverified"}"#, .environmentUnverified),
        (500, #"{"error":"environment_unverified"}"#, .environmentUnverified),
        (409, #"{"error":"photo_purging","photo_ids":["photo-04"]}"#, .photoPurging(["photo-04"])),
        (409, #"{"error":"confirmation_required","target_count":12}"#, .confirmationRequired(targetCount: 12)),
        (409, #"{"error":"already_undone"}"#, .alreadyUndone),
        (409, #"{"error":"not_in_trash","photo_ids":["photo-05"]}"#, .notInTrash(["photo-05"])),
        (409, #"{"error":"trashed_again","photo_ids":["photo-06"]}"#, .trashedAgain(["photo-06"])),
        (409, #"{"error":"kept_photo_trashed","photo_ids":["photo-01"]}"#, .keptPhotoTrashed(["photo-01"])),
        (409, #"{"error":"not_in_group","photo_ids":["photo-05","photo-06"]}"#, .notInGroup(["photo-05", "photo-06"])),
        (409, #"{"error":"folder_name_taken"}"#, .folderNameTaken),
        (409, #"{"error":"trash_folder_not_empty","photo_count":3}"#, .trashFolderNotEmpty(photoCount: 3)),
        (400, #"{"error":"folder_name_empty"}"#, .folderNameEmpty),
        (400, #"{"error":"tag_name_empty"}"#, .tagNameEmpty),
        (400, #"{"error":"tag_name_too_long","max_length":100}"#, .tagNameTooLong),
        (400, #"{"error":"memo_empty"}"#, .memoEmpty),
        (400, #"{"error":"memo_too_long","max_length":20000}"#, .memoTooLong),
        (400, #"{"error":"link_url_invalid"}"#, .linkURLInvalid),
        (400, #"{"error":"invalid_body","issues":[]}"#, .invalidRequest),
    ])
    func mapsToRepositoryError(status: Int, json: String, expected: PhotoRepositoryError) {
        #expect(Self.mapped(status, json) as? PhotoRepositoryError == expected)
    }

    @Test func tagNameTakenCarriesTheExistingTag() {
        let json = #"{"error":"tag_name_taken","tag":{"id":"tag-sea","kind":"topic","name":"바다","status":"fixed"}}"#
        let tag = Tag(id: "tag-sea", kind: .topic, name: "바다", status: .fixed)
        #expect(Self.mapped(409, json) as? PhotoRepositoryError == .tagNameTaken(tag))
    }

    /// 화면이 받을 자리가 없는 코드는 상태와 코드만 넘긴다. 다른 오류로 바꿔 끼우면 화면이 틀린 안내를 한다.
    @Test(arguments: [
        (409, #"{"error":"memo_erased","photo_ids":[],"day":"2026-10-02"}"#, "memo_erased"),
        (409, #"{"error":"list_changed"}"#, "list_changed"),
        (400, #"{"error":"folder_name_too_long","max_length":100}"#, "folder_name_too_long"),
        (403, #"{"error":"local_only"}"#, "local_only"),
        (500, #"{"error":"internal"}"#, "internal"),
    ])
    func keepsUnknownCodes(status: Int, json: String, code: String) {
        #expect(Self.mapped(status, json) as? APIError == .server(status: status, code: code))
    }

    /// 함께 와야 할 값이 빠지면 빈 id로 지어내지 않는다.
    @Test(arguments: [
        #"{"error":"photo_not_found"}"#,
        #"{"error":"confirmation_required"}"#,
        #"{"error":"tag_name_taken"}"#,
        #"{"error":"photo_purging"}"#,
    ])
    func missingDetailIsNotGuessed(json: String) throws {
        let error = try #require(Self.mapped(409, json) as? APIError)
        guard case .server(409, _) = error else { Issue.record("\(error)"); return }
    }

    @Test func notJSON() {
        #expect(Self.mapped(502, "<html>Bad Gateway</html>") as? APIError == .invalidResponse(status: 502))
    }
}
