import Foundation
import Observation

/// 앱이 열려 있는 동안에만 분석을 돌린다. 앞으로 오면 이어서 하고, 뒤로 가면 멈춘다.
/// 백그라운드 작업(BGProcessing)은 아직 쓰지 않는다. 몇 주 써 보고 열려 있는 동안만으로 모자라면 더한다.
///
/// 한 차례는 이렇게 돈다. 남은 사진이 없으면 끝나고, 다음에 앱이 앞으로 올 때 새 사진을 본다.
/// 1. 폰에 받아 둔 썸네일이 있는 사진을 계산한다. 네트워크를 쓰지 않는다.
/// 2. 받아도 될 때(`AnalysisFetchGate`) 남은 사진의 썸네일을 한 장씩 받아 계산한다. 같은 덩어리의 사진을 이어서 받아 덩어리가 빨리 끝난다.
/// 3. 받을 수 없으면(셀룰러, 오늘 받을 만큼 받음) 목록과 장부를 다시 훑지 않고 `rest`마다 받을 수 있는지만 본다. 받을 수 있게 되면 다음 차례를 돈다.
///    받을 수 있는데 이번 차례에 계산한 것이 없으면(서버에 닿지 못함) `rest`만큼 쉬고 다음 차례를 돈다.
@MainActor
final class AnalysisRunner {
    /// 이만큼 계산할 때마다 찾은 얼굴과 잰 선명도를 올린다. 2만 장을 다 계산할 때까지 기다리지 않는다.
    nonisolated static let uploadEvery = 200
    /// 이만큼 계산할 때마다 비슷한 사진을 다시 묶어 올리고, 이어서 날짜가 달라진 사본의 짝을 찾아 올린다.
    /// 비슷한 사진은 올릴 때마다 서버의 `revision`이 바뀌어 다른 기기가 목록을 다시 받으니 모아서 보낸다. 사본은 늘어난 사진만 견주지만 라이브러리를 통째로 읽어 함께 모은다.
    /// 차례가 끝날 때도 남은 것을 올린다.
    nonisolated static let similarEvery = 2_000
    /// 뒤에서 받는 썸네일 사이의 가장 짧은 간격. 한 번에 한 장만 받으니 1초에 2장을 넘지 않는다.
    /// 1만 6천 장이면 앱이 앞에 있는 시간으로 2시간 남짓이다. 스크롤과 화면의 받기가 끊기지 않게 느리게 둔다.
    nonisolated static let fetchInterval: Duration = .milliseconds(500)
    /// 하루(UTC)에 뒤에서 받는 썸네일 수. 한 장이 Worker 요청 1번, D1 읽기 1행이다. Worker 무료 한도(하루 10만 요청)의 10분의 1이다.
    /// D1에 쓰지 않아 쓰기 예산(`WriteBudget`)과 따로 센다. 예산이 다 찬 날에도 받기와 계산은 이어지고 올리기만 다음 날로 미룬다.
    nonisolated static let dailyFetchLimit = 10_000
    /// 계산할 것이 남았는데 이번 차례에 하나도 못 했을 때 쉬는 시간. 받을 수 없을 때는 이 간격으로 받을 수 있는지만 본다.
    nonisolated static let restInterval: Duration = .seconds(60)

    /// 정리 탭이 보는 남은 수.
    let progress: AnalysisProgress

    /// 뒤에서 썸네일을 받는 데 쓰는 것. 목데이터와 테스트는 없다.
    struct Fetching: Sendable {
        let fetcher: any AnalysisThumbnailFetcher
        let gate: any AnalysisFetchGate
        let allowance: DailyAllowance
        var interval: Duration = AnalysisRunner.fetchInterval

        /// 지금 한 장이라도 받을 수 있는지. 목록과 장부를 읽지 않는다.
        var canFetch: Bool { gate.allowsFetching() && allowance.remaining > 0 }
    }

    private let work: Work
    /// 마지막으로 시작한 작업. 끝나도 남겨 두어 `finished`가 결과를 준다.
    private var task: Task<AnalysisReport?, Never>?
    private var isRunning = false

