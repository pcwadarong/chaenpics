#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import Observation
import Photos

/// 사진 앱의 최근 사진. 앱이 계산에 쓰는 것과 같은 긴 변 512px로 읽는다(`AnalysisImageSource`).
/// Debug 빌드는 목데이터라 앱 안에 실제 사진이 없어서 사진 앱에서 바로 읽는다. 읽기만 하고 파일로 남기지 않는다.
struct ThresholdLabPhotos: Sendable {
    /// 한 번에 계산할 장 수. 폰에서 1분 안쪽이고, 연사와 같은 사람의 얼굴이 충분히 들어올 만큼이다.
    static let limit = 500

    func access() async -> LibraryAccess { await PhotoKitLibrary().requestAccess() }

    /// 최근에 찍은 사진(동영상 빼고)의 id와 찍은 때. 새것부터다.
    func recent(limit: Int = limit) -> [(id: String, takenAt: Date)] {
        let options = PHFetchOptions()
        options.includeAssetSourceTypes = [.typeUserLibrary]
        // 앱은 스크린샷을 묶지 않는다(PLAN). 앱이 견주지 않는 쌍이 섞이면 거리 분포가 달라져 뺀다.
        options.predicate = NSPredicate(
            format: "mediaType == %d AND (mediaSubtypes & %d) == 0",
            PHAssetMediaType.image.rawValue, PHAssetMediaSubtype.photoScreenshot.rawValue
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = limit
        var photos: [(id: String, takenAt: Date)] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            photos.append((asset.localIdentifier, asset.creationDate ?? .distantPast))
        }
        return photos
    }

    /// 긴 변 512px, 똑바로 세운 사진. 읽지 못하면 nil이다.
    /// iCloud에만 있는 사진은 Apple에서 받아 온다(우리 서버와는 상관없다).
    func image(_ id: String) async -> CGImage? {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        let request = ThresholdLabImageRequest()
        let data: Data? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                request.start(continuation) {
                    PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                        request.finish(data)
                    }
                }
            }
        } onCancel: {
            request.cancel()
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: ThumbnailSize.small.maxEdge,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary)
    }
}

/// 사진 앱에 한 번 보낸 요청. 화면을 닫으면 iCloud에서 받던 것도 멈춘다.
/// 취소했을 때 사진 앱이 결과를 다시 부르는지 문서에 없어서, 먼저 오는 쪽 하나로만 끝낸다.
private final class ThresholdLabImageRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data?, Never>?
    private var id: PHImageRequestID?
    private var isCancelled = false

    func start(_ continuation: CheckedContinuation<Data?, Never>, request: () -> PHImageRequestID) {
        lock.lock()
        guard !isCancelled else {
            lock.unlock()
            continuation.resume(returning: nil)
            return
        }
        self.continuation = continuation
        lock.unlock()
        let id = request()
        lock.withLock { self.id = id }
    }

    func finish(_ data: Data?) {
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.resume(returning: data)
    }

    func cancel() {
        let (continuation, id) = lock.withLock {
            isCancelled = true
            defer { self.continuation = nil }
            return (self.continuation, self.id)
        }
        if let id { PHImageManager.default().cancelImageRequest(id) }
        continuation?.resume(returning: nil)
    }
}

/// 기준값 실험실 화면의 상태. 계산은 메인 액터 밖에서 하고, 답은 하나씩 바로 저장한다.
@MainActor @Observable
final class ThresholdLabModel {
    enum Phase: Equatable {
        case idle
        case computing(done: Int, total: Int)
        case computed
        case denied
    }

    var kind = ThresholdLabKind.similar
    private(set) var phase = Phase.idle
    /// 아직 답하지 않은, 보여줄 쌍. 맨 앞이 지금 쌍이다.
    private(set) var queues: [ThresholdLabKind: [ThresholdLabPair]] = [:]
    private(set) var answers: [ThresholdLabKind: [ThresholdLabAnswer]] = [:]
    /// 얼굴 쌍을 잘라 보여줄 위치. 계산할 때만 알고 저장하지 않는다.
    private(set) var faceBoxes: [ThresholdLabItem: FaceBox] = [:]
    private(set) var saveError: String?
    private(set) var isSaving = false
    /// 이번에 연 화면에서 마지막으로 고른 답. "방금 답 취소"로 하나만 되돌린다.
    private(set) var lastAnswers: [ThresholdLabKind: ThresholdLabAnswer] = [:]

    let photos: ThresholdLabPhotos
    let store: ThresholdLabStore
    /// 얼굴 벡터 모델. 라이선스 때문에 레포에 없어 없는 빌드가 많다(docs/FACE_MODEL.md).
    let faceModel: (any FaceEmbeddingModel)?

    init(
        photos: ThresholdLabPhotos = ThresholdLabPhotos(), store: ThresholdLabStore = .standard,
        faceModel: (any FaceEmbeddingModel)? = CoreMLFaceEmbeddingModel.bundled()
    ) {
        self.photos = photos
        self.store = store
        self.faceModel = faceModel
    }

    var current: ThresholdLabPair? { queues[kind]?.first }
    var remaining: Int { queues[kind]?.count ?? 0 }
    var currentAnswers: [ThresholdLabAnswer] { answers[kind] ?? [] }

    func loadAnswers() async {
        for kind in ThresholdLabKind.allCases {
            do {
                answers[kind] = try await store.answers(kind)
            } catch {
                saveError = "전에 고른 답을 읽지 못했어요"
            }
        }
    }

    private var computeTask: Task<Void, Never>?

    /// 사진 앱의 최근 사진으로 거리를 재고 칸마다 쌍을 고른다. 사진은 화면에 띄울 때 다시 읽는다.
    func compute() {
        guard computeTask == nil else { return }
        computeTask = Task {
            await run()
            computeTask = nil
        }
    }

