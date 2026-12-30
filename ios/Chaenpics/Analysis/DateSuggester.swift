import Accelerate
import Foundation

/// 사진의 찍은 날을 믿어도 되는지. 서버에는 "짐작"이라는 칸이 없어서 받아 둔 값으로 가린다.
enum DateCertainty: Sendable {
    /// 카메라가 적은 시각이다. 다른 사진의 시기를 짐작하는 근거가 된다.
    case certain
    /// 파일 이름이나 파일 수정 시각, 스캔한 시각 같은 짐작이다. 추천을 받는 사진이다.
    case guessed
    /// 소유자가 앱에서 고친 날짜다. 이미 정한 날이라 추천하지 않고, 근거로도 쓰지 않는다(고친 값이 맞는지 모른다).
    case edited
    /// 서버가 `taken_at_from_exif`를 주기 전이라 모른다. 짐작으로도 확실로도 보지 않는다.
    case unknown
}

extension Photo {
    var dateCertainty: DateCertainty {
        if takenAtOverride != nil { return .edited }
        // 필름 스캔의 시각은 스캔한 때일 수 있다. 폰 앱으로 올렸어도 마찬가지다.
        if kind == .filmScan || source == .filmScan { return .guessed }
        // 스크린샷과 화면 기록의 시각은 맞지만 무엇을 찍은 날인지와 상관없어 근거로 쓰지 않는다.
        if kind == .screenshot || kind == .screenRecording { return .unknown }
        if takenAtFromExif == true || (isFromPhoneLibrary && looksShotOnPhone) { return .certain }
        return takenAtFromExif == false ? .guessed : .unknown
    }

    /// 폰 앱이 사진 앱에서 올린 사진. 컴퓨터에서 올린 RAW 묶음은 `pc:`로 시작하는 id를 쓴다(docs/PLAN.md "출처").
    private var isFromPhoneLibrary: Bool {
        source == .photoLibrary && sourceAssetId.map { !$0.hasPrefix("pc:") } == true
    }

    /// 사진 앱의 시각이 찍은 때라고 볼 만한 표시. 메신저에서 받아 저장한 사진은 사진 앱의 시각이 저장한 때이고,
    /// 대개 위치가 지워진 JPEG이다. 받아 둔 목록에 있는 값만 본다(EXIF 원문은 목록에 없다).
    /// - 파일의 위치(`lat`, `lng`). 빌려 온 위치(`locationOverride`)는 보지 않는다.
    /// - HEIC, HEIF. 아이폰 카메라의 기본 형식이다.
    /// - 라이브 포토. 지금 껐어도 영상이 있었으면 그렇다.
    /// - RAW이거나 RAW와 함께 찍은 묶음.
    private var looksShotOnPhone: Bool {
        if lat != nil && lng != nil { return true }
        let mime = mime.lowercased()
        if mime == "image/heic" || mime == "image/heif" { return true }
        if kind == .live || liveVideoKey != nil || liveVideoOffAt != nil { return true }
        return isRaw || bundleId != nil
    }

    /// 찍은 곳 달력의 날 번호(1970-01-01부터). 기기의 시간대와 상관없다.
    var localDayNumber: Int { Int((localClock.timeIntervalSince1970 / 86_400).rounded(.down)) }
}

/// 추천 하나의 까닭. 화면에 보이는 순서다.
enum DateSuggestionReason: Int, Comparable, Hashable, Sendable, CaseIterable {
    case person, place, scene

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// "이때쯤인가요?"의 한 줄. 누르면 `evidence`의 날로 달력을 채운다.
struct DateSuggestion: Hashable, Sendable, Identifiable {
    /// 근거로 보여 줄 확실한 사진.
    let evidence: Photo
    let reasons: [DateSuggestionReason]
    /// 같은 시기의 근거를 모두 더한 값. 클수록 앞에 온다.
    let score: Double

