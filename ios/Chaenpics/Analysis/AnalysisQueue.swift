import CoreGraphics
import Foundation

/// 사진을 한 장씩 계산하고 장부에 적는 일꾼. 장부에 끝났다고 적힌 사진은 건너뛰어, 끊겼다가 다시 돌려도 남은 것부터 한다.
///
/// - 메인 액터 밖에서 돈다. 화면은 계산하는 동안에도 그대로 움직인다.
/// - 부른 작업이 취소되면 사진 사이와 계산 사이에서 바로 멈춘다. 취소된 뒤에 끝난 계산은 적지 않는다.
/// - 썸네일 파일이 지금 없는 사진(파일이 없음, 해시를 모름)은 적지 않고 넘어간다. 다음에 돌릴 때 다시 해 본다.
/// - 계산할 수 없는 사진은 `unreadableStep`으로 적고 다시 보지 않는다. 남은 수에서 빠지고, 비슷한 사진 덩어리는 이 사진 없이 묶는다.
///   - 파일은 있는데 그림이 아니다(`AnalysisImageUnreadable`).
///   - 서버에 파일이나 사진이 없다(404, `AnalysisRunner`가 적는다).
/// - 계산이 실패하면 그 계산만 `failureStep`에 이름과 버전과 함께 센다. 다른 계산은 그대로 한다.
///   - 하루(UTC)에 한 번만 센다. 뜨겁거나 메모리가 빠듯한 몇 분 사이에 다 차지 않게 한다.
///   - 그 계산이 성공하면 센 것을 지운다. 이어서 `failureLimit`번(사흘) 실패해야 그 계산은 끝난 것으로 보고 건너뛴다.
///   - 계산 버전이 바뀌면 센 것은 맞지 않아 다시 한다.
///   - 형식은 그림인데 풀지 못한 썸네일(`AnalysisImageUndecoded`)은 남은 계산이 모두 실패한 것으로 센다.
actor AnalysisQueue {
    /// 계산할 수 없는 사진. 계산 방법이 바뀌어도 썸네일은 그대로라 버전을 따로 둔다.
    static let unreadableStep = "thumbnail.unreadable"
    static let unreadableVersion = "1"
    /// 계산 실패를 적는 줄의 앞머리. 뒤에 계산 이름이 붙고, 버전은 그 계산의 버전이다.
    static let failurePrefix = "failed:"
    /// 이어서 이만큼 실패하면 그 계산은 끝난 것으로 본다. 하루에 한 번만 세니 사흘 동안 실패한 것이다.
    static let failureLimit = 3

    static func failureStep(_ step: String) -> String { failurePrefix + step }

    /// 실패 기록. 장부에 `날짜|횟수`로 둔다.
    struct Failure: Equatable, Sendable {
        let day: String
        let count: Int

        init(day: String, count: Int) {
            self.day = day
            self.count = count
        }

        init?(_ data: Data) {
            let parts = String(decoding: data, as: UTF8.self).split(separator: "|")
            guard parts.count == 2, let count = Int(parts[1]) else { return nil }
            self.init(day: String(parts[0]), count: count)
        }

        var data: Data { Data("\(day)|\(count)".utf8) }
        var gaveUp: Bool { count >= AnalysisQueue.failureLimit }
    }

    private let ledger: AnalysisLedger
    private let images: any AnalysisImageSource
    private let analyzers: [any PhotoAnalyzer]

    private let now: @Sendable () -> Date

    init(
        ledger: AnalysisLedger, images: any AnalysisImageSource, analyzers: [any PhotoAnalyzer],
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.ledger = ledger
        self.images = images
        self.analyzers = analyzers
        self.now = now
    }

    /// 계산을 끝냈거나, 이어서 실패해 끝난 것으로 본다.
    private static func settled(_ row: [String: AnalysisLedger.Entry], _ analyzer: any PhotoAnalyzer) -> Bool {
        if row[analyzer.step]?.version == analyzer.version { return true }
        guard let failure = row[failureStep(analyzer.step)], failure.version == analyzer.version else { return false }
        return Failure(failure.result)?.gaveUp == true
    }

    nonisolated var hasWork: Bool { !analyzers.isEmpty }

    /// 이번에 돌릴 계산의 이름.
    nonisolated var readySteps: Set<String> { Set(analyzers.filter(\.isReady).map(\.step)) }

    /// `photoIds` 중 `steps`(주지 않으면 돌릴 계산 모두)를 하나라도 끝내지 않은 사진. 순서는 그대로다.
    /// 계산할 수 없다고 적은 사진과 이어서 실패해 끝난 것으로 본 계산은 빼서, 남은 수에 영원히 남지 않게 한다. 장부는 그 사진들의 줄만 읽는다.
    func pending(_ photoIds: [Photo.ID], steps: Set<String>? = nil) async -> [Photo.ID] {
        let analyzers = analyzers.filter { $0.isReady && steps?.contains($0.step) != false }
        guard !analyzers.isEmpty, !photoIds.isEmpty else { return [] }
        let done = await ledger.steps(of: photoIds)
        return photoIds.filter { id in
            let row = done[id] ?? [:]
            return row[Self.unreadableStep]?.version != Self.unreadableVersion && analyzers.contains { !Self.settled(row, $0) }
        }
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
        let done = await ledger.steps(of: photoIds)
        photos: for photoId in photoIds {
            let row = done[photoId] ?? [:]
            guard row[Self.unreadableStep]?.version != Self.unreadableVersion else { continue }
            let todo = analyzers.filter { !Self.settled(row, $0) }
            guard !todo.isEmpty else { continue }
            guard !Task.isCancelled else { break }
            let image: CGImage?
            do {
                image = try await images.image(for: photoId)
            } catch is AnalysisImageUnreadable {
                await markUnreadable(photoId)
                report.unreadable.append(photoId)
                continue
            } catch is AnalysisImageUndecoded {
                // 풀지 못하면 남은 계산을 하나도 못 한다. 그 한 장 때문에 1분마다 다시 돌지 않게 계산 실패처럼 센다.
                for analyzer in todo { await countFailure(photoId, analyzer, row) }
                report.failed.append(photoId)
                continue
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
                    // 이어서 실패해야 끝난 것으로 보니, 성공하면 센 것을 지운다.
                    if row[Self.failureStep(analyzer.step)] != nil {
                        try? await ledger.remove(photoId, step: Self.failureStep(analyzer.step))
                    }
                } catch {
                    guard !Task.isCancelled else { break photos }
                    report.failed.append(photoId)
                    await countFailure(photoId, analyzer, row)
                }
            }
            // 낮은 우선순위로 돌아도 한 장마다 다른 일에 자리를 비켜 준다.
            await Task.yield()
        }
        report.isCancelled = Task.isCancelled
        return report
    }

    /// 그 계산의 실패를 하나 센다. 같은 날 이미 셌으면 그대로 두고, 버전이 다른 기록이면 처음부터 센다.
    private func countFailure(_ photoId: Photo.ID, _ analyzer: any PhotoAnalyzer, _ row: [String: AnalysisLedger.Entry]) async {
        let step = Self.failureStep(analyzer.step)
        let today = Self.day(now())
        let before = row[step].flatMap { $0.version == analyzer.version ? Failure($0.result) : nil }
        if before?.day == today { return }
        let failure = Failure(day: today, count: (before?.count ?? 0) + 1)
        try? await ledger.record(photoId, step: step, version: analyzer.version, result: failure.data)
    }

    /// UTC 날짜. 앱의 하루 한도(`DailyAllowance`)와 같은 날을 쓴다.
    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// 한 번 돌린 결과. 사진 id는 계산 하나마다 하나씩 들어간다.
struct AnalysisReport: Equatable, Sendable {
    var analyzed: [Photo.ID] = []
    /// 썸네일을 지금 읽지 못해 남긴 사진.
    var waiting: [Photo.ID] = []
    var failed: [Photo.ID] = []
    /// 이번에 계산할 수 없는 사진으로 적은 사진.
    var unreadable: [Photo.ID] = []
    var isCancelled = false

    /// 나눠 돌린 결과를 이어 붙인다.
    mutating func add(_ other: AnalysisReport) {
        analyzed += other.analyzed
        waiting += other.waiting
        failed += other.failed
        unreadable += other.unreadable
        isCancelled = isCancelled || other.isCancelled
    }
}
