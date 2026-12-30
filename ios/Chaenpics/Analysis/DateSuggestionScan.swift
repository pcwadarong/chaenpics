import Foundation
import Observation

/// 정리 탭 "날짜 추천"의 계산. 날짜를 짐작한 사진마다 `DateSuggester`를 돌려, 추천이 있는 사진을 모은다.
///
/// ```
/// run ─→ 장부에서 새로 생긴 벡터만 읽음 ─→ 근거 지문(확실한 사진, 사람, 장소, 벡터)
///          ├─ 지문이 같음 ─→ 저장한 결과를 그대로 쓰고, 대상 지문이 달라진 사진만 다시 견줌
///          └─ 지문이 다름 ─→ 근거 묶음(`DateEvidenceIndex`)을 한 번 만들고 모두 다시 견줌
///        ─→ `chunkSize`장씩 메인 스레드 밖에서 견주고, 끝난 만큼 `publish`로 바로 내보냄
/// ```
///
/// - 확실한 사진 한 장이 바뀌면 다른 사진의 추천도 바뀔 수 있다(자주 나오는 사람과 장소일수록 점수가 작다).
///   그래서 근거 지문이 다르면 모두 다시 견준다. 짐작한 사진은 근거가 되지 않아, 그 사진이 바뀌면 그 사진만 다시 견준다.
/// - 서버에 묻지 않는다. 사진, 태그, 얼굴은 정리 탭이 이미 받은 목록이고 벡터는 폰의 분석 장부다.
/// - 결과는 장부 옆 파일에 남겨, 앱을 다시 켜도 바뀐 것이 없으면 견주지 않는다. 다시 계산할 수 있는 값이라 읽지 못하면 버린다.
/// - 부른 작업이 취소되면(정리 탭을 떠나면) 다음 묶음 앞에서 멈춘다. 끝낸 사진의 결과는 남는다.
@MainActor
final class DateSuggestionScan {
    /// 한 번에 견주는 사진 수. 사이마다 취소를 보고 끝낸 결과를 내보낸다.
    /// 1만 장(근거 7천 장)에서 한 장이 수 ms라(시뮬레이터, `DateSuggestionScanTests.measure`) 0.1초 안팎마다 화면이 늘어난다.
    nonisolated static let chunkSize = 32
    /// 결과 파일의 모양이나 견주는 방법이 바뀌면 올린다. 다른 값이 적힌 파일은 버린다.
    nonisolated static let version = 1

    /// 표지 사진 id마다 저장한 결과. 추천이 없는 사진도 빈 목록으로 남겨 다시 견주지 않는다.
    private var cache = Cache(version: version, evidenceKey: 0, entries: [:])
    private var isCacheRead = false
    /// 마지막으로 만든 근거 묶음과 그 지문. 지문이 같으면 다시 만들지 않는다.
    private var index: (key: UInt64, value: DateEvidenceIndex)?
    /// 장부에서 읽어 둔 벡터. 새로 계산된 사진만 더 읽는다.
    private var vectors: [Photo.ID: Data] = [:]
    private let cacheFile: URL?
    /// 지금까지 견준 사진 묶음 수. 저장한 결과를 다시 쓰는지 시험이 본다.
    private(set) var comparedCount = 0
    /// 마지막으로 시작한 계산. 앞의 계산은 취소돼도 기다리던 값이 늦게 올 수 있어, 그 값을 새 계산의 결과에 섞지 않는다.
    private var generation = 0

    init(cacheFile: URL?) {
        self.cacheFile = cacheFile
    }

    /// 분석 장부 옆에 둔다. 장부처럼 다른 서버를 쓰면 서버 캐시와 함께 지워진다(`AnalysisLedger.standard`).
    static func standardFile(next ledger: AnalysisLedger) -> URL {
        ledger.file.deletingLastPathComponent()
            .appending(path: "date-suggestions-\(ledger.file.deletingPathExtension().lastPathComponent).json")
    }

    /// 계산에 쓰는 목록. 정리 탭이 받은 것을 그대로 넘긴다.
    struct Input: Sendable {
        let photos: [Photo]
        let photoTags: [PhotoTag]
        let faces: [Face]
        /// 사람과 반려동물 태그.
        let peopleTags: Set<Tag.ID>
    }