    var id: Photo.ID { evidence.id }
}

/// 추천에 쓰는 값을 한 번 모아 둔 것. 정리 탭이 여러 장을 한 번에 볼 때도 이것 하나로 돌려 쓴다.
/// 사진 정보와 벡터는 폰에 받아 둔 것만 쓰고, 서버에 묻거나 분석을 새로 시작하지 않는다.
struct DateEvidenceIndex: Sendable {
    /// 근거가 될 수 있는 사진(`certain`).
    let certain: [Photo]
    /// 사진마다 나온 사람과 반려동물(사진의 태그와 이름 붙인 얼굴).
    let people: [Photo.ID: Set<Tag.ID>]
    /// `FeaturePrintAnalyzer`가 장부에 남긴 값 그대로. 아직 계산하지 않은 사진은 없다.
    let vectors: [Photo.ID: Data]
    /// 사람마다 확실한 사진이 있는 날의 수. 늘 같이 찍는 사람일수록 크다.
    let personDays: [Tag.ID: Int]
    /// 장소 칸마다 확실한 사진이 있는 날의 수. 자주 가는 곳일수록 크다.
    let placeDays: [PlaceCell: Int]
    private let certainByCell: [PlaceCell: [Int]]
    /// 사람마다 그 사람이 나온 확실한 사진의 순번. 사람으로 근거를 찾을 때 모든 사진을 돌지 않는다.
    private let certainByPerson: [Tag.ID: [Int]]
    /// 확실한 사진의 벡터를 이어 붙인 행렬. 닮은 장면의 후보를 행렬 곱 한 번으로 거른다(`sceneMatches`).
    private let scene: SceneMatrix?
    /// 행렬과 길이가 다른 벡터를 가진 확실한 사진의 순번. 하나씩 견준다.
    private let otherVectorPositions: [Int]

    private struct SceneMatrix: Sendable {
        /// 줄마다의 확실한 사진 순번.
        let positions: [Int]
        let dimension: Int
        /// 줄 수 × `dimension`. 줄마다 한 장의 벡터다.
        let values: [Float]
        /// 줄마다 벡터 길이의 제곱.
        let squaredNorms: [Float]
    }

    /// 위도와 경도를 `DateSuggester.placeCellDegrees`로 자른 칸.
    struct PlaceCell: Hashable, Sendable {
        let lat: Int
        let lng: Int

        init(_ coordinate: Coordinate) {
            lat = Int((coordinate.lat / DateSuggester.placeCellDegrees).rounded(.down))
            lng = Int((coordinate.lng / DateSuggester.placeCellDegrees).rounded(.down))
        }

        init(lat: Int, lng: Int) {
            self.lat = lat
            self.lng = lng
        }

        /// `nearDistance` 안에 들 수 있는 칸. 위도 한 칸(약 1.1km)은 어디서나 같아 위아래 한 칸이면 되지만,
        /// 경도 한 칸은 위도가 높을수록 좁아(북위 60도면 절반) 그만큼 옆 칸을 더 본다. 실제 거리는 부르는 쪽이 다시 잰다.
        var neighbors: [PlaceCell] {
            // 이웃 줄 가운데 극에 가장 가까운 가장자리에서 칸이 가장 좁다.
            let edge = min((Double(max(abs(lat), abs(lat + 1))) + 1) * DateSuggester.placeCellDegrees, 89)
            let cellWidth = DateSuggester.placeCellDegrees * 111_320 * cos(edge * .pi / 180)
            let span = Int((DateSuggester.nearDistance / cellWidth).rounded(.up))
            return (-1...1).flatMap { dLat in (-span...span).map { dLng in PlaceCell(lat: lat + dLat, lng: lng + dLng) } }
        }
    }

