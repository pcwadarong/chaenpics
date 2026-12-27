import Foundation

/// 사진 한 장에서 바꿀 값. 정하지 않은 값은 그대로 둔다. 서버의 `set`과 같은 모양이다.
struct PhotoEdits: Hashable, Sendable {
    /// `nil`은 바꾸지 않는다는 뜻이라, 비우는 것을 따로 적는다.
    enum Override<Value: Hashable & Sendable>: Hashable, Sendable {
        case set(Value)
        /// 바꾼 값을 지워 파일에서 온 값으로 되돌린다.
        case clear
    }

    var folderId: Folder.ID?
    var favorite: Bool?
    var takenAtOverride: Override<Date>?
    var locationOverride: Override<Coordinate>?
    var placeDetail: Override<String>?
    var placeName: Override<String>?
    /// 편집(`edit_json`). 서버가 정규화한 글자다(docs/PHOTO_EDIT.md 1-3). 보낼 때는 `PhotoRepository.saveEdit`만 쓴다.
    /// 편집 화면을 열 때 본 값(`if_edit_json`)을 함께 보내야 해서 `editPhotos`로는 보내지 않는다.
    var editJson: Override<String>?
    /// 라이브를 끄고 켠 결과. 서버의 `set`에는 없어 `editPhotos`로 보내지 않고, 받은 응답을 화면에 맞출 때만 쓴다.
    var liveVideo: Photo.LiveVideo?
}

/// 바꾼 결과.
struct PhotoChange: Hashable, Sendable {
    typealias ID = String

    /// 한 번에 바꾼 사진 전부의 기록. 이 값으로 한꺼번에 되돌린다.
    /// 이미 그 값이라 아무것도 바꾸지 않았으면 서버가 기록을 남기지 않아 nil이다. 되돌릴 것이 없다.
    let id: ID?
    /// 바꾼 뒤의 사진.
    let photos: [Photo]
    /// 태그를 바꾼 것을 되돌렸을 때만 있다. `photos`에 붙어 있는 태그 전부다.
    var photoTags: [PhotoTag]?
    /// 메모를 바꾼 것을 되돌렸을 때만 있다. `photos`에 딸린 메모 전부이고, 날짜 메모였으면 `photos`는 비고 그날의 메모 전부다.
    /// `links`도 사진의 메모와 같다.
    var memos: [Memo]?
    var links: [PhotoLink]?
    /// 다시 보낸 요청이고, 처음 바꾼 뒤에 이미 되돌려졌다.
    var isUndone = false
}

/// 사진을 휴지통으로 보내거나 꺼내거나, 라이브를 끄고 켠 결과.
struct TrashChange: Hashable, Sendable {
    /// 되돌릴 때 쓴다. 모두 이미 휴지통에 있어서(이미 끈 라이브여서) 바뀐 것이 없으면 nil이다.
    let id: PhotoChange.ID?
    /// 이번에 휴지통으로 간(라이브를 끄고 켠) 장 수. 되돌릴 때는 고른 장 수가 아니라 이 수를 확인받는다.
    let changedCount: Int
    /// 고른 사진의 지금 값. 다시 보낸 요청이면 그 사이에 휴지통에서 나온 사진이 있을 수 있다.
    let photos: [Photo]
    var isUndone = false
}

extension Photo {
    mutating func apply(_ edits: PhotoEdits) {
        if let folderId = edits.folderId { self.folderId = folderId }
        if let favorite = edits.favorite { self.favorite = favorite }
        switch edits.takenAtOverride {
        case .set(let date): takenAtOverride = date
        case .clear: takenAtOverride = nil
        case nil: break
        }
        switch edits.locationOverride {
        case .set(let location): locationOverride = location
        case .clear: locationOverride = nil
        case nil: break
        }
        switch edits.placeDetail {
        case .set(let name): placeDetail = name
        case .clear: placeDetail = nil
        case nil: break
        }
        switch edits.placeName {
        case .set(let name): placeName = name
        case .clear: placeName = nil
        case nil: break
        }
        switch edits.editJson {
        case .set(let json): editJson = json
        case .clear: editJson = nil
        case nil: break
        }
        if let liveVideo = edits.liveVideo {
            kind = liveVideo.kind
            liveVideoKey = liveVideo.key
            liveVideoOffAt = liveVideo.offAt
        }
    }

    /// `edits`가 바꾸는 값들의 지금 값. 그대로 다시 적용하면 바꾸기 전으로 돌아간다.
    func currentValues(of edits: PhotoEdits) -> PhotoEdits {
        PhotoEdits(
            folderId: edits.folderId.map { _ in folderId },
            favorite: edits.favorite.map { _ in favorite },
            takenAtOverride: edits.takenAtOverride.map { _ in takenAtOverride.map { .set($0) } ?? .clear },
            locationOverride: edits.locationOverride.map { _ in locationOverride.map { .set($0) } ?? .clear },
            placeDetail: edits.placeDetail.map { _ in placeDetail.map { .set($0) } ?? .clear },
            placeName: edits.placeName.map { _ in placeName.map { .set($0) } ?? .clear },
            editJson: edits.editJson.map { _ in editJson.map { .set($0) } ?? .clear },
            liveVideo: edits.liveVideo.map { _ in liveVideo }
        )
    }
}
