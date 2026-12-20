import Foundation

/// 같은 롤로 보는 사진. 날짜를 한꺼번에 바꾸는 대상이라, 다른 롤이 섞이느니 일부가 빠지는 쪽으로 묶는다.
/// 빠진 사진은 화면의 장 수로 알아채고 한 장씩 바꿀 수 있지만, 섞인 사진은 모르는 사이에 날짜가 바뀐다.
struct FilmRoll: Hashable, Sendable {
    /// 롤 번호를 다시 1부터 세면 번호와 필름 종류까지 같은 다른 롤이 생긴다. 한 롤은 한꺼번에 가져오므로,
    /// 가져온 시각이 이만큼 떨어져 있으면 다른 롤로 본다. 올리기가 중간에 멈췄다 이어진 정도는 같은 롤이다.
    private static let importGap: TimeInterval = 86_400

    let rollNo: String
    /// 가져온 순서.
    let photos: [Photo]

    var photoIds: Set<Photo.ID> { Set(photos.map(\.id)) }

    /// 폴더는 보지 않는다. 여행 중에 찍은 롤 하나가 1일차와 2일차 폴더로 나뉜다.
    static func grouped(_ photos: [Photo]) -> [FilmRoll] {
        struct Label: Hashable {
            let rollNo: String
            let filmStock: String?
        }
        var photosByLabel: [Label: [Photo]] = [:]
        for photo in photos where photo.deletedAt == nil {
            guard let rollNo = photo.rollNo, !rollNo.isEmpty else { continue }
            photosByLabel[Label(rollNo: rollNo, filmStock: photo.filmStock), default: []].append(photo)
        }
        return photosByLabel.flatMap { label, photos in
            var batches: [[Photo]] = []
            for photo in photos.sorted(by: { ($0.importedAt, $0.id) < ($1.importedAt, $1.id) }) {
                if let last = batches.last?.last, photo.importedAt.timeIntervalSince(last.importedAt) < importGap {
                    batches[batches.count - 1].append(photo)
                } else {
                    batches.append([photo])
                }
            }
            return batches.map { FilmRoll(rollNo: label.rollNo, photos: $0) }
        }
    }
}
