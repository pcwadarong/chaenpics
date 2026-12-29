import Foundation

/// 확실한 사진의 날짜를 가리고 추천이 얼마나 맞는지 센다. 진짜 사진으로 재려면 폰에서 이 함수를 불러야 한다.
/// 가린 사진은 짐작한 사진처럼 다뤄서 서로의 근거가 되지 않는다. 추천은 가린 사진의 날짜를 보지 않아서 답이 새지 않는다.
enum DateSuggestionAccuracy {
    struct Result: Equatable, Sendable {
        /// 날짜를 가린 사진 수.
        var tried = 0
        /// 추천이 하나라도 나온 사진 수.
        var suggested = 0
        /// 첫 추천이 진짜 날에서 `toleranceDays` 안인 사진 수.
        var firstRight = 0
        /// 셋 가운데 하나라도 맞은 사진 수.
        var anyRight = 0

        /// 추천했는데 셋 다 틀린 사진 수.
        var wrong: Int { suggested - anyRight }
    }

    static func measure(
        photos: [Photo], photoTags: [PhotoTag], faces: [Face], peopleTags: Set<Tag.ID>, vectors: [Photo.ID: Data],
        hiding hidden: Set<Photo.ID>, toleranceDays: Int = DateSuggester.periodGapDays
    ) throws -> Result {
        let index = DateEvidenceIndex(
            photos: photos, photoTags: photoTags, faces: faces, peopleTags: peopleTags, vectors: vectors, hiding: hidden
        )
        var result = Result()
        for photo in photos where hidden.contains(photo.id) {
            let suggestions = try DateSuggester.ranked(for: [photo], in: index)
            result.tried += 1
            guard let first = suggestions.first else { continue }
            let isRight = { (suggestion: DateSuggestion) in abs(suggestion.evidence.localDayNumber - photo.localDayNumber) <= toleranceDays }
            result.suggested += 1
            if isRight(first) { result.firstRight += 1 }
            if suggestions.contains(where: isRight) { result.anyRight += 1 }
        }
        return result
    }
}
