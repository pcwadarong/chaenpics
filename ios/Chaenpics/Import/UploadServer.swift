import Foundation

/// 업로드에 쓰는 서버 요청 넷(api/README "업로드"). 큐의 규칙은 가짜 서버로 시험하고, HTTP는 로컬 서버로 확인한다.
protocol UploadServer: Sendable {
    func inboxFolderId() async throws -> Folder.ID
    /// 라이브 포토는 영상의 해시를 `liveVideoSha256`로 더해 영상을 올릴 주소도 받는다.
    func requestUploads(sha256: String, fileName: String, liveVideoSha256: String?) async throws -> UploadsAnswer
    /// 서명된 요청을 받은 그대로 보낸다. 응답의 상태 코드를 돌려준다.
    func put(_ signed: SignedPut, file: URL) async throws -> Int
    func record(_ photo: NewPhoto, in folderId: Folder.ID) async throws -> RecordedPhoto
    /// "새 사진으로 저장"한 사진에 바탕 사진의 태그를 붙인다(`PATCH /photo-tags`). 이미 붙은 태그는 서버가 건너뛴다.
    /// 없어진 태그가 섞이면 `PhotoRepositoryError.tagNotFound`로 그 태그들을 알린다.
    func addTags(_ tagIds: [Tag.ID], to photoId: Photo.ID, changeId: PhotoChange.ID) async throws
}

/// `POST /uploads`의 답.
enum UploadsAnswer: Sendable, Equatable {
    /// 같은 해시의 사진이 기록돼 있다. R2의 원본까지 확인한 것은 아니라서 `POST /photos`로 확인한다.
    case exists
    /// 아직 없는 파일만 주소가 있다. nil은 이미 올라간 파일이다.
    /// 기록된 라이브 포토라도 영상이 R2에 없으면 영상만 주소가 온다.
    case upload(original: SignedPut?, thumbSmall: SignedPut?, thumbLarge: SignedPut?, liveVideo: SignedPut?)
}

/// 서명된 PUT. 헤더도 서명에 들어가서 하나라도 빼거나 바꾸면 R2가 403으로 거절한다.
/// 주소만 있으면 5분 동안 누구나 그 키에 올릴 수 있어서 디스크, 오류, 로그에 남기지 않는다.
struct SignedPut: Sendable, Equatable, Decodable {
    let method: String
    let url: URL
    let headers: [String: String]
}

/// `POST /photos`의 답 중 큐가 쓰는 것.
struct RecordedPhoto: Sendable, Equatable, Decodable {
    let id: Photo.ID
    let sha256: String
    let deletedAt: Date?
    /// 서버에 남은 묶음 번호. 이미 기록된 사진이면 보낸 번호가 아니라 처음 기록할 때의 번호다.
    var bundleId: String? = nil
    /// 그 사진을 처음 기록할 때 받은 "새 사진으로 저장"의 UUID. 이미 있던 사진이면 보낸 값이 아니라 그 사진의 값이다.
    var editSaveId: String? = nil
}

/// 로컬 서버(`api/`)와 R2. JSON은 `APIClient`로, R2로 가는 PUT은 로그인 헤더 없이 따로 보낸다.
struct HTTPUploadServer: UploadServer {
    let client: APIClient
    private let sendFile: @Sendable (SignedPut, URL) async throws -> Int

    /// 앱은 PUT을 백그라운드 세션으로 보내 앱이 멈추거나 꺼져도 이어지게 한다.
    init(client: APIClient, uploads: BackgroundUploads) {
        self.client = client
        sendFile = { try await uploads.put($0, file: $1) }
    }

    /// 일반 세션으로 보낸다. 백그라운드 세션은 테스트가 끼우는 가짜 응답(`URLProtocol`)을 거치지 않아 테스트가 쓴다.
    init(client: APIClient, configuration: URLSessionConfiguration = .ephemeral) {
        // 서명된 주소가 폰에 남지 않게 캐시를 끈다.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.client = client
        let session = URLSession(configuration: configuration)
        sendFile = { signed, file in
            do {
                let request = BackgroundUploads.request(signed, wifiOnly: false)
                let (_, response) = try await session.upload(for: request, fromFile: file)
                guard let status = (response as? HTTPURLResponse)?.statusCode else { throw APIError.invalidResponse(status: 0) }
                return status
            } catch let error as URLError {
                // `failingURL`에 서명된 주소가 있어서 코드만 넘긴다.
                if error.code == .cancelled { throw CancellationError() }
                throw APIError.unreachable(error.code)
            }
        }
    }

    func inboxFolderId() async throws -> Folder.ID {
        struct Inbox: Decodable { let id: Folder.ID }
        return try await client.send(.get, "/folders/inbox", as: Inbox.self).id
    }

