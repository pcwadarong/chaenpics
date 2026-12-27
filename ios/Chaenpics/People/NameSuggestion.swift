import Accelerate
import Foundation

/// 이름 없는 얼굴 묶음이 이미 이름 붙은 사람과 닮았으면 "엄마예요?"라고 물을 사람을 고른다.
///
/// 제안만 하고 이름은 붙이지 않는다(소유자 결정 2026-12-23). 틀리게 붙이면 묶음의 사진 여러 장에 틀린 이름이 붙는다.
/// "맞아요"를 눌러도 이름 붙이기와 같은 장 수 확인과 되돌리기를 거친다.
enum NameSuggester {
    /// 묶기(`FaceClusterer.maxDistance`)와 같은 기준이다. 제안은 사람이 한 번 더 보고 장 수까지 확인하니 더 조이지 않는다.
    /// 묶기보다 느슨하면 묶이지도 않을 만큼 다른 얼굴을 같은 사람이라고 묻게 되고, 기준값을 바꾸면 둘이 함께 바뀌어야 한다.
    static var maxDistance: Double { FaceClusterer.maxDistance }

    /// 가장 가까운 사람과 그다음 사람의 거리가 이만큼도 차이 나지 않으면 묻지 않는다(임시 값).
    /// 이 모델은 같은 사람이 대개 유사도 0.5를 넘고 다른 사람은 0.3 아래라, 제대로 닮았으면 차이가 0.2를 넘는다.
    /// 둘 다 기준 안이면서 0.1도 차이 나지 않으면 가족처럼 서로 닮은 사람이라 어느 쪽인지 믿기 어렵다. 실험실은 아직 이 값을 재지 않았다.
    static let minGap = 0.1

    /// 이름 없는 얼굴마다, 그 얼굴과 `maxDistance + minGap` 안에 있는 사람과 그 사람의 가장 가까운 얼굴까지의 거리.
    ///
    /// 벡터가 없거나 비었거나 길이가 0인 얼굴은 비교하지 않는다. 길이가 다른 벡터(다른 모델)끼리도 비교하지 않는다.
    /// 시간은 이름 없는 얼굴 수 × 이름 붙은 얼굴 수라, 메인 액터 밖에서 한 번만 부른다(`People`을 만들 때).
    static func nearby(unknown: [Face], named: [Face]) -> [Face.ID: [Tag.ID: Double]] {
        let limit = maxDistance + minGap
        let namedUnits = named.compactMap { face -> (tagId: Tag.ID, unit: [Double])? in
            guard let tagId = face.tagId, let unit = face.embedding.flatMap(FaceClusterer.unitVector) else { return nil }
            return (tagId, unit)
        }
        let namedByLength = Dictionary(grouping: namedUnits) { $0.unit.count }
        let unknownUnits = unknown.compactMap { face -> (id: Face.ID, unit: [Double])? in
            face.tagId == nil ? face.embedding.flatMap(FaceClusterer.unitVector).map { (face.id, $0) } : nil
        }

        var result: [Face.ID: [Tag.ID: Double]] = [:]
        for (length, faces) in Dictionary(grouping: unknownUnits, by: { $0.unit.count }) {
            guard let people = namedByLength[length] else { continue }
            let products = dotProducts(faces.map(\.unit), people.map(\.unit))
            // 32비트로 걸러 낸 것만 64비트로 다시 잰다. 끝자리가 달라 기준값에서 갈리지 않게 여유를 둔다.
            let minDot = Float(1 - limit) - 1e-4
            for (row, face) in faces.enumerated() {
                var distances: [Tag.ID: Double] = [:]
                for (column, person) in people.enumerated() where products[row * people.count + column] >= minDot {
                    let distance = 1 - zip(face.unit, person.unit).reduce(0) { $0 + $1.0 * $1.1 }
                    if distance <= limit { distances[person.tagId] = min(distances[person.tagId] ?? distance, distance) }
                }
                if !distances.isEmpty { result[face.id] = distances }
            }
        }
        return result
    }