    /// 화면을 닫으면 부른다. 남은 사진을 더 읽지 않고, 다음에 열 때 처음부터 계산한다.
    func stop() {
        computeTask?.cancel()
    }

    private func run() async {
        phase = .computing(done: 0, total: 0)
        guard await photos.access().canRead else {
            phase = .denied
            return
        }
        let recent = photos.recent()
        phase = .computing(done: 0, total: recent.count)
        let (photos, faceModel, total) = (photos, faceModel, recent.count)
        let answered = answers.mapValues { Set($0.map(\.pair.key)) }
        let work = Task.detached(priority: .userInitiated) { [self] in
            let result = await ThresholdLabCalculation.run(recent, photos: photos, faceModel: faceModel) { done in
                await progress(done, of: total)
            }
            // 얼굴 쌍은 얼굴 수의 제곱이라(얼굴 1,000개면 50만 쌍) 메인 액터 밖에서 만든다.
            let queues = Dictionary(uniqueKeysWithValues: ThresholdLabKind.allCases.map { kind in
                let pairs = kind == .similar
                    ? ThresholdLab.similarPairs(result.photos, upper: kind.bins.upper)
                    : ThresholdLab.facePairs(result.faces, upper: kind.bins.upper)
                return (kind, ThresholdLab.sample(pairs, bins: kind.bins, answered: answered[kind] ?? []))
            })
            return (queues, result.faceBoxes)
        }
        let (queues, faceBoxes) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else {
            phase = .idle
            return
        }
        prepare(queues, faceBoxes: faceBoxes)
    }

    /// 계산을 마친 쌍을 받는다. 테스트는 손으로 만든 쌍을 넣는다.
    func prepare(_ queues: [ThresholdLabKind: [ThresholdLabPair]], faceBoxes: [ThresholdLabItem: FaceBox] = [:]) {
        self.queues = queues
        self.faceBoxes = faceBoxes
        phase = .computed
    }

    private func progress(_ done: Int, of total: Int) {
        phase = .computing(done: done, total: total)
    }

    /// 지금 쌍의 답을 저장하고 다음 쌍으로 넘어간다. 저장하지 못하면 그 쌍에 머문다.
    /// 저장하는 동안 종류를 바꿔도 누른 종류에 적도록 처음에 종류를 잡아 둔다.
    func answer(same: Bool) async {
        let kind = kind
        guard !isSaving, let pair = queues[kind]?.first else { return }
        isSaving = true
        defer { isSaving = false }
        let answer = ThresholdLabAnswer(pair: pair, same: same)
        do {
            try await store.save(answer, kind: kind)
            saveError = nil
            answers[kind, default: []].append(answer)
            lastAnswers[kind] = answer
            if queues[kind]?.first == pair { queues[kind]?.removeFirst() }
        } catch {
            saveError = "답을 저장하지 못했어요. 다시 눌러 주세요"
        }
    }

    /// 방금 고른 답을 지우고 그 쌍을 다시 맨 앞에 둔다. 먼 쌍에 잘못 누른 "같다"는 추천값을 조용히 끌어올린다.
    func undoLastAnswer() async {
        let kind = kind
        guard !isSaving, let last = lastAnswers[kind] else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await store.remove(last.pair, kind: kind)
            saveError = nil
            lastAnswers[kind] = nil
            if let index = answers[kind]?.lastIndex(of: last) { answers[kind]?.remove(at: index) }
            queues[kind, default: []].insert(last.pair, at: 0)
        } catch {
            saveError = "답을 취소하지 못했어요. 다시 눌러 주세요"
        }
    }

    var report: String { ThresholdLab.report(kind: kind, answers: currentAnswers) }
}

/// 메인 액터 밖에서 한 장씩 계산한다. 앱과 같은 계산(`FeaturePrintAnalyzer`, `FaceDetectAnalyzer`, `FaceEmbeddingAnalyzer`)을 쓴다.
enum ThresholdLabCalculation {
    struct Result: Sendable {
        var photos: [(item: ThresholdLabItem, takenAt: Date, vector: [Float])] = []
        var faces: [(item: ThresholdLabItem, vector: [Double])] = []
        var faceBoxes: [ThresholdLabItem: FaceBox] = [:]
    }

    static func run(
        _ recent: [(id: String, takenAt: Date)], photos: ThresholdLabPhotos, faceModel: (any FaceEmbeddingModel)?,
        progress: @Sendable (Int) async -> Void
    ) async -> Result {
        var result = Result()
        let model = faceModel.flatMap { $0.isReady ? $0 : nil }
        for (index, photo) in recent.enumerated() {
            if Task.isCancelled { break }
            // 사진 하나를 못 읽거나 계산하지 못하면 그 사진만 빼고 잇는다.
            if let image = await photos.image(photo.id) {
                let item = ThresholdLabItem(assetId: photo.id)
                if let observation = try? FeaturePrintAnalyzer.featurePrint(of: image),
                   let vector = FeaturePrintAnalyzer.vector(of: observation) {
                    result.photos.append((item, photo.takenAt, vector))
                }
                if let model, let found = try? await FaceDetectAnalyzer().analyze(image, photoId: photo.id),
                   let boxes = try? APIClient.decoder.decode([FaceBox].self, from: found),
                   let vectors = try? FaceEmbeddingAnalyzer.vectors(of: boxes, in: image, model: model) {
                    for (face, vector) in vectors.enumerated() where !vector.embedding.isEmpty {
                        let faceItem = ThresholdLabItem(assetId: photo.id, face: face)
                        result.faces.append((faceItem, vector.embedding))
                        result.faceBoxes[faceItem] = vector.bbox
                    }
                }
            }
            await progress(index + 1)
        }
        return result
    }
}
#endif