    /// 추천을 계산해 `publish`로 내보낸다. 저장해 둔 결과를 먼저 한 번 내보내고, 견줄 때마다 지금까지의 전부를 다시 내보낸다.
    /// 값은 표지 사진 id마다의 추천이고 추천이 없는 사진은 들지 않는다.
    func run(_ input: Input, ledger: AnalysisLedger?, publish: ([Photo.ID: [DateSuggestion]]) -> Void) async {
        generation += 1
        let mine = generation
        let check = { [unowned self] in
            try Task.checkCancellation()
            if generation != mine { throw CancellationError() }
        }
        do {
            try await readCache()
            try check()
            try await readVectors(for: input, from: ledger)
            try check()
            let plan = try await Self.plan(input, vectors: vectors, index: index)
            try check()
            index = (plan.indexKey, plan.index)
            if cache.evidenceKey != plan.evidenceKey {
                cache = Cache(version: Self.version, evidenceKey: plan.evidenceKey, entries: [:])
            }
            let photosById = Dictionary(input.photos.map { ($0.id, $0) }) { first, _ in first }
            // 대상이 아닌 사진(날짜를 고쳤거나 지운 사진)과 지문이 달라진 사진의 결과는 내보내기 전에 버린다.
            // 다시 대상이 되면 대상 지문이 같아도 새로 견준다.
            cache.entries = cache.entries.filter { plan.targetKeys[$0.key] == $0.value.key }
            publish(shown(photosById))
            defer { saveCache() }
            let todo = plan.targets.filter { cache.entries[$0[0].id]?.key != plan.targetKeys[$0[0].id] }
            for start in stride(from: 0, to: todo.count, by: Self.chunkSize) {
                try check()
                let chunk = Array(todo[start..<min(start + Self.chunkSize, todo.count)])
                let found = try await Self.compare(chunk, in: plan.index)
                try check()
                comparedCount += chunk.count
                for (group, suggestions) in zip(chunk, found) {
                    cache.entries[group[0].id] = Entry(key: plan.targetKeys[group[0].id] ?? 0, suggestions: suggestions.map(Stored.init))
                }
                publish(shown(photosById))
            }
        } catch {
            // 취소되면 끝낸 만큼 남긴다(`defer`). 장부나 파일을 읽지 못하면 추천만 없다. 사진은 그대로다.
        }
    }

    /// 저장한 결과를 지금 사진으로 되살린다. 근거 사진이 없어졌거나 더는 확실하지 않으면 그 추천은 뺀다.
    private func shown(_ photosById: [Photo.ID: Photo]) -> [Photo.ID: [DateSuggestion]] {
        cache.entries.compactMapValues { entry in
            let suggestions = entry.suggestions.compactMap { stored in
                photosById[stored.evidenceId].flatMap { $0.dateCertainty == .certain ? stored.suggestion(evidence: $0) : nil }
            }
            return suggestions.isEmpty ? nil : suggestions
        }
    }