    /// `peopleTags`는 사람과 반려동물 태그의 id다. 다른 종류의 태그는 시기를 가르지 못해 보지 않는다.
    /// `hiding`의 사진은 확실해도 근거로 쓰지 않는다. 정확도를 잴 때 날짜를 가린 사진이다(`DateSuggestionAccuracy`).
    init(
        photos: [Photo], photoTags: [PhotoTag], faces: [Face], peopleTags: Set<Tag.ID>, vectors: [Photo.ID: Data],
        hiding hidden: Set<Photo.ID> = []
    ) {
        var people: [Photo.ID: Set<Tag.ID>] = [:]
        for tag in photoTags where peopleTags.contains(tag.tagId) { people[tag.photoId, default: []].insert(tag.tagId) }
        for face in faces { if let tagId = face.tagId, peopleTags.contains(tagId) { people[face.photoId, default: []].insert(tagId) } }
        let certain = photos.filter { $0.deletedAt == nil && $0.dateCertainty == .certain && !hidden.contains($0.id) }
        var personDaySets: [Tag.ID: Set<Int>] = [:]
        var placeDaySets: [PlaceCell: Set<Int>] = [:]
        var byCell: [PlaceCell: [Int]] = [:]
        var byPerson: [Tag.ID: [Int]] = [:]
        for (index, photo) in certain.enumerated() {
            for tag in people[photo.id] ?? [] {
                personDaySets[tag, default: []].insert(photo.localDayNumber)
                byPerson[tag, default: []].append(index)
            }
            if let location = photo.location {
                let cell = PlaceCell(location)
                placeDaySets[cell, default: []].insert(photo.localDayNumber)
                byCell[cell, default: []].append(index)
            }
        }
        self.certain = certain
        self.people = people
        self.vectors = vectors
        personDays = personDaySets.mapValues(\.count)
        placeDays = placeDaySets.mapValues(\.count)
        certainByCell = byCell
        certainByPerson = byPerson
        // 가장 흔한 길이의 벡터만 행렬에 넣는다. 모델이 바뀌어 길이가 섞여도 나머지는 하나씩 견준다.
        var withVectors: [(position: Int, vector: Data)] = []
        var lengthCounts: [Int: Int] = [:]
        for (position, photo) in certain.enumerated() {
            guard let vector = vectors[photo.id] else { continue }
            withVectors.append((position, vector))
            if !vector.isEmpty, vector.count % 4 == 0 { lengthCounts[vector.count, default: 0] += 1 }
        }
        let length = lengthCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
        var rows: [Int] = []
        var values: [Float] = []
        var others: [Int] = []
        for (position, vector) in withVectors {
            guard let length, vector.count == length else {
                others.append(position)
                continue
            }
            rows.append(position)
            vector.withUnsafeBytes { raw in
                for offset in stride(from: 0, to: length, by: 4) { values.append(raw.loadUnaligned(fromByteOffset: offset, as: Float.self)) }
            }
        }
        otherVectorPositions = others
        if let length, !rows.isEmpty {
            let columns = length / 4
            let norms: [Float] = values.withUnsafeBufferPointer { buffer in
                (0..<rows.count).map { row in
                    var sum: Float = 0
                    vDSP_svesq(buffer.baseAddress! + row * columns, 1, &sum, vDSP_Length(columns))
                    return sum
                }
            }
            scene = SceneMatrix(positions: rows, dimension: columns, values: values, squaredNorms: norms)
        } else {
            scene = nil
        }
    }

    /// `name`이 나온 확실한 사진의 순번.
    func certain(showing name: Tag.ID) -> [Int] { certainByPerson[name] ?? [] }

    /// `vector`와 닮은 장면(`DateSuggester.sceneDistance` 이하)인 확실한 사진의 순번과 그 거리.
    /// 행렬 곱으로 얻은 거리는 반올림 오차가 있어, 넉넉하게 거른 뒤 `DateSuggester.featureDistance`로 다시 잰 값만 쓴다.
    /// 그래서 모든 사진과 하나씩 견준 것과 같은 결과다(`DateSuggesterTests.matchesPlainComparison`).
    func sceneMatches(_ vector: Data) throws -> [Int: Double] {
        try sceneMatches([vector])[0]
    }

