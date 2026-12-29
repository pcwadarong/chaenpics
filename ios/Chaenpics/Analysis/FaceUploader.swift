import Foundation
import os

/// 장부에 남은 얼굴 위치(`FaceDetectAnalyzer`)와 벡터(`FaceEmbeddingAnalyzer`)를 서버에 올린다(`POST /faces`). 사진과 얼굴의 이름은 바꾸지 않는다.
///
/// - 얼굴 벡터 모델이 있고 열리면(`faceModel`) 벡터까지 계산한 사진만 올린다. 벡터는 장부에서 위치가 같은 얼굴에만 붙인다(`FaceEmbeddingAnalyzer.attach`).
///   위치나 개수가 어긋난 사진은 올리지 않는다. 다른 얼굴의 id로 벡터가 저장되면 이름을 붙일 때 다른 사람에게 붙는다.
/// - 모델이 들어오기 전에 벡터 없이 올린 사진도 다시 올린다. 다 올렸다는 표시의 버전에 모델이 들어 있어서다.
///   얼굴 id가 같아서 서버는 얼굴을 늘리지 않고 빈 벡터만 채운다. 이름과 숨김은 같은 얼굴 줄에 그대로 남는다.
/// - 다 올린 사진은 장부에 `sentStep`으로 적는다. 서버에 닿지 못하면 적지 않고 멈춰, 다음에 앱이 앞으로 올 때 다시 올린다.
/// - 얼굴 id는 사진 id와 순번이라 다시 올려도 서버가 같은 사진의 같은 id를 건너뛴다. 그래서 답을 못 받으면 새 `change_id`로 다시 보내도 얼굴이 늘지 않는다.
/// - 서버에서 사진이 없어졌으면(완전히 지운 사진) 그 사진만 빼고 나머지를 다시 보낸다. 그 사진은 올릴 곳이 없어 끝난 것으로 적는다.
/// - 지우는 중인 사진은 이번에만 뺀다. 적지 않아서, 비우기가 취소되면 다음에 올라간다.
/// - `skipped`(다른 사진이 이미 쓰는 id)는 로그로 남기고 다시 올리지 않는다. 다른 사진의 얼굴을 덮지 않는다.
/// - `mismatched`(서버의 위치와 달라 벡터를 채우지 않은 id)도 로그만 남기고 다시 올리지 않는다. 그 얼굴은 벡터 없이 남는다.
/// - 서버가 거절한 요청(4xx)은 사진마다 나눠 다시 보내고, 혼자서도 거절된 사진은 로그를 남기고 끝난 것으로 적는다.
/// - 얼굴이 없는 사진도 끝난 것으로 적어 다음에 다시 읽지 않는다.
/// - 하루(UTC) 쓰기 예산(`WriteBudget`)을 흐림, 비슷한 묶음, 사본 짝과 함께 쓴다. 요청 하나를 보내기 전에 그만큼 떼어 두고,
///   모자라면 그 자리에서 멈춰 남은 얼굴을 장부에 그대로 두고 다음 날 올린다. 비슷한 묶음의 몫(`similarReserve`)은 쓰지 않는다.
///   서버가 거절한 요청은 돌려받고, 답을 못 받은 요청은 썼을 수 있어 쓴 것으로 둔다.
actor FaceUploader {
    static let sentStep = "faces.sent"
    /// 한 요청에 넣는 얼굴 수와 본문 크기. 서버 한도(100개, 1.9MB)보다 바이트를 넉넉히 남긴다. 벡터를 붙여도 얼굴 하나가 4KB 안팎이라 대개 개수가 먼저 찬다.
    static let maxCount = 100
    static let maxBytes = 1_500_000

    private static let log = Logger(subsystem: "com.chaenpics", category: "FaceUploader")

    private let ledger: AnalysisLedger
    /// nil이거나 열지 못했으면(`isReady`) 벡터 없이 올린다.
    private let faceModel: (any FaceEmbeddingModel)?
    private let budget: DailyAllowance?
    private let send: @Sendable (_ faces: [DetectedFace], _ changeId: PhotoChange.ID) async throws -> AddedFaces

    init(
        ledger: AnalysisLedger, faceModel: (any FaceEmbeddingModel)? = nil, budget: DailyAllowance? = nil,
        send: @escaping @Sendable (_ faces: [DetectedFace], _ changeId: PhotoChange.ID) async throws -> AddedFaces
    ) {
        self.ledger = ledger
        self.faceModel = faceModel
        self.budget = budget
        self.send = send
    }

    /// 올리지 않은 얼굴을 모두 올린다. 서버에 닿지 못하거나 취소되면 그 자리에서 멈춘다.
    func upload() async -> FaceUploadReport {
        // 벡터를 붙여 올릴 때 장부에서 읽을 벡터의 버전. 다 올렸다는 표시의 버전도 된다.
        // 벡터의 버전이 얼굴 찾기의 버전을 품어서, 둘 중 하나가 바뀌면 다시 올린다.
        let vectorVersion = faceModel.flatMap { $0.isReady ? FaceEmbeddingAnalyzer.version(model: $0.name) : nil }
        let version = vectorVersion ?? FaceDetectAnalyzer.version
        var waiting: [(photoId: Photo.ID, faces: [DetectedFace])] = []
        var empty: [Photo.ID] = []
        let found = await ledger.results(
            step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, notDoneIn: Self.sentStep, nextVersion: version
        )
        let vectors = if let vectorVersion {
            await ledger.results(step: FaceEmbeddingAnalyzer.step, version: vectorVersion, of: found.map(\.photoId))
        } else {
            [Photo.ID: Data]()
        }
        for (photoId, result) in found {
            guard let faces = FaceDetectAnalyzer.faces(from: result, photoId: photoId) else {
                // 장부의 값이 깨져 올릴 수 없다. 건너뛰고, 버전이 바뀌어 다시 계산하면 새 값으로 올린다.
                Self.log.error("장부의 얼굴 값을 읽지 못했다")
                continue
            }
            if faces.isEmpty {
                empty.append(photoId)
            } else if vectorVersion == nil {
                waiting.append((photoId, faces))
            } else if let vector = vectors[photoId] {
                guard let attached = FaceEmbeddingAnalyzer.attach(vector, to: faces) else {
                    // 장부의 두 값은 같은 위치에서 나와서 어긋날 수 없다. 어긋났으면 다른 얼굴에 벡터가 붙지 않게 올리지 않는다.
                    Self.log.error("장부의 얼굴 벡터가 얼굴 위치와 맞지 않는다")
                    continue
                }
                waiting.append((photoId, attached))
            }
            // 벡터를 아직 계산하지 않은 사진은 계산한 뒤에 올린다.
        }
        // 얼굴이 없는 사진은 올릴 것이 없다. 한 번 적어 두어 다음 올리기에서 다시 읽지 않는다.
        if !empty.isEmpty {
            do {
                try await ledger.record(empty, step: Self.sentStep, version: version, result: Data())
            } catch {
                // 다음 올리기에서 다시 적는다. 계속 실패하면 매번 다시 읽을 뿐이라 로그만 남긴다.
                Self.log.error("얼굴 없는 사진 \(empty.count)장을 장부에 적지 못했다")
            }
        }
        // 사진의 얼굴이 두 요청에 나뉘면 마지막 얼굴을 보낸 뒤에 그 사진을 적는다.
        var run = Run(version: version, lastFaceIds: Set(waiting.compactMap(\.faces.last?.id)))
        for batch in Self.batches(waiting.flatMap(\.faces)) {
            // 사진의 얼굴이 이 요청에서 끊겨도 내일 같은 id로 다시 보내면 서버가 있는 얼굴을 건너뛴다.
            guard await deliver(batch, &run) else {
                if !run.report.isDeferred { run.report.isStopped = true }
                break
            }
        }
        // 거절된 사진은 이번에 한 요청이라도 받아 준 때만 적는다. 하나도 받지 않았으면 사진 탓이 아니라 서버나 앱이 어긋난 것일 수 있어
        // (예: 새 앱이 아직 바뀌지 않은 서버에 보냄) 적지 않고 다음에 다시 해 본다. 적으면 서버가 고쳐져도 버전이 바뀔 때까지 안 올라간다.
        if run.succeeded {
            for photoId in run.report.rejected { await mark(photoId, version: run.version) }
        } else if !run.report.rejected.isEmpty {
            run.report.rejected = []
            run.report.isStopped = true
        }
        return run.report
    }

    /// 한 번 올리는 동안 요청들이 같이 보는 것.
    private struct Run {
        /// 다 올렸다고 적는 버전.
        let version: String
        let lastFaceIds: Set<Face.ID>
        var report = FaceUploadReport()
        /// 이번에 더 보내지 않을 사진. 서버에 없거나 거절된 사진(장부에 적음), 지우는 중인 사진(적지 않음).
        /// 요청마다 새로 만들면, 앞 요청에서 뺀 사진의 끝 얼굴이 뒤 요청에서 가서 그 사진을 다 올렸다고 잘못 적는다.
        var gone: Set<Photo.ID> = []
        var purging: Set<Photo.ID> = []
        /// 서버가 받아 준 요청이 하나라도 있었는지.
        var succeeded = false

        func isLeftOut(_ face: DetectedFace) -> Bool {
            gone.contains(face.photoId) || purging.contains(face.photoId) || report.rejected.contains(face.photoId)
        }
    }

    /// 요청 하나를 보낸다. 멈춰야 하면(닿지 못함, 취소, 화면이 낡음, 오늘 예산이 모자람) false다.
    /// 서버가 요청의 값을 거절하면(`isRejection`) 사진마다 나눠 다시 보내고, 혼자서도 거절된 사진만 건너뛴다(끝에 적는다).
    /// 거절된 요청에서 멈추면 사진 id 순이라 매번 같은 요청이 먼저 가서 그 뒤 얼굴이 영영 올라가지 않는다.
    /// 나눠 보낸 사진이 모두 거절되면 사진 탓이 아니라고 보고 멈춘다.
    /// 얼굴이 두 요청에 걸친 사진의 뒤 요청만 거절되면 앞 요청의 얼굴은 서버에 남은 채 그 사진을 끝난 것으로 적는다.
    /// 한 장에 얼굴 100개가 넘는 드문 경우이고, 거절은 값이 이상하다는 뜻이라 나머지를 다시 보내지 않는다.
    private func deliver(_ batch: [DetectedFace], _ run: inout Run) async -> Bool {
        var faces = batch.filter { !run.isLeftOut($0) }
        while !faces.isEmpty {
            guard !Task.isCancelled else { return false }
            guard let ticket = WriteBudget.take(budget, WriteBudget.faces(faces.count), keeping: WriteBudget.similarReserve) else {
                run.report.isDeferred = true
                return false
            }
            do {
                let answer = try await send(faces, PhotoChange.newId())
                run.succeeded = true
                run.report.added += answer.added.count
                run.report.filled += answer.filled.count
                if !answer.skipped.isEmpty {
                    Self.log.error("다른 사진의 얼굴과 id가 겹쳐 \(answer.skipped.count)개를 올리지 못했다")
                    run.report.skipped += answer.skipped
                }
                if !answer.mismatched.isEmpty {
                    Self.log.error("서버의 얼굴 위치와 달라 \(answer.mismatched.count)개에 벡터를 채우지 못했다")
                    run.report.mismatched += answer.mismatched
                }
                break
            } catch PhotoRepositoryError.photoNotFound(let photoId) where faces.contains(where: { $0.photoId == photoId }) {
                budget?.giveBack(ticket)
                run.gone.insert(photoId)
                run.report.gone.append(photoId)
                await mark(photoId, version: run.version)
            } catch PhotoRepositoryError.photoPurging(let photoIds) where faces.contains(where: { photoIds.contains($0.photoId) }) {
                budget?.giveBack(ticket)
                run.purging.formUnion(photoIds)
            } catch let error where Self.isRejection(error) {
                budget?.giveBack(ticket)
                let photoIds = faces.map(\.photoId).reduce(into: [Photo.ID]()) { if $0.last != $1 { $0.append($1) } }
                if photoIds.count > 1 {
                    let rejectedBefore = run.report.rejected.count
                    for photoId in photoIds {
                        guard await deliver(faces.filter { $0.photoId == photoId }, &run) else { return false }
                    }
                    guard run.report.rejected.count - rejectedBefore < photoIds.count else {
                        // 모두 거절됐다. 이 사진들은 적지 않고 다음에 다시 해 본다.
                        run.report.rejected.removeLast(photoIds.count)
                        return false
                    }
                    return true
                }
                Self.log.error("서버가 얼굴 \(faces.count)개를 거절했다: \(String(describing: error))")
                run.report.rejected.append(photoIds[0])
                return true
            } catch {
                if WriteBudget.wroteNothing(error) { budget?.giveBack(ticket) }
                return false
            }
            faces.removeAll { run.isLeftOut($0) }
        }
        for photoId in faces.filter({ run.lastFaceIds.contains($0.id) }).map(\.photoId) {
            await mark(photoId, version: run.version)
            run.report.sent.append(photoId)
        }
        return true
    }

    /// 요청에 담은 값 때문에 서버가 거절한 것. 다시 보내도 같다. 400 `invalid_body`(`invalidRequest`)와 413 `body_too_large`뿐이다.
    /// 다른 4xx(404 `route_not_found`, 403 `local_only`, 401, 429 같은 것)는 사진과 상관없이 모든 요청이 같은 답을 받아,
    /// 거절로 보면 모든 사진을 끝난 것으로 적는다. 그래서 멈추고 다음에 다시 한다.
    static func isRejection(_ error: any Error) -> Bool {
        switch error {
        case PhotoRepositoryError.invalidRequest: true
        case APIError.server(413, "body_too_large"): true
        default: false
        }
    }

    private func mark(_ photoId: Photo.ID, version: String) async {
        // 적지 못하면 다음에 다시 올린다. 서버가 같은 id를 건너뛰어 얼굴이 늘지 않는다.
        try? await ledger.record(photoId, step: Self.sentStep, version: version, result: Data())
    }

    /// 얼굴을 차례대로 요청 하나에 넣을 만큼씩 나눈다. 개수와 바이트 중 먼저 찬 쪽에서 끊는다.
    static func batches(_ faces: [DetectedFace], maxBytes: Int = maxBytes) -> [[DetectedFace]] {
        // 얼굴 말고 본문에 들어가는 것(`change_id`, 괄호, 쉼표)의 넉넉한 크기.
        let envelope = 100
        var batches: [[DetectedFace]] = []
        var current: [DetectedFace] = []
        var bytes = envelope
        for face in faces {
            let size = ((try? APIClient.encoder.encode(face).count) ?? maxBytes) + 1
            if !current.isEmpty, current.count == maxCount || bytes + size > maxBytes {
                batches.append(current)
                current = []
                bytes = envelope
            }
            current.append(face)
            bytes += size
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }
}

/// 한 번 올린 결과. 테스트가 본다.
struct FaceUploadReport: Equatable, Sendable {
    /// 얼굴을 다 올린 사진.
    var sent: [Photo.ID] = []
    /// 서버가 이번에 더한 얼굴 수.
    var added = 0
    /// 서버가 이번에 벡터를 채운 얼굴 수.
    var filled = 0
    var skipped: [Face.ID] = []
    /// 서버의 위치와 달라 벡터를 채우지 않은 얼굴.
    var mismatched: [Face.ID] = []
    /// 서버에 없는 사진. 올리지 않고 끝난 것으로 적었다.
    var gone: [Photo.ID] = []
    /// 서버가 거절한 사진. 로그를 남기고 끝난 것으로 적었다. 버전이 바뀌어 다시 계산하면 다시 올린다.
    var rejected: [Photo.ID] = []
    /// 서버에 닿지 못했거나 취소되어 남은 사진이 있다.
    var isStopped = false
    /// 오늘 쓰기 예산이 모자라 남은 사진이 있다.
    var isDeferred = false
}
