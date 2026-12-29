import Foundation

extension HTTPPhotoRepository {
    /// 폰이 찾은 사본 짝을 더한다(`POST /copy-pairs`). 서버는 더하기만 해서 같은 짝을 다시 보내도 줄이 늘지 않는다.
    /// 없는 사진(완전히 지운 사진)의 짝은 건너뛰고 `skippedPhotoIds`로 준다. 휴지통 사진의 짝은 받아 두고 읽을 때 뺀다.
    /// `saveBlurScores`처럼 분석이 보내는 것이라 `ChangeSender`의 줄에 서지 않고, 다시 보내는 건 `CopyUploader`가 장부를 보고 한다.
    /// 서버가 `revision`을 바꾸지 않아 `confirmCurrent`와 `whileWriting`을 거치지 않는다.
    /// 짝이 비었거나, 1,000개를 넘거나, 방법 번호가 섞였거나, 같은 짝이 두 번 있으면 보내지 않고 `invalidRequest`다.
    func saveCopyPairs(_ pairs: [CopyPair]) async throws -> SavedCopyPairs {
        guard let method = pairs.first?.method, pairs.count <= CopyUploader.maxPairs, pairs.allSatisfy({ $0.method == method }),
              Set(pairs.map { [$0.photoA, $0.photoB] }).count == pairs.count
        else { throw PhotoRepositoryError.invalidRequest }
        let body = try APIClient.encoder.encode(
            // 거리는 1 - 상관이라 소수점 끝에서 0보다 조금 작게 나올 수 있다. 서버는 0 이상만 받는다.
            CopyPairsBody(method: method, pairs: pairs.map { .init(photoIds: [$0.photoA, $0.photoB], distance: max(0, $0.distance)) })
        )
        let (status, data) = try await client.exchange(.post, "/copy-pairs", body: body, timeout: ChangeSender.writeTimeout)
        return try APIClient.decode(status: status, data: data)
    }
}

private struct CopyPairsBody: Encodable {
    struct Pair: Encodable {
        let photoIds: [Photo.ID]
        let distance: Double
    }

    let method: Int
    let pairs: [Pair]
}
