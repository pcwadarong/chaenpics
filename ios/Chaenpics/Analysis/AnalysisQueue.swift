import CoreGraphics
import Foundation

/// 사진을 한 장씩 계산하고 장부에 적는 일꾼. 장부에 끝났다고 적힌 사진은 건너뛰어, 끊겼다가 다시 돌려도 남은 것부터 한다.
///
/// - 메인 액터 밖에서 돈다. 화면은 계산하는 동안에도 그대로 움직인다.
/// - 부른 작업이 취소되면 사진 사이와 계산 사이에서 바로 멈춘다. 취소된 뒤에 끝난 계산은 적지 않는다.
/// - 썸네일을 읽지 못한 사진은 적지 않고 넘어간다. 다음에 돌릴 때 다시 해 본다.
/// - 계산이 실패한 사진도 적지 않는다. 같은 썸네일로 다시 해도 같으면 매번 시간을 조금 쓸 뿐이다.
actor AnalysisQueue {
    private let ledger: AnalysisLedger
    private let images: any AnalysisImageSource
    private let analyzers: [any PhotoAnalyzer]

    init(ledger: AnalysisLedger, images: any AnalysisImageSource, analyzers: [any PhotoAnalyzer]) {
        self.ledger = ledger
        self.images = images
        self.analyzers = analyzers
    }

    nonisolated var hasWork: Bool { !analyzers.isEmpty }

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
        photos: for photoId in photoIds {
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
