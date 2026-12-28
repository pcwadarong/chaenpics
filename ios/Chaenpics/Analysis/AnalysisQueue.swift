import CoreGraphics
import Foundation

/// 사진을 한 장씩 계산하고 장부에 적는 일꾼. 장부에 끝났다고 적힌 사진은 건너뛰어, 끊겼다가 다시 돌려도 남은 것부터 한다.
///
/// - 메인 액터 밖에서 돈다. 화면은 계산하는 동안에도 그대로 움직인다.
/// - 부른 작업이 취소되면 사진 사이와 계산 사이에서 바로 멈춘다. 취소된 뒤에 끝난 계산은 적지 않는다.
/// - 썸네일을 읽지 못한 사진은 적지 않고 넘어간다. 다음에 돌릴 때 다시 해 본다.
/// - 계산이 실패한 사진도 적지 않는다. 같은 썸네일로 다시 해도 같으면 매번 시간을 조금 쓸 뿐이다.
/// - 썸네일을 얻을 수 없는 사진(서버에 파일이 없음, 받았는데 그림이 아님)은 `unreadableStep`으로 적고 다시 보지 않는다.
actor AnalysisQueue {
    /// 계산할 수 없는 사진. 계산 방법이 바뀌어도 썸네일은 그대로라 버전을 따로 둔다.
    static let unreadableStep = "thumbnail.unreadable"
    static let unreadableVersion = "1"

    private let ledger: AnalysisLedger
    private let images: any AnalysisImageSource
    private let analyzers: [any PhotoAnalyzer]

    init(ledger: AnalysisLedger, images: any AnalysisImageSource, analyzers: [any PhotoAnalyzer]) {
        self.ledger = ledger
        self.images = images
        self.analyzers = analyzers
    }

    nonisolated var hasWork: Bool { !analyzers.isEmpty }

    /// 이번에 돌릴 계산의 이름.
    nonisolated var readySteps: Set<String> { Set(analyzers.filter(\.isReady).map(\.step)) }

    /// `photoIds` 중 `steps`(주지 않으면 돌릴 계산 모두)를 하나라도 끝내지 않은 사진. 순서는 그대로다.
    /// 계산할 수 없다고 적은 사진은 빼서, 남은 수에 영원히 남지 않게 한다. 장부를 계산마다 한 번만 읽는다.
    func pending(_ photoIds: [Photo.ID], steps: Set<String>? = nil) async -> [Photo.ID] {
        let analyzers = analyzers.filter { $0.isReady && steps?.contains($0.step) != false }
        guard !analyzers.isEmpty else { return [] }
        let unreadable = await ledger.done(step: Self.unreadableStep, version: Self.unreadableVersion)
        var done: [Set<Photo.ID>] = []
        for analyzer in analyzers {
            done.append(await ledger.done(step: analyzer.step, version: analyzer.version))
        }
        return photoIds.filter { id in !unreadable.contains(id) && done.contains { !$0.contains(id) } }
    }

    /// 지금 폰에 썸네일이 있는 사진만. 없는 사진을 계산하러 장부를 읽지 않게 먼저 거른다.
    func saved(_ photoIds: [Photo.ID]) async -> [Photo.ID] {
        var saved: [Photo.ID] = []
        for id in photoIds where await images.isSaved(id) { saved.append(id) }
        return saved
    }

    /// 계산할 수 없는 사진으로 적는다. 적지 못하면 다음 차례에 다시 받아 본다.
    func markUnreadable(_ photoId: Photo.ID) async {
        try? await ledger.record(photoId, step: Self.unreadableStep, version: Self.unreadableVersion, result: Data())
    }

    /// `photoIds`를 순서대로 계산한다. 다 하거나 취소되면 돌아온다.
    func run(_ photoIds: [Photo.ID]) async -> AnalysisReport {
        var report = AnalysisReport()
        // 얼굴 벡터 모델을 열지 못했으면 그 계산만 빼고 돈다. 사진마다 실패로 세지 않는다.
        let analyzers = analyzers.filter(\.isReady)
        guard !analyzers.isEmpty else { return report }
        var done: [String: Set<Photo.ID>] = [:]
        for analyzer in analyzers {
            done[analyzer.step] = await ledger.done(step: analyzer.step, version: analyzer.version)
        }
        let unreadable = await ledger.done(step: Self.unreadableStep, version: Self.unreadableVersion)
        photos: for photoId in photoIds where !unreadable.contains(photoId) {
            let todo = analyzers.filter { done[$0.step]?.contains(photoId) != true }
            guard !todo.isEmpty else { continue }
            guard !Task.isCancelled else { break }
            let image: CGImage?
            do {
                image = try await images.image(for: photoId)
            } catch {
                guard !Task.isCancelled else { break }
                image = nil
            }
            guard let image else {
                report.waiting.append(photoId)
                continue
            }
            for analyzer in todo {
                guard !Task.isCancelled else { break photos }
                do {
                    let result = try await analyzer.analyze(image, photoId: photoId)
                    guard !Task.isCancelled else { break photos }
                    try await ledger.record(photoId, step: analyzer.step, version: analyzer.version, result: result)
                    report.analyzed.append(photoId)
                } catch {
                    guard !Task.isCancelled else { break photos }
                    report.failed.append(photoId)
                }
            }
            // 낮은 우선순위로 돌아도 한 장마다 다른 일에 자리를 비켜 준다.
            await Task.yield()
        }
        report.isCancelled = Task.isCancelled
        return report
    }
}

/// 한 번 돌린 결과. 사진 id는 계산 하나마다 하나씩 들어간다.
struct AnalysisReport: Equatable, Sendable {
    var analyzed: [Photo.ID] = []
    /// 썸네일을 읽지 못해 남긴 사진.
    var waiting: [Photo.ID] = []
    var failed: [Photo.ID] = []
    var isCancelled = false

    /// 나눠 돌린 결과를 이어 붙인다.
    mutating func add(_ other: AnalysisReport) {
        analyzed += other.analyzed
        waiting += other.waiting
        failed += other.failed
        isCancelled = isCancelled || other.isCancelled
    }
}