    /// 여러 장을 한 번에 견준다. 행렬이 커서(1만 장이면 수십 MB) 한 장씩 곱하면 메모리를 읽는 시간이 대부분이라,
    /// 여러 장을 묶어 행렬을 한 번만 읽는다.
    func sceneMatches(_ targets: [Data]) throws -> [[Int: Double]] {
        try Task.checkCancellation()
        let limit = DateSuggester.sceneDistance
        var matches = [[Int: Double]](repeating: [:], count: targets.count)
        func check(_ position: Int, _ target: Int) {
            guard let other = vectors[certain[position].id] else { return }
            let distance = DateSuggester.featureDistance(targets[target], other)
            if distance <= limit { matches[target][position] = distance }
        }
        if let scene {
            let fitting = targets.indices.filter { targets[$0].count == scene.dimension * 4 }
            if !fitting.isEmpty {
                let columns = scene.dimension
                // 대상을 열로 세운 행렬(columns x 대상 수)을 만든다.
                var block = [Float](repeating: 0, count: columns * fitting.count)
                var targetNorms = [Float](repeating: 0, count: fitting.count)
                for (column, target) in fitting.enumerated() {
                    DateSuggester.withFloats(targets[target]) { floats in
                        for item in 0..<columns { block[item * fitting.count + column] = floats[item] }
                        vDSP_svesq(floats, 1, &targetNorms[column], vDSP_Length(columns))
                    }
                }
                var dots = [Float](repeating: 0, count: scene.positions.count * fitting.count)
                vDSP_mmul(
                    scene.values, 1, block, 1, &dots, 1,
                    vDSP_Length(scene.positions.count), vDSP_Length(fitting.count), vDSP_Length(columns)
                )
                let squaredLimit = Float(limit * limit)
                for row in scene.positions.indices {
                    for (column, target) in fitting.enumerated() {
                        let norms = scene.squaredNorms[row] + targetNorms[column]
                        // 768개를 더한 Float 내적의 오차는 길이 제곱의 1만분의 1쯤이다. 그 열 배를 더 받아 둔다.
                        if norms - 2 * dots[row * fitting.count + column] <= squaredLimit + norms * 1e-3 + 1e-4 {
                            check(scene.positions[row], target)
                        }
                    }
                }
            }
        }
        // 길이가 행렬과 다른 벡터는 하나씩 견준다. 대상이 다른 길이면 행렬의 줄은 모두 길이가 달라 닮은 것이 없다.
        for position in otherVectorPositions {
            for target in targets.indices { check(position, target) }
        }
        return matches
    }

    /// `location` 가까이(이웃 칸까지)에 있는 확실한 사진의 순번.
    func certainNear(_ location: Coordinate) -> [Int] {
        PlaceCell(location).neighbors.flatMap { certainByCell[$0] ?? [] }
    }
}

/// 날짜를 짐작한 사진의 시기를 확실한 사진에서 찾는 순수 함수. 화면과 저장소는 모른다.
///
/// 확실한 사진마다 같은 사람, 가까운 장소, 닮은 장면을 견줘 점수를 매기고, 며칠 안쪽의 근거를 한 시기로 묶는다.
/// 자주 가는 곳과 늘 같이 찍는 사람은 여러 날에 나와 점수가 작다. 틀린 추천보다 추천이 없는 편이 나아서,
/// 근거 하나만 약하게 맞거나 비슷한 점수의 시기가 많으면 아무것도 주지 않는다.
enum DateSuggester {
    /// 많아야 이만큼 보인다.
    static let maxSuggestions = 3
    /// 장소 칸의 크기(도). 위도 0.01도는 약 1.1km다. 이웃 칸까지 보므로 같은 동네 안쪽을 가깝다고 본다.
    static let placeCellDegrees = 0.01
    /// 이 거리(미터) 안이면 가까운 장소다.
    static let nearDistance: Double = 1_000
    /// 특징값 거리가 이 값 이하면 닮은 장면이다. 실제 사진 30쌍에서 0.50 아래는 모두 "같다"였다(`SimilarSettings.Level`).
    /// 그 위는 경계를 모르니 쓰지 않는다.
    static let sceneDistance: Double = 0.45
    /// 이 값 이하면 거의 같은 사진이라 그것만으로 근거가 된다(비슷한 사진 "보통"의 기준).
    static let sameSceneDistance: Double = 0.3
    /// 근거 사이가 이만큼(날) 안이면 한 시기로 묶는다.
    static let periodGapDays = 2
    /// 한 장의 근거가 이 점수에 닿아야 쓴다. 날이 하나뿐인 사람이나 장소, 거의 같은 사진 하나면 닿고,
    /// 여러 날에 나오는 사람이나 장소는 다른 근거와 함께여야 닿는다.
    static let minEvidenceScore = 1.0
    /// 가장 센 시기의 이 비율 이상인 시기가 `maxSuggestions`보다 많으면 시기를 가르지 못한 것으로 보고 아무것도 주지 않는다.
    static let ambiguousRatio = 0.5