    /// `rest`가 nil이면 한 차례만 돌고 끝난다. 테스트가 쓴다.
    init(
        queue: AnalysisQueue, uploader: FaceUploader? = nil, similar: SimilarUploader? = nil, blur: BlurScoreUploader? = nil,
        copies: CopyUploader? = nil, fetching: Fetching? = nil, rest: Duration? = nil,
        plan: @escaping @Sendable () async throws -> AnalysisPlan
    ) {
        let progress = AnalysisProgress()
        self.progress = progress
        work = Work(
            queue: queue, uploader: uploader, similar: similar, blur: blur, copies: copies, fetching: fetching, rest: rest, plan: plan,
            progress: progress
        )
    }

    /// UI 테스트가 앱을 띄울 때 넣는 실행 환경 값. 있으면 분석을 돌리지 않는다.
    /// 돌리면 목데이터 저장소의 읽기와 실패 횟수(`MOCK_*`)를 분석이 써 버려 화면이 기다리던 결과가 흔들린다.
    static let disabledKey = "CHAENPICS_ANALYSIS_OFF"

    /// 휴지통 밖의 사진을 계산하고, 찾은 얼굴과 잰 선명도, 비슷한 사진 묶음, 날짜가 달라진 사본의 짝을 올린다. 단위 테스트와 UI 테스트가 앱을 띄울 때는 돌리지 않는다.
    static func live(repository: any PhotoRepository, backend: AppBackend) -> AnalysisRunner? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil, environment[disabledKey] == nil else { return nil }
        let images: any AnalysisImageSource
        let fetching: Fetching?
        switch backend {
        case .mock:
            images = RepositoryThumbnailSource(repository: repository)
            fetching = nil
        case .http:
            // 서버 빌드의 저장소는 늘 `HTTPPhotoRepository`다. 받아 둔 목록에서 해시를 찾아 그 이름의 파일만 읽는다.
            let server = repository as? HTTPPhotoRepository
            images = SavedThumbnailSource(files: .standard) { await server?.contentHash(of: $0) }
            fetching = server.map {
                Fetching(
                    fetcher: $0, gate: DeviceFetchGate(),
                    allowance: DailyAllowance(key: "analysis.thumbnailFetches", limit: dailyFetchLimit)
                )
            }
        }
        let ledger = AnalysisLedger.standard(for: backend)
        // 네 가지 올리기가 하루 쓰기 예산 하나를 함께 쓴다.
        let budget = DailyAllowance(key: WriteBudget.key, limit: WriteBudget.dailyRows)
        // 모델이 없거나 열지 못하면 벡터 없이 얼굴을 올린다. 모델이 들어오면 올린 얼굴도 같은 id로 다시 올려 벡터를 채운다.
        let faceModel = CoreMLFaceEmbeddingModel.bundled()
        let queue = AnalysisQueue(ledger: ledger, images: images, analyzers: PhotoAnalyzers.all(ledger: ledger, faceModel: faceModel))
        let uploader = FaceUploader(ledger: ledger, faceModel: faceModel, budget: budget) { faces, changeId in
            try await repository.addFaces(faces, changeId: changeId)
        }
        let similar = SimilarUploader(ledger: ledger, rule: { SimilarSettings.rule() }, budget: budget) {
            try await SimilarLibrary.load(from: repository)
        } send: { upload, changeId in
            try await repository.saveSimilarGroups(upload, changeId: changeId)
        }
        // 목데이터의 썸네일은 한 색이라 잰 점수가 모두 0이다. 올리면 목데이터(library.json)에 둔 점수를 덮어 모든 사진이 흐린 사진이 된다.
        let blur = backend == .mock ? nil : BlurScoreUploader(ledger: ledger, budget: budget) { scores in try await repository.saveBlurScores(scores) }
        // 목데이터 저장소에는 사본 짝을 받을 곳이 없다. 서버 빌드에서만 찾고 올린다.
        let copies = (repository as? HTTPPhotoRepository).map { server in
            let finder = CopyFinder(ledger: ledger) { try await SimilarLibrary.load(from: repository) }
            return CopyUploader(ledger: ledger, budget: budget) { await finder.pairs() } send: { pairs in try await server.saveCopyPairs(pairs) }
        }
        return AnalysisRunner(
            queue: queue, uploader: uploader, similar: similar, blur: blur, copies: copies, fetching: fetching, rest: restInterval
        ) {
            AnalysisPlan.make(try await SimilarLibrary.load(from: repository), window: SimilarSettings.rule().window)
        }
    }

    /// 돌고 있지 않으면 시작한다. 멈춘 직전 작업이 아직 끝나지 않았으면 그것이 장부에 다 적은 뒤에 시작한다.
    func resume() {
        guard work.queue.hasWork else { return }
        if isRunning, let task, !task.isCancelled { return }
        let previous = task
        let work = work
        // 화면보다 뒤로 미룬다. 계산은 액터와 분석기 안에서 돌아 메인 액터를 쓰지 않는다.
        let next = Task.detached(priority: .background) { () -> AnalysisReport? in
            _ = await previous?.value
            return await work.run()
        }
        task = next
        isRunning = true
        Task { [weak self] in
            _ = await next.value
            if let self, self.task == next { self.isRunning = false }
        }
    }

    /// 지금 계산하던 사진에서 바로 멈춘다. 끝낸 사진은 장부에 남아 있다.
    func pause() {
        task?.cancel()
    }

    /// 마지막으로 시작한 작업이 끝날 때까지 기다려 결과를 준다. 테스트가 쓴다.
    func finished() async -> AnalysisReport? {
        await task?.value
    }
}