    /// 묶음에 물을 사람. 없으면 nil이다.
    ///
    /// 묶음과 한 사람의 거리는, 묶음의 얼굴마다 그 사람의 가장 가까운 얼굴까지 잰 거리 중 가장 먼 것이다.
    /// 묶음의 모든 얼굴이 그 사람의 어느 사진과 닮아야 묻는다. 한 얼굴만 닮은 묶음에 이름을 붙이면 나머지 사진에 틀린 이름이 붙는다.
    /// 그 사람의 얼굴 전체와 비교하지 않는 것은, 한 사람도 나이와 각도에 따라 얼굴이 많이 달라서다.
    ///
    /// - `rejected`: "아니에요"를 누른 얼굴과 사람. 묶음의 얼굴 하나라도 그 사람을 아니라고 했으면 그 사람은 묻지 않는다.
    ///   그래도 그 사람이 가까우면 다음 사람과 거리를 견줄 때는 센다. 아니라고 한 사람과 비슷하게 닮은 사람도 믿기 어려워서다.
    /// - `canSuggest`: 물을 수 있는 사람(지금 있고 숨기지 않은 사람). 물을 수 없는 사람도 있으면 견줄 때는 센다.
    static func suggestion(
        for faceIds: Set<Face.ID>, nearby: [Face.ID: [Tag.ID: Double]], rejected: [Face.ID: Set<Tag.ID>],
        exists: (Tag.ID) -> Bool, canSuggest: (Tag.ID) -> Bool
    ) -> Tag.ID? {
        guard !faceIds.isEmpty else { return nil }
        // 묶음의 얼굴 중 하나라도 잰 값이 없으면(벡터가 비었거나 처음에 없던 얼굴) 그 사람과의 거리는 알 수 없다.
        let lists = faceIds.map { nearby[$0] ?? [:] }
        let tagIds = lists.dropFirst().reduce(Set(lists[0].keys)) { $0.intersection($1.keys) }
        let distances = tagIds.filter(exists)
            .map { tagId in (tagId: tagId, distance: lists.map { $0[tagId]! }.max()!) }
            .sorted { ($0.distance, $0.tagId) < ($1.distance, $1.tagId) }
        let wasRejected = { (tagId: Tag.ID) in faceIds.contains { rejected[$0]?.contains(tagId) == true } }
        guard let best = distances.first(where: { !wasRejected($0.tagId) && canSuggest($0.tagId) }),
              best.distance <= maxDistance else { return nil }
        let isClear = distances.allSatisfy { $0.tagId == best.tagId || $0.distance - best.distance >= minGap }
        return isClear ? best.tagId : nil
    }

    /// 행 하나가 `rows`의 한 벡터, 열 하나가 `columns`의 한 벡터인 내적 표(행 우선).
    /// 행렬 곱(vDSP)으로 구한다. 얼굴 1만 개 × 이름 붙은 얼굴 1만 개여도 수 초 안이다.
    private static func dotProducts(_ rows: [[Double]], _ columns: [[Double]]) -> [Float] {
        guard let dimension = rows.first?.count, dimension > 0, !columns.isEmpty else { return [] }
        let left = rows.flatMap { $0.map(Float.init) }
        let right = columns.flatMap { $0.map(Float.init) }
        var transposed = [Float](repeating: 0, count: right.count)
        vDSP_mtrans(right, 1, &transposed, 1, vDSP_Length(dimension), vDSP_Length(columns.count))
        var products = [Float](repeating: 0, count: rows.count * columns.count)
        vDSP_mmul(
            left, 1, transposed, 1, &products, 1,
            vDSP_Length(rows.count), vDSP_Length(columns.count), vDSP_Length(dimension)
        )
        return products
    }
}

/// "아니에요"를 누른 얼굴과 사람. 이 폰에만 둔다.
///
/// 서버의 `dismissed_suggestions`에 두려면 새 kind와 서버 변경이 필요한데, 잃어도 같은 사람을 한 번 더 물을 뿐이라 그만한 값이 아니다.
/// 묶음은 저장하지 않아 id가 없어서(`UnknownFace`) 묶음의 얼굴마다 적는다. 다시 묶여 얼굴이 섞여도 그 얼굴이 든 묶음에는 다시 묻지 않는다.
struct NameSuggestionRejections: Sendable {
    /// nil이면 앱의 기본 설정 저장소다. `UserDefaults`는 `Sendable`이 아니라 이름만 들고 쓸 때 연다.
    let suiteName: String?
    static let key = "people.nameSuggestion.rejected"
    static let standard = NameSuggestionRejections(suiteName: nil)

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    var all: [Face.ID: Set<Tag.ID>] {
        (defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]).mapValues(Set.init)
    }

    /// 새로 적은 얼굴을 준다. 이미 그 사람을 아니라고 했던 얼굴은 빠진다.
    @discardableResult
    func insert(_ tagId: Tag.ID, for faceIds: Set<Face.ID>) -> Set<Face.ID> {
        var all = all
        let added = faceIds.filter { all[$0, default: []].insert(tagId).inserted }
        save(all)
        return added
    }

    func remove(_ tagId: Tag.ID, for faceIds: Set<Face.ID>) {
        var all = all
        for faceId in faceIds {
            all[faceId]?.remove(tagId)
            if all[faceId]?.isEmpty == true { all[faceId] = nil }
        }
        save(all)
    }

    /// 없어진 얼굴의 기록을 지운다. 이름을 붙인 얼굴은 되돌리면 다시 이름 없는 얼굴이 되니 남긴다.
    func keep(only faceIds: Set<Face.ID>) {
        let all = all
        let kept = all.filter { faceIds.contains($0.key) }
        if kept.count != all.count { save(kept) }
    }

    private func save(_ all: [Face.ID: Set<Tag.ID>]) {
        defaults.set(all.mapValues { $0.sorted() }, forKey: Self.key)
    }
}

extension String {
    /// "엄마예요?", "지민이에요?". 한글로 끝나지 않으면 받침을 알 수 없어 "Alex인가요?"로 묻는다.
    var suggestionQuestion: String {
        guard let code = unicodeScalars.last?.value, (0xAC00...0xD7A3).contains(code) else { return self + "인가요?" }
        return self + ((code - 0xAC00) % 28 == 0 ? "예요?" : "이에요?")
    }
}
