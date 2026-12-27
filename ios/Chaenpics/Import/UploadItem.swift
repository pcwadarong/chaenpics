import Foundation

/// 업로드 큐의 사진 한 장. 사진 앱의 id로 구분하고, 단계가 바뀔 때마다 디스크에 남는다.
///
/// ```
/// waiting ─읽기, 썸네일→ prepared ─POST /uploads, PUT, POST /photos→ recorded
///    │                      │
///    ├→ skipped             └→ failed(되돌릴 단계를 들고) ─retryFailed→ prepared 또는 waiting
///    └→ notUploadable (다시 시도하지 않는다)
/// ```
struct UploadItem: Identifiable, Hashable, Sendable, Codable {
    var id: LibraryAsset.ID { asset.id }
    let asset: LibraryAsset
    var state: State
    /// 서버가 R2의 파일과 다르다고 답한 횟수(`fileChanged`). 다시 꺼내도 계속 다르면 그만 시도한다.
    var mismatches = 0
    /// RAW와 함께 찍은 사진의 묶음 번호. 처음 꺼낼 때 한 번 만들고, 다시 꺼내도 바꾸지 않는다.
    /// 서버는 이미 기록한 사진의 번호를 바꾸지 않아서, JPEG만 기록된 뒤 새 번호로 RAW를 보내면 둘이 묶이지 않는다.
    var bundleId: String?
    /// 필름 스캔으로 가져온 사진의 롤 정보. 넣을 때 정하고 꺼낼 때 `NewPhoto`에 옮긴다. 일반 사진은 nil이다.
    let film: FilmScanInfo?

    init(asset: LibraryAsset, state: State, mismatches: Int = 0, bundleId: String? = nil, film: FilmScanInfo? = nil) {
        self.asset = asset
        self.state = state
        self.mismatches = mismatches
        self.bundleId = bundleId
        self.film = film
    }

    private enum CodingKeys: String, CodingKey { case asset, state, mismatches, bundleId, film }

    /// 저장 파일 1판에는 `mismatches`가, 2판에는 `bundleId`가 없다. `film`은 판을 올리지 않고 더해서 없을 수 있다.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        asset = try container.decode(LibraryAsset.self, forKey: .asset)
        state = try container.decode(State.self, forKey: .state)
        mismatches = try container.decodeIfPresent(Int.self, forKey: .mismatches) ?? 0
        bundleId = try container.decodeIfPresent(String.self, forKey: .bundleId)
        film = try container.decodeIfPresent(FilmScanInfo.self, forKey: .film)
    }

    enum State: Hashable, Sendable, Codable {
        /// 아직 사진 앱에서 꺼내지 않았다.
        case waiting
        /// 원본과 썸네일을 큐 폴더에 꺼내 두었다. 아직 서버에 기록하지 않았다.
        case prepared(PreparedUpload)
        /// `POST /photos`까지 성공했다. "올림 확인"은 이 상태뿐이다.
        case recorded(RecordedUpload)
        /// 서버에 이미 있다고 보고 꺼내지도 올리지도 않았다. 올림 확인이 아니다.
        case skipped(SkippedUpload)
        /// 다시 시도하면 될 수 있는 실패. `prepared`가 있으면 꺼낸 파일부터 이어서 올린다.
        case failed(UploadFailure, prepared: PreparedUpload?)
        /// 이 사진은 지금 규칙으로 올릴 수 없다. 큐는 다음 사진으로 넘어간다.
        case notUploadable(NotUploadable)
    }

    /// 아직 할 일이 남아 `run`이 이어서 처리한다. 실패한 것은 `retryFailed`를 거쳐야 다시 들어온다.
    var isPending: Bool {
        switch state {
        case .waiting, .prepared: true
        case .recorded, .skipped, .failed, .notUploadable: false
        }
    }

    /// 큐가 그만 시도했지만 서버 쪽이 바뀌면 올라갈 수 있다. 사용자가 다시 시도할 수 있다.
    var canRetryStopped: Bool {
        switch state {
        case .notUploadable(.keepsMismatching), .notUploadable(.recordedWithoutLiveVideo), .notUploadable(.recordedOutsideBundle): true
        default: false
        }
    }
}