/// 정리 탭에 보이는 남은 수. 계산이 돌지 않는 빌드(UI 테스트)에는 없다.
@MainActor
@Observable
final class AnalysisProgress {
    /// 비슷한 사진을 찾으려고 아직 계산하지 않은 사진 수. 처음 세기 전에는 nil이다. `SimilarUploader`가 기다리는 사진과 같다.
    /// 계산은 마쳤지만 쓰기 예산이 모자라거나 서버에 닿지 못해 묶음을 올리지 못한 사진도 더한다. 정리 탭에는 아직 묶음이 없는 사진이다.
    /// 계산할 수 없다고 적은 사진(서버에 없음, 그림이 아님)과 사흘 이어서 실패해 끝난 것으로 본 계산은 넣지 않는다. 동영상과 스크린샷은 처음부터 후보가 아니다.
    var similarRemaining: Int?
}

/// 한 차례에 계산할 사진과 순서.
struct AnalysisPlan: Sendable, ExpressibleByArrayLiteral {
    /// 계산할 사진. 비슷한 사진의 덩어리가 덩어리마다 이어서 먼저, 그 밖의 사진(동영상, 스크린샷)이 뒤에 온다.
    var photoIds: [Photo.ID]
    /// 비슷한 사진을 찾는 덩어리(`SimilarPhotoFinder.sessions`). 남은 수를 세고 받을 순서를 정한다.
    var sessions: [[Photo.ID]]

    init(photoIds: [Photo.ID], sessions: [[Photo.ID]] = []) {
        self.photoIds = photoIds
        self.sessions = sessions
    }

    init(arrayLiteral photoIds: Photo.ID...) {
        self.init(photoIds: photoIds)
    }

    /// 묶는 사진(`SimilarLibrary.candidates`)을 `SimilarUploader`와 같은 덩어리로 나눈다.
    static func make(_ library: SimilarLibrary, window: TimeInterval) -> AnalysisPlan {
        let sessions = SimilarPhotoFinder.sessions(library.candidates(window: window).map { ($0.id, $0.takenAt) }, window: window)
        let inSessions = Set(sessions.joined())
        return AnalysisPlan(photoIds: Array(sessions.joined()) + library.photos.map(\.id).filter { !inSessions.contains($0) }, sessions: sessions)
    }

    /// 덩어리에 든 사진.
    var similarPhotoIds: [Photo.ID] { Array(sessions.joined()) }

    /// 받을 순서. 남은 사진이 적은 덩어리부터, 같은 덩어리의 사진을 이어서 받는다. 덩어리의 사진을 다 계산해야 묶어 올리기 때문이다(`SimilarUploader`).
    /// 덩어리 밖의 사진은 맨 뒤에 둔다.
    func fetchOrder(_ pending: [Photo.ID]) -> [Photo.ID] {
        let left = Set(pending)
        let ordered = sessions.map { $0.filter(left.contains) }.filter { !$0.isEmpty }
            .enumerated().sorted { ($0.element.count, $0.offset) < ($1.element.count, $1.offset) }
            .flatMap(\.element)
        let inSessions = Set(ordered)
        return ordered + pending.filter { !inSessions.contains($0) }
    }
}