    /// 여러 날에 나올수록 작아진다. 하루면 1, 사흘이면 0.5, 열닷새면 0.25.
    static func rarity(days: Int) -> Double { 1 / log2(1 + Double(max(days, 1))) }

    /// `targets`의 시기 추천. 짐작한 사진이 아닌 것이 섞였거나 사진들이 서로 다른 시기로 보이면 빈 목록이다.
    /// 오래 걸릴 수 있어 메인 스레드 밖에서 부르고, 작업이 취소되면 `CancellationError`를 던진다.
    /// `scenes`는 `sceneMatches(for:in:)`로 미리 잰 닮은 장면이다. 없는 사진은 여기서 잰다.
    static func suggestions(
        for targets: [Photo], in index: DateEvidenceIndex, scenes: [Photo.ID: [Int: Double]] = [:]
    ) throws -> [DateSuggestion] {
        guard targets.allSatisfy({ $0.dateCertainty == .guessed }) else { return [] }
        return try ranked(for: targets, in: index, scenes: scenes)
    }

    /// 여러 장의 닮은 장면을 한 번에 잰다. 많은 사진을 견줄 때 `suggestions(for:in:scenes:)`에 넘긴다.
    static func sceneMatches(for photos: [Photo], in index: DateEvidenceIndex) throws -> [Photo.ID: [Int: Double]] {
        let withVectors = photos.compactMap { photo in index.vectors[photo.id].map { (id: photo.id, vector: $0) } }
        let found = try index.sceneMatches(withVectors.map { $0.vector })
        return Dictionary(zip(withVectors.map { $0.id }, found), uniquingKeysWith: { first, _ in first })
    }

    /// 날짜가 확실한지 보지 않고 추천을 고른다. 정확도를 잴 때 날짜를 가린 확실한 사진에 쓴다.
    static func ranked(
        for targets: [Photo], in index: DateEvidenceIndex, scenes: [Photo.ID: [Int: Double]] = [:]
    ) throws -> [DateSuggestion] {
        guard !targets.isEmpty else { return [] }
        let excluded = Set(targets.map(\.id))
        var perTarget: [[Period]] = []
        for target in targets {
            try Task.checkCancellation()
            // 시기를 가르지 못한 사진이 하나라도 있으면 그 사진의 날을 모르는 것이라, 나머지로 추천하지 않는다.
            guard let periods = try self.periods(for: target, in: index, excluding: excluded, scenes: scenes[target.id]) else { return [] }
            if !periods.isEmpty { perTarget.append(periods) }
        }
        guard var agreed = perTarget.first else { return [] }
        // 고른 사진 모두에 맞는 시기만 남긴다. 근거가 하나도 없는 사진은 시기를 가르지 않아 건너뛴다.
        // 합치지 않고 모두의 공통 구간을 좁혀 간다. 합치면 0, 2, 4, 6일처럼 이틀씩 이어진 사진들이 일주일로 번진다.
        for periods in perTarget.dropFirst() {
            agreed = agreed.flatMap { period in periods.compactMap { period.intersected(with: $0) } }
        }
        var shown: Set<Photo.ID> = []
        return agreed
            .compactMap { period in period.best.map { (period, $0) } }
            .sorted { ($1.0.score, $0.1.evidence.id) < ($0.0.score, $1.1.evidence.id) }
            // 한 시기가 다른 사진의 두 시기와 겹치면 같은 근거가 두 줄로 나올 수 있다. 점수가 큰 쪽만 둔다.
            .filter { shown.insert($0.1.evidence.id).inserted }
            .prefix(maxSuggestions)
            .map { period, best in DateSuggestion(evidence: best.evidence, reasons: best.reasons, score: period.score) }
    }