/// 큐 폴더에 꺼내 둔 파일과 `POST /photos`에 보낼 값. 경로는 큐 폴더 기준이다.
/// 앱을 다시 설치하거나 업데이트하면 앱 폴더의 절대 경로가 바뀐다.
struct PreparedUpload: Hashable, Sendable, Codable {
    /// `files/` 아래 이 사진의 폴더 이름.
    let folder: String
    /// 폴더 안의 파일 이름.
    let original: String
    let thumbSmall: String
    let thumbLarge: String
    let photo: NewPhoto
    /// 꺼냈지만 올리지 않는 파일. 서버에 그 파일의 자리가 없다. RAW 짝을 알아보지 못한 사진의 짝 파일 등.
    let leftOut: [LibraryResource.Role]
    /// 라이브 포토의 짧은 영상 파일 이름. 원본, 썸네일 둘과 함께 네 번째로 올린다.
    var liveVideo: String? = nil
    /// RAW와 함께 찍은 사진의 RAW. JPEG(`photo`)를 기록한 뒤 사진 한 장으로 따로 올린다.
    var raw: PreparedRaw? = nil
}

/// 묶음의 RAW 쪽. 썸네일은 JPEG의 것을 같이 쓴다. 같은 장면을 카메라가 그린 것이고,
/// RAW를 푸는 방식은 카메라와 iOS 판마다 달라 못 푸는 RAW 때문에 사진 전체가 막히지 않게 한다.
struct PreparedRaw: Hashable, Sendable, Codable {
    /// 폴더 안의 파일 이름.
    let file: String
    let photo: NewPhoto
}

/// `POST /photos`의 본문 중 받은 편지함 id를 뺀 것. 받은 편지함은 보낼 때 서버에 묻는다.
struct NewPhoto: Hashable, Sendable, Codable {
    let sha256: String
    let md5: String
    let fileName: String
    let mime: String
    let bytes: Int
    let width: Int
    let height: Int
    let durationMs: Int?
    var kind: Photo.Kind
    let takenAtOriginal: Date
    let tzOffset: Int
    let lat: Double?
    let lng: Double?
    /// 사진 앱의 id. "새 사진으로 저장"이 만든 사진은 사진 앱에 없어 nil이고, 그래서 사진 앱에서 지우기 대상이 되지 않는다.
    let sourceAssetId: String?
    /// 라이브 포토의 영상. 서버는 `kind`가 `live`이면 이것이 꼭 있어야 기록한다(api/README "라이브 포토").
    var liveVideo: StoredFile? = nil
    /// RAW와 JPEG의 묶음 번호. 둘이 같은 값을 보낸다. 혼자인 사진은 nil이고 서버에 보내지 않는다.
    var bundleId: String? = nil
    /// 넣을 폴더. nil이면 받은 편지함이다.
    var folderId: Folder.ID? = nil
    /// 필름 스캔이면 `source`가 `filmScan`이고 아래 셋을 같이 보낸다. 파일 바이트는 그대로 두고 값만 기록한다(AGENTS 0-4).
    var source: Photo.Source? = nil
    var filmStock: String? = nil
    var rollNo: String? = nil
    var takenAtOverride: Date? = nil
    /// 아래는 "새 사진으로 저장"이 바탕 사진에서 옮겨 적는 값이다(docs/PHOTO_EDIT.md 5절). 사진 앱에서 꺼낸 사진은 모두 nil이다.
    var locationOverride: Coordinate? = nil
    var placeName: String? = nil
    var placeDetail: String? = nil
    var editedFromId: Photo.ID? = nil
    /// 이 저장 한 번의 UUID. 받은 사진의 값이 이것과 같을 때만 이 저장으로 만든 사진이다.
    var editSaveId: String? = nil

    /// 서버가 R2에 있는 파일과 견주는 값.
    struct StoredFile: Hashable, Sendable, Codable {
        let sha256: String
        let bytes: Int
        let md5: String
    }
}

struct RecordedUpload: Hashable, Sendable, Codable {
    let photoId: Photo.ID
    let sha256: String
    /// `POST /uploads`가 `exists`라 파일을 올리지 않았다. 건너뛴 중복으로 센다.
    let wasDuplicate: Bool
    /// 기록된 사진이 휴지통에 있다. 30일이 지나면 서버에서도 지워진다.
    let inTrash: Bool
    let leftOut: [LibraryResource.Role]
    /// RAW와 함께 찍은 사진의 RAW 쪽 사진. 같은 묶음 번호로 기록됐을 때만 여기 온다.
    var raw: RecordedRaw? = nil

    /// 사진 앱의 이 사진을 이루는 파일이 모두 서버에 있고, 휴지통에 있지도 않다.
    var isFullyBackedUp: Bool { !inTrash && raw?.inTrash != true && leftOut.isEmpty }
}

struct RecordedRaw: Hashable, Sendable, Codable {
    let photoId: Photo.ID
    let sha256: String
    let inTrash: Bool
}