/// 메인 액터 밖에서 도는 한 번의 작업.
private struct Work: Sendable {
    let queue: AnalysisQueue
    let uploader: FaceUploader?
    let similar: SimilarUploader?
    let blur: BlurScoreUploader?
    let copies: CopyUploader?
    let fetching: AnalysisRunner.Fetching?
    let rest: Duration?
    let plan: @Sendable () async throws -> AnalysisPlan
    let progress: AnalysisProgress

    /// 계산하고 올린 것을 세는 것.
    private struct Tally {
        var report = AnalysisReport()
        /// 이번 작업에서 다시 하지 않을 사진. 계산이 실패했거나(다음에 앱을 열 때 다시 해 본다), 받았는데 지금 읽지 못했다.
        var skipped: Set<Photo.ID> = []
        var sinceUpload = 0
        var unsentSimilar = 0
        /// 비슷한 사진을 찾으려고 남은 사진. 차례마다 한 번 장부에서 세고, 그 뒤로는 계산한 사진만 다시 본다.
        var similarLeft: Set<Photo.ID>?
        /// 계산은 마쳤지만 지난 묶음 올리기가 멈춰(쓰기 예산, 닿지 못함) 서버에 묶음이 없는 사진 수. 남은 수에 더한다.
        var similarUnsent = 0
    }

    func run() async -> AnalysisReport? {
        // 앞에서 다 올리지 못한 것부터 올린다. 사진 목록을 못 읽어도(서버가 꺼짐) 장부만으로 해 본다.
        // 비슷한 묶음이 먼저다. 소유자가 지운 사진의 덩어리를 다시 묶는 것이 그날 쓰기 예산을 얼굴과 흐림보다 먼저 쓴다.
        // 사본은 비슷한 사진 묶음에 든 두 장을 빼고 내서 비슷한 사진 다음에 올린다.
        var tally = Tally()
        await uploadSimilar(&tally)
        _ = await uploader?.upload()
        _ = await blur?.upload()
        guard !Task.isCancelled, var plan = try? await plan() else { return nil }
        while !Task.isCancelled {
            let before = tally.report.analyzed.count
            let pending = await queue.pending(plan.photoIds).filter { !tally.skipped.contains($0) }
            await count(plan, &tally)
            if pending.isEmpty { break }
            // 1. 폰에 있는 썸네일부터. 네트워크를 쓰지 않는다.
            let saved = await queue.saved(pending)
            for start in stride(from: 0, to: saved.count, by: AnalysisRunner.uploadEvery) {
                let ids = Array(saved[start..<min(start + AnalysisRunner.uploadEvery, saved.count)])
                guard await add(await queue.run(ids), of: ids, &tally) else { break }
            }
            // 2. 받아도 되면 남은 사진의 썸네일을 받으며 계산한다.
            if let fetching, !Task.isCancelled {
                let savedIds = Set(saved)
                await fetch(plan.fetchOrder(pending.filter { !savedIds.contains($0) }), with: fetching, &tally)
            }
            await flush(&tally)
            // 3. 다음 차례. 받을 수 없으면 받을 수 있을 때까지 훑지 않고 기다린다.
            guard let rest, let fetching, !Task.isCancelled else { break }
            if !fetching.canFetch {
                while !Task.isCancelled, !fetching.canFetch {
                    try? await Task.sleep(for: rest)
                }
            } else if tally.report.analyzed.count == before {
                try? await Task.sleep(for: rest)
            }
            // 그사이 사진이 들고 났을 수 있어 목록부터 다시 읽는다.
            guard !Task.isCancelled, let next = try? await self.plan() else { break }
            plan = next
        }
        tally.report.isCancelled = Task.isCancelled
        return tally.report
    }

    /// `order`의 썸네일을 한 장씩 받아 계산한다. 받으면 안 되는 때가 되거나, 오늘 받을 만큼 받았거나, 서버에 닿지 못하면 멈춘다.
    private func fetch(_ order: [Photo.ID], with fetching: AnalysisRunner.Fetching, _ tally: inout Tally) async {
        for photoId in order where !tally.skipped.contains(photoId) {
            guard !Task.isCancelled, fetching.canFetch else { return }
            let started = ContinuousClock.now
            switch await fetching.fetcher.fetchForAnalysis(photoId) {
            case .saved:
                fetching.allowance.use(1)
                let part = await queue.run([photoId])
                // 받았는데 지금 파일이 없다(그사이 캐시가 지움). 적지 않고 다음에 앱을 열 때 다시 해 본다.
                // 그림이 아닌 파일이면 `queue`가 이미 계산할 수 없다고 적었다.
                tally.skipped.formUnion(part.waiting)
                guard await add(part, of: [photoId], &tally) else { return }
            case .missing:
                fetching.allowance.use(1)
                await queue.markUnreadable(photoId)
                await settle([photoId], &tally)
            case .unknown:
                continue
            case .stopped:
                return
            }
            try? await ContinuousClock().sleep(until: started + fetching.interval)
        }
    }