    /// 확실한 사진 한 장이 `target`의 근거가 되는 정도.
    struct Evidence {
        let evidence: Photo
        let reasons: [DateSuggestionReason]
        let score: Double
        /// 닮은 장면이면 특징값 거리. 점수가 같을 때 더 닮은 사진을 보인다.
        let sceneDistance: Double
    }

    /// 며칠 안쪽 근거의 묶음.
    struct Period {
        let firstDay: Int
        let lastDay: Int
        let score: Double
        /// 묶음에 든 근거. 여러 장이면 장마다의 근거를 모두 든다.
        let items: [Evidence]

        /// 보여 줄 근거. 공통 구간 안(시작과 끝이 뒤집혔으면 그 사이)의 가장 센 것이다. 구간 밖의 근거는 다른 사진과 맞지 않는 날이다.
        var best: Evidence? {
            let window = min(firstDay, lastDay)...max(firstDay, lastDay)
            return items.filter { window.contains($0.evidence.localDayNumber) }.max { DateSuggester.isStronger($1, than: $0) }
        }

        /// 두 시기의 공통 구간. 가장 늦은 시작과 가장 이른 끝이 `periodGapDays` 안이면 같은 때로 본다.
        /// 공통 구간은 좁아지기만 해서, 여러 장을 차례로 견줘도 처음 사진과 마지막 사진이 멀어지지 않는다.
        /// 시작이 끝보다 늦을 수 있다(하루 이틀 차이로 붙은 두 시기).
        func intersected(with other: Period) -> Period? {
            let first = max(firstDay, other.firstDay)
            let last = min(lastDay, other.lastDay)
            guard first <= last + DateSuggester.periodGapDays else { return nil }
            return Period(firstDay: first, lastDay: last, score: score + other.score, items: items + other.items)
        }
    }

    /// `target`의 시기. 근거가 없으면 빈 목록, 비슷한 세기의 시기가 너무 많아 가르지 못하면 nil이다.
    static func periods(
        for target: Photo, in index: DateEvidenceIndex, excluding excluded: Set<Photo.ID>, scenes: [Int: Double]? = nil
    ) throws -> [Period]? {
        let evidence = try self.evidence(for: target, in: index, scenes: scenes)
            .filter { !excluded.contains($0.evidence.id) && $0.score >= minEvidenceScore }
            .sorted { $0.evidence.localDayNumber < $1.evidence.localDayNumber }
        var periods: [[Evidence]] = []
        for item in evidence {
            if let last = periods.last?.last, item.evidence.localDayNumber - last.evidence.localDayNumber <= periodGapDays {
                periods[periods.count - 1].append(item)
            } else {
                periods.append([item])
            }
        }
        let scored = periods.map { items in
            // 같은 날의 사진이 많다고 시기가 더 확실해지지 않는다. 날마다 가장 센 근거만 더한다.
            let score = Dictionary(grouping: items, by: \.evidence.localDayNumber).values.map { $0.map(\.score).max()! }.reduce(0, +)
            return Period(
                firstDay: items.first!.evidence.localDayNumber, lastDay: items.last!.evidence.localDayNumber, score: score, items: items
            )
        }
        guard let strongest = scored.map(\.score).max() else { return [] }
        let close = scored.filter { $0.score >= strongest * ambiguousRatio }
        return close.count > maxSuggestions ? nil : close
    }

