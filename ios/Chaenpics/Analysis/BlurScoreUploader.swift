import Foundation
import os

/// 장부에 남은 선명도(`SharpnessAnalyzer`)를 서버에 올린다(`POST /photos/blur`). 사진과 사진 정보는 바꾸지 않는다.
///
/// - 다 올린 사진은 장부에 `sentStep`으로 적는다. 계산 방법이 바뀌어(`SharpnessAnalyzer.version`) 다시 재면 다시 올린다.
/// - 서버는 같은 사진의 점수를 덮어쓴다. 답을 못 받고 다시 보내도 같은 값을 한 번 더 쓸 뿐이다.
/// - 서버에 없는 사진(완전히 지운 사진)이 섞이면 서버가 아무것도 쓰지 않는다. 그 사진만 끝난 것으로 적고 나머지를 다시 보낸다.
/// - 서버가 요청을 거절하면(400, 413) 그 요청만 남기고 다음으로 간다. 적지 않아 다음에 다시 해 본다.
/// - 서버에 닿지 못하거나 취소되면 그 자리에서 멈추고, 다음에 앱이 앞으로 올 때 이어서 한다.
/// - 하루 쓰기 예산(`WriteBudget`)을 얼굴, 비슷한 묶음, 사본 짝과 함께 쓴다. 모자라면 그 자리에서 멈추고 다음 날 이어서 한다.
///   비슷한 묶음의 몫은 쓰지 않는다. 거절된 요청은 돌려받고, 답을 못 받은 요청은 쓴 것으로 둔다.
/// - 장 수를 확인받지 않는다. 사용자가 고른 값이 아니라 사진에서 계산한 값이고, 서버도 확인하지 않는다(api/README "흐림 점수").
actor BlurScoreUploader {
    static let sentStep = "sharpness.sent"
    /// 한 요청에 넣는 사진 수. 서버 한도는 5,000장이다. 없는 사진이 섞여 다시 보낼 때 덜 보내도록 작게 둔다.
    static let maxPhotos = 1_000

    private static let log = Logger(subsystem: "com.chaenpics", category: "BlurScoreUploader")

    private let ledger: AnalysisLedger
    private let maxPhotos: Int
    private let budget: DailyAllowance?
    private let send: @Sendable (_ scores: [BlurScore]) async throws -> [BlurScore]

    init(
        ledger: AnalysisLedger, maxPhotos: Int = maxPhotos, budget: DailyAllowance? = nil,
        send: @escaping @Sendable (_ scores: [BlurScore]) async throws -> [BlurScore]
    ) {
        self.ledger = ledger
        self.maxPhotos = maxPhotos
        self.budget = budget
        self.send = send
    }

    /// 올리지 않은 점수를 모두 올린다. 서버에 닿지 못하거나 취소되면 그 자리에서 멈춘다.
    func upload() async -> BlurUploadReport {
        var report = BlurUploadReport()
        var waiting: [BlurScore] = []
        for (photoId, result) in await ledger.results(
            step: SharpnessAnalyzer.step, version: SharpnessAnalyzer.version, notDoneIn: Self.sentStep
        ) {
            guard let score = SharpnessAnalyzer.decode(result) else {
                // 장부의 값이 깨져 올릴 수 없다. 버전이 바뀌어 다시 재면 새 값으로 올린다.
                Self.log.error("장부의 선명도를 읽지 못했다")
                continue
            }
            waiting.append(BlurScore(id: photoId, blurScore: score))
        }
        for start in stride(from: 0, to: waiting.count, by: maxPhotos) {
            guard await deliver(Array(waiting[start..<min(start + maxPhotos, waiting.count)]), &report) else {
                if !report.isDeferred { report.isStopped = true }
                break
            }
        }
        return report
    }

    /// 요청 하나를 보낸다. 멈춰야 하면(닿지 못함, 취소, 오늘 예산이 모자람) false다.
    private func deliver(_ batch: [BlurScore], _ report: inout BlurUploadReport) async -> Bool {
        var scores = batch
        while !scores.isEmpty {
            guard !Task.isCancelled else { return false }
            guard let ticket = WriteBudget.take(budget, WriteBudget.blur(scores.count), keeping: WriteBudget.similarReserve) else {
                report.isDeferred = true
                return false
            }
            do {
                let saved = try await send(scores)
                report.sent += saved.count
                await mark(scores.map(\.id))
                return true
            } catch PhotoRepositoryError.photoNotFound(let photoId) where scores.contains(where: { $0.id == photoId }) {
                // 서버가 없는 사진을 하나씩 알려 준다. 올릴 곳이 없어 끝난 것으로 적는다. 서버는 아무것도 쓰지 않았다.
                budget?.giveBack(ticket)
                report.gone.append(photoId)
                await mark([photoId])
                scores.removeAll { $0.id == photoId }
            } catch let error where FaceUploader.isRejection(error) {
                // 앱이 서버의 규칙과 다른 요청을 만들었다. 뒤의 요청이 막히지 않게 넘어간다.
                budget?.giveBack(ticket)
                Self.log.error("서버가 선명도 \(scores.count)장을 거절했다: \(String(describing: error))")
                report.rejected += scores.count
                return true
            } catch {
                if WriteBudget.wroteNothing(error) { budget?.giveBack(ticket) }
                return false
            }
        }
        return true
    }

    private func mark(_ photoIds: [Photo.ID]) async {
        do {
            try await ledger.record(photoIds, step: Self.sentStep, version: SharpnessAnalyzer.version, result: Data())
        } catch {
            // 다음에 같은 점수를 다시 올린다. 서버는 같은 값으로 덮어쓸 뿐이다.
            Self.log.error("올린 선명도 \(photoIds.count)장을 장부에 적지 못했다")
        }
    }
}

/// 한 번 올린 결과. 테스트가 본다.
struct BlurUploadReport: Equatable, Sendable {
    /// 서버가 쓴 사진 수.
    var sent = 0
    /// 서버에 없어 끝난 것으로 적은 사진.
    var gone: [Photo.ID] = []
    /// 서버가 거절한 요청의 사진 수.
    var rejected = 0
    /// 서버에 닿지 못했거나 취소되어 남은 점수가 있다.
    var isStopped = false
    /// 오늘 쓰기 예산이 모자라 남은 점수가 있다.
    var isDeferred = false
}