    /// 계산한 결과를 더하고 남은 수를 고치고 쌓인 만큼 올린다. 취소됐으면 false다.
    private func add(_ part: AnalysisReport, of ids: [Photo.ID], _ tally: inout Tally) async -> Bool {
        tally.report.add(part)
        tally.skipped.formUnion(part.failed)
        await settle(ids, &tally)
        guard !part.isCancelled else { return false }
        // 분석기마다 한 번씩 쌓이니(얼굴, 선명도, 특징값) 사진 수로 센다.
        let photos = Set(part.analyzed).count
        tally.sinceUpload += photos
        tally.unsentSimilar += photos
        if tally.sinceUpload >= AnalysisRunner.uploadEvery {
            tally.sinceUpload = 0
            _ = await uploader?.upload()
            _ = await blur?.upload()
        }
        if tally.unsentSimilar >= AnalysisRunner.similarEvery {
            tally.unsentSimilar = 0
            await uploadSimilar(&tally)
        }
        return true
    }

    /// 비슷한 사진 묶음과 사본 짝을 올리고, 올리지 못한 사진을 남은 수에 더한다.
    private func uploadSimilar(_ tally: inout Tally) async {
        if let similar {
            // 목록을 읽지 못해 모르면 앞의 값을 둔다. 0으로 두면 남은 수 안내가 사라진다.
            if let unsent = await similar.upload().unsent { tally.similarUnsent = unsent }
            // 차례의 첫 올리기는 남은 사진을 세기 전이다. 세고 나서 함께 알린다.
            if tally.similarLeft != nil { await publish(tally) }
        }
        _ = await copies?.upload()
    }

    /// 차례가 끝날 때 쌓인 것을 올린다.
    private func flush(_ tally: inout Tally) async {
        guard !Task.isCancelled else { return }
        if tally.sinceUpload > 0 {
            tally.sinceUpload = 0
            _ = await uploader?.upload()
            _ = await blur?.upload()
        }
        if tally.unsentSimilar > 0 {
            tally.unsentSimilar = 0
            await uploadSimilar(&tally)
        }
    }

    /// 비슷한 사진을 찾으려고 남은 사진을 센다. 특징값과 선명도를 둘 다 끝내야 묶을 수 있다(`SimilarUploader`).
    /// 이번 작업에서 실패한 사진도 센다. 다음에 앱을 열 때 다시 해 보고, 사흘 이어서 실패하면 끝난 것으로 보아 빠진다(`AnalysisQueue.failureLimit`).
    private func count(_ plan: AnalysisPlan, _ tally: inout Tally) async {
        tally.similarLeft = Set(await queue.pending(plan.similarPhotoIds, steps: similarSteps))
        await publish(tally)
    }

    /// 방금 계산하거나 적은 사진만 장부에서 다시 보고 남은 수를 고친다. 한 장마다 장부를 통째로 읽지 않는다.
    private func settle(_ ids: [Photo.ID], _ tally: inout Tally) async {
        guard let similarLeft = tally.similarLeft else { return }
        let counted = ids.filter(similarLeft.contains)
        guard !counted.isEmpty else { return }
        let left = Set(await queue.pending(counted, steps: similarSteps))
        tally.similarLeft = similarLeft.subtracting(counted.filter { !left.contains($0) })
        await publish(tally)
    }

    private var similarSteps: Set<String> {
        queue.readySteps.intersection([FeaturePrintAnalyzer.step, SharpnessAnalyzer.step])
    }

    /// 계산할 사진과, 계산은 마쳤지만 묶음을 올리지 못한 사진. 정리 탭에서는 둘 다 아직 묶음이 보이지 않는 사진이다.
    private func publish(_ tally: Tally) async {
        let left = (tally.similarLeft?.count ?? 0) + tally.similarUnsent
        await MainActor.run { progress.similarRemaining = left }
    }
}
