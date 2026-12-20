import Foundation

/// 시간을 한꺼번에 밀 사진. 확인한 순간의 값이라, 저장하기 직전의 값과 맞춰 보는 데도 쓴다.
struct TimeShiftTarget: Hashable, Sendable {
    /// 몇 시에서 몇 시로 바뀌는지 보여줄 사진. `photos`에 들어 있다.
    let photo: Photo
    let photos: [Photo]
    /// 롤 전체일 때만 있다.
    let rollNo: String?

    init(photo: Photo, photos: [Photo]) {
        self.init(photo: photo, photos: photos, rollNo: nil)
    }

    init(photo: Photo, roll: FilmRoll) {
        self.init(photo: photo, photos: roll.photos, rollNo: roll.rollNo)
    }

    private init(photo: Photo, photos: [Photo], rollNo: String?) {
        self.photo = photo
        self.photos = photos
        self.rollNo = rollNo
    }

    var takenAtById: [Photo.ID: Date] {
        Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.takenAt) })
    }

    /// 방금 읽은 사진으로 다시 만든 대상. 휴지통으로 간 사진은 빠지고, 롤이면 새로 들어온 사진도 들어간다.
    func refreshed(from allPhotos: [Photo]) throws -> TimeShiftTarget {
        guard let photo = allPhotos.first(where: { $0.id == photo.id }) else {
            throw PhotoRepositoryError.photoNotFound(photo.id)
        }
        guard rollNo != nil else {
            let photoIds = Set(photos.map(\.id))
            return TimeShiftTarget(photo: photo, photos: allPhotos.filter { photoIds.contains($0.id) })
        }
        guard let roll = FilmRoll.grouped(allPhotos).first(where: { $0.photoIds.contains(photo.id) }) else {
            throw PhotoRepositoryError.photoNotFound(photo.id)
        }
        return TimeShiftTarget(photo: photo, roll: roll)
    }
}