    func requestUploads(sha256: String, fileName: String, liveVideoSha256: String?) async throws -> UploadsAnswer {
        // 영상이 없으면 키를 빼고 보낸다(저절로 만든 Encodable은 nil인 칸을 뺀다).
        struct Body: Encodable { let sha256: String; let fileName: String; let liveVideoSha256: String? }
        struct Uploads: Decodable {
            let original: SignedPut?, thumbSm: SignedPut?, thumbLg: SignedPut?, liveVideo: SignedPut?
        }
        struct Answer: Decodable { let status: String; let uploads: Uploads? }
        let body = Body(sha256: sha256, fileName: fileName, liveVideoSha256: liveVideoSha256)
        let answer = try await client.send(.post, "/uploads", body: body, as: Answer.self)
        switch (answer.status, answer.uploads) {
        case ("exists", _): return .exists
        case let ("upload", uploads?):
            return .upload(
                original: uploads.original, thumbSmall: uploads.thumbSm, thumbLarge: uploads.thumbLg, liveVideo: uploads.liveVideo
            )
        default: throw APIError.invalidResponse(status: 200)
        }
    }

    func put(_ signed: SignedPut, file: URL) async throws -> Int {
        try await sendFile(signed, file)
    }

    func record(_ photo: NewPhoto, in folderId: Folder.ID) async throws -> RecordedPhoto {
        let recorded: RecordedPhoto = try await client.send(.post, "/photos", body: PhotoRecordBody(photo: photo, folderId: folderId))
        OutsideWrites.add()
        return recorded
    }

    func addTags(_ tagIds: [Tag.ID], to photoId: Photo.ID, changeId: PhotoChange.ID) async throws {
        // 한 장이라 장 수 확인(`confirmed_count`)을 보내지 않는다. 받는 답은 쓰지 않고, 화면은 저장한 뒤 목록을 다시 받는다.
        struct Body: Encodable { let changeId: String; let photoIds: [Photo.ID]; let addTagIds: [Tag.ID] }
        struct Reply: Decodable {}
        _ = try await client.send(
            .patch, "/photo-tags", body: Body(changeId: changeId, photoIds: [photoId], addTagIds: tagIds), as: Reply.self
        )
        OutsideWrites.add()
    }
}

/// `POST /photos`의 본문. 서버는 값이 없는 칸도 null로 와야 받는다. 저절로 만든 `Encodable`은 nil인 칸을 빼서 직접 쓴다.
/// 키는 `APIClient.encoder`가 snake_case로 바꾼다.
struct PhotoRecordBody: Encodable {
    let photo: NewPhoto
    let folderId: Folder.ID

    private enum Key: String, CodingKey {
        case sha256, md5, fileName, folderId, mime, bytes, width, height, durationMs, kind, favorite, filmStock, rollNo
        case takenAtOriginal, takenAtOverride, tzOffset, lat, lng, locationOverride, placeName, source, sourceAssetId, exifJson
        case liveVideo, bundleId, placeDetail, editedFromId, editSaveId
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        let none: String? = nil
        try container.encode(photo.sha256, forKey: .sha256)
        try container.encode(photo.md5, forKey: .md5)
        try container.encode(photo.fileName, forKey: .fileName)
        try container.encode(folderId, forKey: .folderId)
        try container.encode(photo.mime, forKey: .mime)
        try container.encode(photo.bytes, forKey: .bytes)
        try container.encode(photo.width, forKey: .width)
        try container.encode(photo.height, forKey: .height)
        try container.encode(photo.durationMs, forKey: .durationMs)
        try container.encode(photo.kind, forKey: .kind)
        try container.encode(false, forKey: .favorite)
        try container.encode(photo.filmStock, forKey: .filmStock)
        try container.encode(photo.rollNo, forKey: .rollNo)
        try container.encode(photo.takenAtOriginal, forKey: .takenAtOriginal)
        try container.encode(photo.takenAtOverride, forKey: .takenAtOverride)
        try container.encode(photo.tzOffset, forKey: .tzOffset)
        try container.encode(photo.lat, forKey: .lat)
        try container.encode(photo.lng, forKey: .lng)
        try container.encode(photo.locationOverride, forKey: .locationOverride)
        try container.encode(photo.placeName, forKey: .placeName)
        try container.encode(photo.source ?? .photoLibrary, forKey: .source)
        try container.encode(photo.sourceAssetId, forKey: .sourceAssetId)
        // EXIF 원문은 아직 꺼내지 않는다. 원본 파일 안에 그대로 있다.
        try container.encode(none, forKey: .exifJson)
        // 서버는 라이브 포토가 아니면 이 키가 없어야 받는다(null도 거절).
        try container.encodeIfPresent(photo.liveVideo, forKey: .liveVideo)
        try container.encodeIfPresent(photo.bundleId, forKey: .bundleId)
        // 셋은 옛 서버가 모르는 칸이라 값이 있을 때만 보낸다. 사진 앱에서 올리는 사진은 지금과 같은 본문이다.
        try container.encodeIfPresent(photo.placeDetail, forKey: .placeDetail)
        try container.encodeIfPresent(photo.editedFromId, forKey: .editedFromId)
        try container.encodeIfPresent(photo.editSaveId, forKey: .editSaveId)
    }
}
