import Foundation

/// 앱이 열려 있는 동안에만 분석을 돌린다. 앞으로 오면 이어서 하고, 뒤로 가면 멈춘다.
/// 백그라운드 작업(BGProcessing)은 아직 쓰지 않는다. 몇 주 써 보고 열려 있는 동안만으로 모자라면 더한다.
@MainActor
final class AnalysisRunner {
    /// 이만큼 계산할 때마다 찾은 얼굴과 잰 선명도를 올린다. 2만 장을 다 계산할 때까지 기다리지 않는다.
    static let uploadEvery = 200
    /// 이만큼 계산할 때마다 비슷한 사진을 다시 묶어 올린다. 올릴 때마다 서버의 `revision`이 바뀌어 다른 기기가 목록을 다시 받으니 모아서 보낸다.
    static let similarEvery = 2_000

    private let queue: AnalysisQueue
    private let uploader: FaceUploader?
    private let similar: SimilarUploader?
    private let blur: BlurScoreUploader?
    private let photoIds: @Sendable () async throws -> [Photo.ID]
    /// 마지막으로 시작한 작업. 끝나도 남겨 두어 `finished`가 결과를 준다.
    private var task: Task<AnalysisReport?, Never>?
    private var isRunning = false

    init(
        queue: AnalysisQueue, uploader: FaceUploader? = nil, similar: SimilarUploader? = nil, blur: BlurScoreUploader? = nil,
        photoIds: @escaping @Sendable () async throws -> [Photo.ID]
    ) {
        self.queue = queue
        self.uploader = uploader
        self.similar = similar
        self.blur = blur
        self.photoIds = photoIds
    }

    /// UI 테스트가 앱을 띄울 때 넣는 실행 환경 값. 있으면 분석을 돌리지 않는다.
    /// 돌리면 목데이터 저장소의 읽기와 실패 횟수(`MOCK_*`)를 분석이 써 버려 화면이 기다리던 결과가 흔들린다.
    static let disabledKey = "CHAENPICS_ANALYSIS_OFF"

    /// 휴지통 밖의 사진을 저장소가 준 순서대로 계산하고, 찾은 얼굴과 잰 선명도, 비슷한 사진 묶음을 올린다. 단위 테스트와 UI 테스트가 앱을 띄울 때는 돌리지 않는다.
    static func live(repository: any PhotoRepository, backend: AppBackend) -> AnalysisRunner? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["XCTestConfigurationFilePath"] == nil, environment[disabledKey] == nil else { return nil }
        let images: any AnalysisImageSource = switch backend {
        case .mock: RepositoryThumbnailSource(repository: repository)
        // 서버 빌드의 저장소는 늘 `HTTPPhotoRepository`다. 받아 둔 목록에서 해시를 찾아 그 이름의 파일만 읽는다.
        case .http: SavedThumbnailSource(files: .standard) { await (repository as? HTTPPhotoRepository)?.contentHash(of: $0) }
        }
        let ledger = AnalysisLedger.standard(for: backend)
        // 모델이 없거나 열지 못하면 벡터 없이 얼굴을 올린다. 모델이 들어오면 올린 얼굴도 같은 id로 다시 올려 벡터를 채운다.
        let faceModel = CoreMLFaceEmbeddingModel.bundled()
        let queue = AnalysisQueue(ledger: ledger, images: images, analyzers: PhotoAnalyzers.all(ledger: ledger, faceModel: faceModel))
        let uploader = FaceUploader(ledger: ledger, faceModel: faceModel) {
            faces, changeId in try await repository.addFaces(faces, changeId: changeId)
        }
        let similar = SimilarUploader(ledger: ledger, rule: { SimilarSettings.rule() }) {
            try await SimilarLibrary.load(from: repository)
        } send: { upload, changeId in
            try await repository.saveSimilarGroups(upload, changeId: changeId)
        }
        // 목데이터의 썸네일은 한 색이라 잰 점수가 모두 0이다. 올리면 목데이터(library.json)에 둔 점수를 덮어 모든 사진이 흐린 사진이 된다.
        let blur = backend == .mock ? nil : BlurScoreUploader(ledger: ledger) { scores in try await repository.saveBlurScores(scores) }
        return AnalysisRunner(queue: queue, uploader: uploader, similar: similar, blur: blur) { try await repository.allPhotos().map(\.id) }
    }

    /// 돌고 있지 않으면 시작한다. 멈춘 직전 작업이 아직 끝나지 않았으면 그것이 장부에 다 적은 뒤에 시작한다.
    func resume() {
        guard queue.hasWork else { return }
        if isRunning, let task, !task.isCancelled { return }
        let previous = task
        let queue = queue
        let uploader = uploader
        let similar = similar
        let blur = blur
        let photoIds = photoIds
        let every = Self.uploadEvery
        let similarEvery = Self.similarEvery
        // 화면보다 뒤로 미룬다. 계산은 액터와 분석기 안에서 돌아 메인 액터를 쓰지 않는다.
        let next = Task.detached(priority: .background) { () -> AnalysisReport? in
            _ = await previous?.value
            // 앞에서 네트워크가 없어 남긴 얼굴부터 올린다. 사진 목록을 못 읽어도(서버가 꺼짐) 장부만으로 해 본다.
            _ = await uploader?.upload()
            _ = await blur?.upload()
            // 지난번에 다 올리지 못한 묶음과, 기준값을 바꿔 다시 묶을 덩어리도 먼저 올린다.
            _ = await similar?.upload()
            guard !Task.isCancelled, let ids = try? await photoIds() else { return nil }
            var report = AnalysisReport()
            var unsent = 0
            for start in stride(from: 0, to: ids.count, by: every) {
                let part = await queue.run(Array(ids[start..<min(start + every, ids.count)]))
                report.add(part)
                if part.isCancelled { break }
                if !part.analyzed.isEmpty {
                    _ = await uploader?.upload()
                    _ = await blur?.upload()
                }
                // 분석기마다 한 번씩 쌓이니(얼굴, 선명도, 특징값) 사진 수로 센다.
                unsent += Set(part.analyzed).count
                if unsent >= similarEvery {
                    unsent = 0
                    _ = await similar?.upload()
                }
            }
            if unsent > 0, !Task.isCancelled { _ = await similar?.upload() }
            report.isCancelled = Task.isCancelled
            return report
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
