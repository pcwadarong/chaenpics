import Foundation
import os

/// 장부에 남은 얼굴 위치(`FaceDetectAnalyzer`)를 서버에 올린다(`POST /faces`). 사진과 얼굴의 이름은 바꾸지 않는다.
///
/// - 다 올린 사진은 장부에 `sentStep`으로 적는다. 서버에 닿지 못하면 적지 않고 멈춰, 다음에 앱이 앞으로 올 때 다시 올린다.
/// - 얼굴 id는 사진 id와 순번이라 다시 올려도 서버가 같은 사진의 같은 id를 건너뛴다. 그래서 답을 못 받으면 새 `change_id`로 다시 보내도 얼굴이 늘지 않는다.
/// - 서버에서 사진이 없어졌으면(완전히 지운 사진) 그 사진만 빼고 나머지를 다시 보낸다. 그 사진은 올릴 곳이 없어 끝난 것으로 적는다.
/// - 지우는 중인 사진은 이번에만 뺀다. 적지 않아서, 비우기가 취소되면 다음에 올라간다.
/// - `skipped`(다른 사진이 이미 쓰는 id)는 로그로 남기고 다시 올리지 않는다. 다른 사진의 얼굴을 덮지 않는다.
actor FaceUploader {
    static let sentStep = "faces.sent"
    /// 한 요청에 넣는 얼굴 수와 본문 크기. 서버 한도(100개, 1.9MB)보다 바이트를 넉넉히 남긴다. 벡터가 생기면 바이트가 먼저 찬다.
    static let maxCount = 100
    static let maxBytes = 1_500_000

    private static let log = Logger(subsystem: "com.chaenpics", category: "FaceUploader")

    private let ledger: AnalysisLedger
    private let version: String
    private let send: @Sendable (_ faces: [DetectedFace], _ changeId: PhotoChange.ID) async throws -> AddedFaces

    init(
        ledger: AnalysisLedger, version: String = FaceDetectAnalyzer.version,
        send: @escaping @Sendable (_ faces: [DetectedFace], _ changeId: PhotoChange.ID) async throws -> AddedFaces
    ) {
        self.ledger = ledger
        self.version = version
        self.send = send
    }

    /// 올리지 않은 얼굴을 모두 올린다. 서버에 닿지 못하거나 취소되면 그 자리에서 멈춘다.
    func upload() async -> FaceUploadReport {
        var report = FaceUploadReport()
        var waiting: [(photoId: Photo.ID, faces: [DetectedFace])] = []
        for (photoId, result) in await ledger.results(step: FaceDetectAnalyzer.step, version: version, notDoneIn: Self.sentStep) {
            guard let faces = FaceDetectAnalyzer.faces(from: result, photoId: photoId) else {
                // 장부의 값이 깨져 올릴 수 없다. 건너뛰고, 버전이 바뀌어 다시 계산하면 새 값으로 올린다.
                Self.log.error("장부의 얼굴 값을 읽지 못했다")
                continue
            }
            // 얼굴이 없는 사진은 올릴 것이 없다.
            if !faces.isEmpty { waiting.append((photoId, faces)) }
        }
        // 사진의 얼굴이 두 요청에 나뉘면 마지막 얼굴을 보낸 뒤에 그 사진을 적는다.
        let lastFaceIds = Set(waiting.compactMap(\.faces.last?.id))
        var gone: Set<Photo.ID> = []
        for batch in Self.batches(waiting.flatMap(\.faces)) {
            var faces = batch.filter { !gone.contains($0.photoId) }
            var purging: Set<Photo.ID> = []
            while !faces.isEmpty {
                guard !Task.isCancelled else {
                    report.isStopped = true
                    return report
                }
                do {
                    let answer = try await send(faces, PhotoChange.newId())
                    report.added += answer.added.count
                    if !answer.skipped.isEmpty {
                        Self.log.error("다른 사진의 얼굴과 id가 겹쳐 \(answer.skipped.count)개를 올리지 못했다")
                        report.skipped += answer.skipped
                    }
                    break
                } catch PhotoRepositoryError.photoNotFound(let photoId) where faces.contains(where: { $0.photoId == photoId }) {
                    gone.insert(photoId)
                    report.gone.append(photoId)
                    await mark(photoId)
                } catch PhotoRepositoryError.photoPurging(let photoIds) where faces.contains(where: { photoIds.contains($0.photoId) }) {
                    purging.formUnion(photoIds)
                } catch {
                    report.isStopped = true
                    return report
                }
                faces.removeAll { gone.contains($0.photoId) || purging.contains($0.photoId) }
            }
            for photoId in faces.filter({ lastFaceIds.contains($0.id) }).map(\.photoId) {
                await mark(photoId)
                report.sent.append(photoId)
            }
        }
        return report
    }

    private func mark(_ photoId: Photo.ID) async {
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
    var skipped: [Face.ID] = []
    /// 서버에 없는 사진. 올리지 않고 끝난 것으로 적었다.
    var gone: [Photo.ID] = []
    /// 서버에 닿지 못했거나 취소되어 남은 사진이 있다.
    var isStopped = false
}
