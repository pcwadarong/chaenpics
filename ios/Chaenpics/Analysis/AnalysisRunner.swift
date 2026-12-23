import Foundation

/// 앱이 열려 있는 동안에만 분석을 돌린다. 앞으로 오면 이어서 하고, 뒤로 가면 멈춘다.
/// 백그라운드 작업(BGProcessing)은 아직 쓰지 않는다. 몇 주 써 보고 열려 있는 동안만으로 모자라면 더한다.
@MainActor
final class AnalysisRunner {
    private let queue: AnalysisQueue
    private let photoIds: @Sendable () async throws -> [Photo.ID]
    /// 마지막으로 시작한 작업. 끝나도 남겨 두어 `finished`가 결과를 준다.
    private var task: Task<AnalysisReport?, Never>?
    private var isRunning = false

    init(queue: AnalysisQueue, photoIds: @escaping @Sendable () async throws -> [Photo.ID]) {
        self.queue = queue
        self.photoIds = photoIds
    }

    /// 휴지통 밖의 사진을 저장소가 준 순서대로 계산한다. 단위 테스트가 앱을 띄울 때는 돌리지 않는다.
    static func live(repository: any PhotoRepository, backend: AppBackend) -> AnalysisRunner? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil, !PhotoAnalyzers.all.isEmpty else { return nil }
        let images: any AnalysisImageSource = switch backend {
        case .mock: RepositoryThumbnailSource(repository: repository)
        case .http: SavedThumbnailSource(files: .standard)
        }
        let queue = AnalysisQueue(ledger: .standard(for: backend), images: images, analyzers: PhotoAnalyzers.all)
        return AnalysisRunner(queue: queue) { try await repository.allPhotos().map(\.id) }
    }

    /// 돌고 있지 않으면 시작한다. 멈춘 직전 작업이 아직 끝나지 않았으면 그것이 장부에 다 적은 뒤에 시작한다.
    func resume() {
        guard queue.hasWork else { return }
        if isRunning, let task, !task.isCancelled { return }
        let previous = task
        let queue = queue
        let photoIds = photoIds
        // 화면보다 뒤로 미룬다. 계산은 액터와 분석기 안에서 돌아 메인 액터를 쓰지 않는다.
        let next = Task.detached(priority: .background) { () -> AnalysisReport? in
            _ = await previous?.value
            guard !Task.isCancelled, let ids = try? await photoIds() else { return nil }
            return await queue.run(ids)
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
