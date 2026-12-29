import CryptoKit
import Foundation
import os

/// 폰이 찾은 사본 짝(`CopyFinder`)을 서버에 올린다(`POST /copy-pairs`). 두 사진 id, 거리, 방법 번호만 보낸다. 사진과 격자, 특징값은 폰 밖으로 나가지 않는다.
///
/// - 짝은 묶음(모두가 서로 짝인 사진, 10장까지)마다 통째로 한 요청에 담는다. 서버는 짝을 이어 묶음으로 보여 주어서,
///   묶음이 두 요청에 걸쳐 뒤 요청이 실패하면 정리 탭에 반쪽 묶음이 보인다. 한 요청은 짝 1,000개까지다(서버의 `MAX_PAIRS`).
/// - 올린 묶음은 그 사진들을 장부에 `sentStep`으로, 묶음의 짝 목록 해시와 함께 적는다. 사진이 들고 나 묶음이 바뀌면 그 묶음만 다시 올린다.
///   서버는 더하기만 해서 같은 짝을 다시 보내도 줄이 늘지 않는다. 방법 번호가 바뀌면 버전이 달라져 모든 묶음을 다시 올린다.
/// - 모든 묶음을 올리면 그 방법 번호를 장부에 적는다(`uploadedMethod`). 정리 탭은 이 번호를 `min_method`로 읽어 옛 번호의 짝을 치운다.
/// - 서버에 닿지 못하거나 서버가 아직 이 주소를 모르면(404 `route_not_found`, 배포 전) 그 자리에서 멈추고, 다음 분석 차례에 이어서 한다.
///   거절한 요청(400, 413)은 적지 않고 넘어가 뒤의 묶음이 막히지 않게 한다. 한 차례에 같은 요청을 두 번 보내지 않는다.
/// - 하루 쓰기 예산(`WriteBudget`)을 얼굴, 흐림, 비슷한 묶음과 함께 쓴다. 모자라면 그 자리에서 멈추고 다음 날 이어서 한다.
///   묶음은 요청 단위로 확인해 반쪽으로 올라가지 않는다. 비슷한 묶음의 몫은 쓰지 않는다. 거절된 요청은 돌려받고, 답을 못 받은 요청은 쓴 것으로 둔다.
/// - 장 수를 확인받지 않는다. 폰이 계산한 값이고 사진의 값을 바꾸지 않는다(`api/README.md` "사본 짝", 흐림 점수와 같다).
actor CopyUploader {
    static let sentStep = "copy.sent"
    /// 다 올린 방법 번호를 적는 줄. 사진이 아니라 라이브러리 하나에 한 줄이라, 사진 id가 될 수 없는 빈 글자를 id 자리에 둔다.
    /// 장부에 두어서 다른 서버로 바꾸거나 다시 설치해 장부가 지워지면 함께 지워진다.
    static let uploadedStep = "copy.uploaded"
    private static let libraryRow = ""
    /// 서버가 한 요청에 받는 짝 수.
    static let maxPairs = 1_000

    private static let log = Logger(subsystem: "com.chaenpics", category: "CopyUploader")

    private let ledger: AnalysisLedger
    private let method: Int?
    private let maxPairs: Int
    private let budget: DailyAllowance?
    private let pairs: @Sendable () async -> [CopyPair]?
    private let send: @Sendable (_ pairs: [CopyPair]) async throws -> SavedCopyPairs

    /// `method`가 nil이면(표에 없는 기준) 아무것도 올리지 않는다. 찾는 쪽도 짝을 내지 않는다(`CopyFinder.pairs`).
    init(
        ledger: AnalysisLedger, method: Int? = CopyRule.standard.method, maxPairs: Int = maxPairs, budget: DailyAllowance? = nil,
        pairs: @escaping @Sendable () async -> [CopyPair]?,
        send: @escaping @Sendable (_ pairs: [CopyPair]) async throws -> SavedCopyPairs
    ) {
        self.ledger = ledger
        self.method = method
        self.maxPairs = maxPairs
        self.budget = budget
        self.pairs = pairs
        self.send = send
    }

    /// 짝을 찾고 올리지 않은 묶음을 모두 올린다. 서버에 닿지 못하거나 취소되면 그 자리에서 멈춘다.
    func upload() async -> CopyUploadReport {
        var report = CopyUploadReport()
        guard let method, let found = await pairs(), !Task.isCancelled else {
            report.isStopped = true
            return report
        }
        let version = Self.version(method)
        let sent = await ledger.results(step: Self.sentStep, version: version)
        var pending = Pending()
        for group in Self.groups(found) {
            let hash = Self.hash(group.pairs)
            guard group.photoIds.contains(where: { sent[$0] != hash }) else { continue }
            if pending.pairs.count + group.pairs.count > maxPairs {
                guard await deliver(&pending, version: version, &report) else { return report }
            }
            pending.pairs += group.pairs
            for id in group.photoIds { pending.hashes[id] = hash }
        }
        if !pending.pairs.isEmpty, !(await deliver(&pending, version: version, &report)) { return report }
        // 거절된 묶음이 남았으면 다 올린 것이 아니다. 다음에 다시 해 본다.
        if report.rejected == 0 { await markUploaded(method) }
        return report
    }

    /// 다 올린 방법 번호. 정리 탭이 `GET /copy-groups?min_method=`로 읽는다. 다 올린 적이 없으면 1이라 모든 번호의 짝을 읽는다.
    static func uploadedMethod(in ledger: AnalysisLedger) async -> Int {
        guard let data = await ledger.result(for: libraryRow, step: uploadedStep, version: uploadedVersion),
              let method = Int(String(decoding: data, as: UTF8.self)), method >= 1 else { return 1 }
        return method
    }

    private static let uploadedVersion = "1"

    private func markUploaded(_ method: Int) async {
        // 번호는 늘기만 한다. 옛 앱이 옛 번호로 다 올렸다고 적어도 읽는 번호를 내리지 않는다.
        guard await Self.uploadedMethod(in: ledger) < method else { return }
        do {
            try await ledger.record(Self.libraryRow, step: Self.uploadedStep, version: Self.uploadedVersion, result: Data(String(method).utf8))
        } catch {
            // 다음에 다 올린 것을 다시 확인하고 적는다. 그때까지 정리 탭은 옛 번호까지 읽는다.
            Self.log.error("다 올린 사본 방법 번호를 장부에 적지 못했다")
        }
    }

    /// 장부의 버전. 방법 번호가 바뀌면 모든 묶음을 다시 올린다.
    static func version(_ method: Int) -> String { "m\(method)" }

    /// 묶음 하나의 짝 목록. 사진이 들거나 나면 달라진다.
    static func hash(_ pairs: [CopyPair]) -> Data {
        Data(SHA256.hash(data: Data(pairs.map { "\($0.photoA) \($0.photoB)" }.sorted().joined(separator: "\n").utf8)))
    }

    /// 짝으로 이어진 사진끼리 묶는다. `CopyFinder.pairs`는 묶음끼리 사진을 나누지 않아 이어진 사진이 곧 한 묶음이다.
    /// 첫 사진 id 순이고 묶음 안의 짝도 id 순이다.
    static func groups(_ pairs: [CopyPair]) -> [(photoIds: [Photo.ID], pairs: [CopyPair])] {
        var parent: [Photo.ID: Photo.ID] = [:]
        func root(_ id: Photo.ID) -> Photo.ID {
            var at = id
            while let up = parent[at], up != at { at = up }
            return at
        }
        for pair in pairs {
            for id in [pair.photoA, pair.photoB] where parent[id] == nil { parent[id] = id }
            let a = root(pair.photoA), b = root(pair.photoB)
            if a != b { parent[max(a, b)] = min(a, b) }
        }
        return Dictionary(grouping: pairs) { root($0.photoA) }.values
            .map { group in
                let sorted = group.sorted { ($0.photoA, $0.photoB) < ($1.photoA, $1.photoB) }
                return (photoIds: Array(Set(sorted.flatMap { [$0.photoA, $0.photoB] })).sorted(), pairs: sorted)
            }
            .sorted { $0.photoIds[0] < $1.photoIds[0] }
    }

    /// 다음 요청에 담을 것.
    private struct Pending {
        var pairs: [CopyPair] = []
        var hashes: [Photo.ID: Data] = [:]
    }

    /// 요청 하나를 보내고 비운다. 멈춰야 하면(닿지 못함, 서버가 주소를 모름, 취소, 오늘 예산이 모자람) false다.
    private func deliver(_ pending: inout Pending, version: String, _ report: inout CopyUploadReport) async -> Bool {
        defer { pending = Pending() }
        guard !Task.isCancelled else {
            report.isStopped = true
            return false
        }
        guard let ticket = WriteBudget.take(budget, WriteBudget.copies(pending.pairs.count), keeping: WriteBudget.similarReserve) else {
            report.isDeferred = true
            return false
        }
        do {
            let saved = try await send(pending.pairs)
            report.sentPairs += pending.pairs.count
            // 없는 사진(완전히 지운 사진)의 짝은 서버가 건너뛴다. 그 사진은 돌아오지 않으니 올린 것으로 적는다.
            report.skipped += saved.skippedPhotoIds
            await mark(pending, version: version)
            return true
        } catch let error where FaceUploader.isRejection(error) {
            // 앱이 서버의 규칙과 다른 요청을 만들었다. 적지 않아 다음 차례에 다시 해 보고, 뒤의 묶음이 막히지 않게 넘어간다.
            budget?.giveBack(ticket)
            let count = pending.pairs.count
            Self.log.error("서버가 사본 짝 \(count)개를 거절했다: \(String(describing: error))")
            report.rejected += count
            return true
        } catch APIError.server(404, "route_not_found") {
            // 서버가 아직 사본 짝을 모른다(배포 전). 다음 차례에 다시 해 본다.
            budget?.giveBack(ticket)
            Self.log.info("서버가 아직 사본 짝을 받지 않는다")
            report.isStopped = true
            return false
        } catch {
            // 서버에 닿지 못했다. 다음 차례에 처음부터 다시 찾고 남은 묶음을 올린다.
            if WriteBudget.wroteNothing(error) { budget?.giveBack(ticket) }
            report.isStopped = true
            return false
        }
    }

    private func mark(_ pending: Pending, version: String) async {
        do {
            for (hash, ids) in Dictionary(grouping: pending.hashes.keys, by: { pending.hashes[$0]! }) {
                try await ledger.record(ids.sorted(), step: Self.sentStep, version: version, result: hash)
            }
        } catch {
            // 다음에 같은 묶음을 또 올린다. 서버는 이미 있는 짝을 그대로 둔다.
            Self.log.error("올린 사본 짝 \(pending.pairs.count)개를 장부에 적지 못했다")
        }
    }
}

/// `POST /copy-pairs`의 답.
struct SavedCopyPairs: Equatable, Sendable, Decodable {
    /// 서버가 더하거나 고친 짝 수.
    var written: Int
    /// 서버에 없어(완전히 지운 사진) 건너뛴 사진.
    var skippedPhotoIds: [Photo.ID]
}

/// 한 번 올린 결과. 테스트가 본다.
struct CopyUploadReport: Equatable, Sendable {
    /// 서버가 받은 요청의 짝 수.
    var sentPairs = 0
    /// 서버에 없어 건너뛴 사진.
    var skipped: [Photo.ID] = []
    /// 서버가 거절한 요청의 짝 수.
    var rejected = 0
    /// 짝을 찾지 못했거나, 서버에 닿지 못했거나, 서버가 주소를 모르거나, 취소되어 남은 묶음이 있다.
    var isStopped = false
    /// 오늘 쓰기 예산이 모자라 남은 묶음이 있다.
    var isDeferred = false
}
