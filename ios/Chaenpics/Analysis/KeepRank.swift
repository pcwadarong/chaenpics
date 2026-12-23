import Foundation

/// 비슷한 사진 묶음에서 남길 한 장을 고르는 순서(PLAN "중복 찾기"). 해상도가 큰 것, 촬영 정보가 있는 것, 흔들림이 적은 것 순이다.
/// 묶을 때 서버에 보낼 `keep`(`SimilarPhotoFinder`)과, 그 사진이 휴지통으로 갔을 때 정리 화면이 고르는 다음 사진(`CleanupContents`)이 같은 순서를 쓴다.
/// 추천만 한다. 사진을 휴지통으로 보내는 건 사용자가 정리 화면에서 고를 때뿐이다.
struct KeepRank: Comparable, Sendable {
    /// 가로 × 세로 픽셀.
    let area: Int
    let hasExif: Bool
    /// `SharpnessAnalyzer`의 점수. 아직 재지 않았으면 nil이다.
    let sharpness: Double?

    init(area: Int, hasExif: Bool, sharpness: Double?) {
        self.area = area
        self.hasExif = hasExif
        self.sharpness = sharpness
    }

    init(_ photo: Photo) {
        self.init(area: photo.width * photo.height, hasExif: photo.exifJson != nil, sharpness: photo.blurScore)
    }

    /// 남길 만한 쪽이 앞(작은 쪽)이다. 셋이 모두 같으면 같다고 답하니, 부르는 쪽이 사진 id로 순서를 정한다.
    /// 잰 사진이 재지 않은 사진보다 앞이다. 재지 않은 것끼리는 흔들림을 보지 않아 전과 같은 순서다.
    /// 점수가 없는 쪽을 "같다"로 두면 a = 미측정 = b인데 a < b인 경우가 생겨 정렬이 흔들린다. 그래서 따로 뒤로 보낸다.
    static func < (lhs: KeepRank, rhs: KeepRank) -> Bool {
        (-lhs.area, lhs.hasExif ? 0 : 1, lhs.sharpness == nil ? 1 : 0, -(lhs.sharpness ?? 0))
            < (-rhs.area, rhs.hasExif ? 0 : 1, rhs.sharpness == nil ? 1 : 0, -(rhs.sharpness ?? 0))
    }
}