enum SkippedUpload: Hashable, Sendable, Codable {
    /// 같은 사진 앱 id의 사진이 서버에 있다.
    case alreadyImported
    /// 원본 바이트가 서버의 사진과 같다. `unreadCompanions`(라이브 포토의 영상 등)는 서버에 있는지 모른다.
    case duplicate(sha256: String, unreadCompanions: [LibraryResource.Role])
}

enum UploadFailure: Hashable, Sendable, Codable {
    /// 사진 앱에서 원본을 꺼내지 못했다. iCloud에서 받지 못한 경우가 많다.
    case libraryUnreadable
    /// 썸네일을 쓰지 못했다. 저장 공간이 모자랄 때다.
    case thumbnailNotWritten
    /// 서버나 R2에 닿지 못했다. 저장됐는지 모르지만 다시 보내도 같은 키라 겹치지 않는다.
    case unreachable
    /// R2가 받은 바이트의 해시가 키와 달라 거절했거나(400), 서버가 R2의 원본과 폰의 md5가 다르다고 했다.
    /// 꺼내 둔 파일이 바뀐 것이라, 다시 시도할 때는 사진 앱에서 다시 꺼낸다.
    case fileChanged
    /// 휴지통에서 지우는 중인 같은 사진이 있다. 끝난 뒤 다시 시도한다.
    case purging
    /// 그 밖의 거절. 상태와 서버의 코드만 남긴다. 서명된 주소는 담지 않는다.
    case rejected(status: Int, code: String)
}

enum NotUploadable: Hashable, Sendable, Codable {
    /// 원본이 둘 이상이라 어느 쪽 해시가 사진의 해시인지 정할 수 없다.
    case multipleOriginals
    /// 역할과 원래 이름이 같은 파일이 둘 이상이라 어느 쪽을 꺼냈는지 알 수 없다.
    case sameNamedResources
    /// 고친 버전만 있고 원본이 없다.
    case missingOriginal
    /// 사진 앱에서 지워졌거나 제한된 접근에서 빠졌다.
    case assetGone
    /// 사진이나 동영상의 화면을 열지 못해 썸네일을 만들 수 없다.
    case undecodable
    /// 같은 사진이 영상 없이 이미 기록돼 있어 영상을 붙일 수 없다(409 `live_video_not_recorded`).
    case recordedWithoutLiveVideo
    /// 같은 사진이 이미 있고 라이브를 꺼서 서버가 그 영상을 지웠다(409 `live_video_erased`). 다시 올려도 영상은 기록되지 않는다.
    /// 사진 앱의 라이브 포토는 지울 수 없는 채로 남는다.
    case liveVideoErased
    /// RAW나 JPEG가 다른 묶음 번호로(또는 묶음 없이) 이미 기록돼 있다. 서버는 기록된 사진의 번호를 바꾸지 않아
    /// 둘이 묶이지 않는다. `POST /photos`가 200이어도 올림 확인이 아니다.
    case recordedOutsideBundle
    /// 같은 묶음 번호에 다른 사진 앱 사진이 있다고 서버가 거절했다(409 `bundle_mismatch`). 같은 번호로는 계속 거절된다.
    case bundleMismatch
    /// 사진 앱에서 다시 꺼내 올려도 서버의 파일과 계속 다르다(`fileChanged`: 409 `original_mismatch`,
    /// 409 `live_video_mismatch`, R2 PUT 400). 같은 정지 사진에 다른 영상이 붙은 라이브 포토가 이미 기록돼 있으면
    /// 계속 생긴다. 사진 앱의 사진은 그대로 둔다.
    case keepsMismatching
}

/// 화면이 보여줄 수. 가져오기 화면이 쓴다.
struct UploadSummary: Equatable, Sendable {
    var total = 0
    /// 아직 올리지 않았고 다음 `run`에서 올린다.
    var pending = 0
    /// `POST /photos`까지 성공했다.
    var recorded = 0
    /// 서버에 이미 있어 파일을 올리지 않았다. 확인까지 마친 것과 확인 없이 건너뛴 것을 모두 센다.
    var duplicatesSkipped = 0
    var failed = 0
    var notUploadable = 0

    init(_ items: [UploadItem]) {
        total = items.count
        for item in items {
            switch item.state {
            case .waiting, .prepared: pending += 1
            case let .recorded(recorded):
                self.recorded += 1
                if recorded.wasDuplicate { duplicatesSkipped += 1 }
            case .skipped: duplicatesSkipped += 1
            case .failed: failed += 1
            case .notUploadable: notUploadable += 1
            }
        }
    }
}