    static func isStronger(_ lhs: Evidence, than rhs: Evidence) -> Bool {
        (lhs.score, -lhs.sceneDistance, rhs.evidence.id) > (rhs.score, -rhs.sceneDistance, lhs.evidence.id)
    }

    /// 근거가 하나라도 맞는 확실한 사진. 같은 사람, 가까운 장소, 닮은 장면인 사진을 따로 모아 그 사진만 본다.
    /// 벡터는 모두와 견준다(장면만 닮은 사진도 근거다). 순서는 확실한 사진의 순번 순이다.
    static func evidence(for target: Photo, in index: DateEvidenceIndex, scenes known: [Int: Double]? = nil) throws -> [Evidence] {
        let targetPeople = index.people[target.id] ?? []
        let targetVector = index.vectors[target.id]
        let nearby: Set<Int> = target.location.map { location in
            Set(index.certainNear(location).filter { index.certain[$0].location.map { $0.distance(to: location) <= nearDistance } == true })
        } ?? []
        let scenes = try known ?? targetVector.map(index.sceneMatches) ?? [:]
        let positions = Set(targetPeople.flatMap(index.certain(showing:))).union(nearby).union(scenes.keys)
        var found: [Evidence] = []
        for position in positions.sorted() {
            let photo = index.certain[position]
            var reasons: [DateSuggestionReason] = []
            var score = 0.0
            var distance = Double.infinity
            let shared = targetPeople.intersection(index.people[photo.id] ?? [])
            if let rarest = shared.map({ rarity(days: index.personDays[$0] ?? 1) }).max() {
                reasons.append(.person)
                score += rarest
            }
            if nearby.contains(position), let location = photo.location {
                reasons.append(.place)
                score += rarity(days: index.placeDays[DateEvidenceIndex.PlaceCell(location)] ?? 1)
            }
            if let targetVector, let vector = index.vectors[photo.id] {
                distance = scenes[position] ?? featureDistance(targetVector, vector)
                if distance <= sceneDistance {
                    reasons.append(.scene)
                    score += distance <= sameSceneDistance ? 1 : 0.5
                }
            }
            if !reasons.isEmpty { found.append(Evidence(evidence: photo, reasons: reasons, score: score, sceneDistance: distance)) }
        }
        return found
    }

    /// 장부의 값(Float32, 리틀 엔디언)을 배열로 풀지 않고 바로 견준다. 1만 3천 장을 `FeaturePrintAnalyzer.decode`로 풀면 그것만으로 몇 초다.
    /// 폰은 리틀 엔디언이라 바이트를 그대로 Float로 읽는다. 4바이트 경계에 놓이지 않은 값은 복사해 맞춘다.
    /// 길이가 다르면 무한대다(`FeaturePrintAnalyzer.distance`와 같다).
    static func featureDistance(_ a: Data, _ b: Data) -> Double {
        guard a.count == b.count, !a.isEmpty, a.count % 4 == 0 else { return .infinity }
        let count = vDSP_Length(a.count / 4)
        var sum: Float = 0
        withFloats(a) { left in
            withFloats(b) { right in vDSP_distancesq(left, 1, right, 1, &sum, count) }
        }
        return Double(sum.squareRoot())
    }

    static func withFloats(_ data: Data, _ body: (UnsafePointer<Float>) -> Void) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            if Int(bitPattern: base) % MemoryLayout<Float>.alignment == 0 {
                body(base.assumingMemoryBound(to: Float.self))
            } else {
                let copy = [Float](unsafeUninitializedCapacity: raw.count / 4) { buffer, initialized in
                    memcpy(buffer.baseAddress!, base, raw.count)
                    initialized = raw.count / 4
                }
                copy.withUnsafeBufferPointer { body($0.baseAddress!) }
            }
        }
    }
}
