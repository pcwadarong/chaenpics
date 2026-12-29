import Foundation
import Observation

/// 날짜 바꾸기 시트의 "이때쯤인가요?"가 추천을 읽는 길. 받아 둔 목록과 분석 장부를 읽고, 추천만을 위한 요청은 만들지 않는다.
/// 계산한 대상과 결과를 함께 두어, 늦게 끝난 계산이 다른 사진의 추천으로 보이지 않게 한다.
@MainActor @Observable
final class DateSuggestionLoader {
    /// 이보다 많이 고르면 계산하지 않고 추천을 숨긴다. 1만 3천 장에서 30장이 0.5초쯤(시뮬레이터)이라 시트를 연 뒤 1초 안에 뜨게 둔다.
    static let maxTargets = 30
    /// 장부를 한 번에 읽는 사진 수. 사이마다 취소를 본다(`AnalysisLedger.results`도 이만큼씩 묻는다).
    static let vectorBatch = 500

    private(set) var result: (targets: [Photo.ID], suggestions: [DateSuggestion])?
    /// 마지막으로 계산을 시작한 대상. 그보다 앞에 시작한 계산은 끝나도 결과를 쓰지 않는다.
    private var requested: [Photo.ID]?

    /// `targets`에 맞는 결과. 계산 중이거나 다른 대상의 결과면 빈 목록이다.
    func suggestions(for targets: [Photo]) -> [DateSuggestion] {
        guard let result, result.targets == targets.map(\.id) else { return [] }
        return result.suggestions
    }

    /// 짐작한 사진이 아니거나 너무 많으면 읽지 않고 빈 결과를 둔다. 취소되면 결과를 바꾸지 않는다.
    func load(_ targets: [Photo], repository: any PhotoRepository, ledger: AnalysisLedger?) async {
        let ids = targets.map(\.id)
        requested = ids
        let suggestions: [DateSuggestion]
        do {
            suggestions = try await Self.compute(targets, repository: repository, ledger: ledger)
        } catch {
            // 추천은 덤이라, 읽지 못했으면 칸을 숨긴다. 멈춘 계산은 다음 계산이 결과를 쓴다.
            if Task.isCancelled || error is CancellationError { return }
            suggestions = []
        }
        guard !Task.isCancelled, requested == ids else { return }
        result = (ids, suggestions)
    }

    private static func compute(
        _ targets: [Photo], repository: any PhotoRepository, ledger: AnalysisLedger?
    ) async throws -> [DateSuggestion] {
        guard !targets.isEmpty, targets.count <= maxTargets, targets.allSatisfy({ $0.dateCertainty == .guessed }) else { return [] }
        // 네 목록이 같은 시점이어야 한다. 사진은 새 값인데 태그가 옛 값이면 없는 근거를 보이거나 있는 근거를 놓친다.
        let library = try await SnapshotRead.together { [repository] in
            async let photos = repository.allPhotos()
            async let photoTags = repository.photoTags()
            async let tags = repository.tags()
            async let faces = repository.faceSpots()
            return try await (photos, photoTags, tags, faces)
        }
        try Task.checkCancellation()
        let peopleTags = Set(library.2.filter { $0.kind == .person || $0.kind == .pet }.map(\.id))
        // 근거가 될 사진과 대상 모두의 벡터를 읽는다. 대상의 벡터가 없으면 닮은 장면을 견줄 수 없다.
        let wanted = library.0.filter { $0.dateCertainty == .certain }.map(\.id) + targets.map(\.id)
        let vectors = try await Self.vectors(of: wanted, in: ledger)
        let work = Task.detached(priority: .userInitiated) {
            let index = DateEvidenceIndex(
                photos: library.0, photoTags: library.1, faces: library.3, peopleTags: peopleTags, vectors: vectors
            )
            return try DateSuggester.suggestions(for: targets, in: index)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// 장부의 사진 벡터를 `vectorBatch`장씩 읽는다. 시트가 닫히면 다음 묶음을 읽기 전에 멈춘다.
    static func vectors(of photoIds: [Photo.ID], in ledger: AnalysisLedger?) async throws -> [Photo.ID: Data] {
        guard let ledger else { return [:] }
        var vectors: [Photo.ID: Data] = [:]
        for start in stride(from: 0, to: photoIds.count, by: vectorBatch) {
            try Task.checkCancellation()
            let part = Array(photoIds[start..<min(start + vectorBatch, photoIds.count)])
            vectors.merge(
                await ledger.results(step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, of: part)
            ) { first, _ in first }
        }
        return vectors
    }
}