    /// 장부에서 새로 계산된 사진의 벡터만 읽는다. 처음에는 근거와 대상 모두라 `DateSuggestionLoader.vectorBatch`장씩 읽는다.
    private func readVectors(for input: Input, from ledger: AnalysisLedger?) async throws {
        guard let ledger else { return }
        let wanted = Set(input.photos.filter { [.certain, .guessed].contains($0.dateCertainty) }.map(\.id))
        let done = await ledger.done(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        let missing = wanted.intersection(done).subtracting(vectors.keys).sorted()
        vectors = vectors.filter { wanted.contains($0.key) }
        vectors.merge(try await DateSuggestionLoader.vectors(of: missing, in: ledger)) { first, _ in first }
    }

    /// 견줄 대상과 지문, 근거 묶음. 사진이 많아 메인 스레드 밖에서 한다.
    private struct Plan: Sendable {
        let index: DateEvidenceIndex
        let indexKey: UInt64
        let evidenceKey: UInt64
        /// 날짜를 짐작한 사진의 묶음. RAW와 JPEG를 함께 보관했으면 두 장이 한 묶음이고 표지가 앞이다.
        let targets: [[Photo]]
        let targetKeys: [Photo.ID: UInt64]
    }

    private nonisolated static func plan(
        _ input: Input, vectors: [Photo.ID: Data], index: (key: UInt64, value: DateEvidenceIndex)?
    ) async throws -> Plan {
        let work = Task.detached(priority: .utility) {
            var people: [Photo.ID: Set<Tag.ID>] = [:]
            for tag in input.photoTags where input.peopleTags.contains(tag.tagId) { people[tag.photoId, default: []].insert(tag.tagId) }
            for face in input.faces {
                if let tagId = face.tagId, input.peopleTags.contains(tagId) { people[face.photoId, default: []].insert(tagId) }
            }
            let shown = input.photos.filter { $0.deletedAt == nil }
            var evidence = StableHash()
            evidence.add(Self.version)
            // 특징값을 새 방법으로 다시 계산하면 같은 사진이어도 벡터가 달라진다.
            evidence.add(FeaturePrintAnalyzer.version)
            for photo in shown.filter({ $0.dateCertainty == .certain }).sorted(by: { $0.id < $1.id }) {
                evidence.add(photo: photo, people: people[photo.id], hasVector: vectors[photo.id] != nil)
                evidence.add(photo.localDayNumber)
            }
            try Task.checkCancellation()
            let targets = shown.bundleGroups.filter { group in group.allSatisfy { $0.dateCertainty == .guessed } }
            let targetKeys = Dictionary(targets.map { group in
                var key = StableHash()
                key.add(FeaturePrintAnalyzer.version)
                for photo in group { key.add(photo: photo, people: people[photo.id], hasVector: vectors[photo.id] != nil) }
                return (group[0].id, key.value)
            }) { first, _ in first }
            // 묶음은 대상의 사람과 벡터도 든다. 대상의 사람 태그나 얼굴 이름이 바뀌거나 벡터가 새로 생기면 근거가 같아도 묶음을 다시 만든다.
            var indexKey = evidence
            for photo in targets.joined() {
                indexKey.add(photo.id)
                for tag in (people[photo.id] ?? []).sorted() { indexKey.add(tag) }
                indexKey.add(vectors[photo.id] != nil ? 1 : 0)
            }
            let built = index.flatMap { $0.key == indexKey.value ? $0.value : nil } ?? DateEvidenceIndex(
                photos: shown, photoTags: input.photoTags, faces: input.faces, peopleTags: input.peopleTags, vectors: vectors
            )
            return Plan(index: built, indexKey: indexKey.value, evidenceKey: evidence.value, targets: targets, targetKeys: targetKeys)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// 묶음마다의 추천. 화면을 막지 않게 메인 스레드 밖에서 견준다.
    private nonisolated static func compare(_ groups: [[Photo]], in index: DateEvidenceIndex) async throws -> [[DateSuggestion]] {
        let work = Task.detached(priority: .utility) {
            let scenes = try DateSuggester.sceneMatches(for: groups.flatMap { $0 }, in: index)
            return try groups.map { try DateSuggester.suggestions(for: $0, in: index, scenes: scenes) }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    // MARK: 결과 파일

    struct Cache: Codable, Sendable {
        let version: Int
        let evidenceKey: UInt64
        var entries: [Photo.ID: Entry]
    }

    struct Entry: Codable, Sendable {
        /// 이 결과를 낼 때의 대상 지문.
        let key: UInt64
        let suggestions: [Stored]
    }

    /// 근거 사진은 id만 남긴다. 보일 때 지금 목록의 사진으로 바꾼다(`shown`).
    struct Stored: Codable, Sendable {
        let evidenceId: Photo.ID
        let reasons: [Int]
        let score: Double

        init(_ suggestion: DateSuggestion) {
            evidenceId = suggestion.evidence.id
            reasons = suggestion.reasons.map(\.rawValue)
            score = suggestion.score
        }

        func suggestion(evidence: Photo) -> DateSuggestion {
            DateSuggestion(evidence: evidence, reasons: reasons.compactMap(DateSuggestionReason.init), score: score)
        }
    }

    private func readCache() async throws {
        guard !isCacheRead else { return }
        guard let cacheFile else {
            isCacheRead = true
            return
        }
        let read = await Task.detached(priority: .utility) { () -> Cache? in
            guard let data = try? Data(contentsOf: cacheFile) else { return nil }
            return try? JSONDecoder().decode(Cache.self, from: data)
        }.value
        // 읽다 취소되면 읽지 않은 것으로 두어 다음 계산이 다시 읽는다.
        try Task.checkCancellation()
        isCacheRead = true
        if let read, read.version == Self.version { cache = read }
    }

    private func saveCache() {
        guard let cacheFile else { return }
        let cache = cache
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(cache) else { return }
            try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: cacheFile, options: .atomic)
        }
    }
}

/// 앱을 다시 켜도 같은 값이 나오는 지문(FNV-1a 64). `Hasher`는 켤 때마다 씨앗이 달라 파일에 남길 수 없다.
struct StableHash: Sendable {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func add(_ bytes: some Sequence<UInt8>) {
        for byte in bytes {
            value ^= UInt64(byte)
            value &*= 0x0000_0100_0000_01b3
        }
        // 이어 붙인 두 값("ab"+"c"와 "a"+"bc")이 같은 지문이 되지 않게 끝을 표시한다.
        value ^= 0xff
        value &*= 0x0000_0100_0000_01b3
    }

    mutating func add(_ text: String) { add(text.utf8) }

    mutating func add(_ number: Int) { withUnsafeBytes(of: Int64(number).littleEndian) { add($0) } }

    mutating func add(_ number: Double) { add(Int(bitPattern: UInt(number.bitPattern))) }
}

private extension StableHash {
    /// 추천에 쓰는 사진의 값. 찍은 날은 근거일 때만 쓰여 부르는 쪽이 더한다.
    mutating func add(photo: Photo, people: Set<Tag.ID>?, hasVector: Bool) {
        add(photo.id)
        if let location = photo.location {
            add(location.lat)
            add(location.lng)
        } else {
            add(-1)
        }
        for tag in (people ?? []).sorted() { add(tag) }
        add(hasVector ? 1 : 0)
    }
}
