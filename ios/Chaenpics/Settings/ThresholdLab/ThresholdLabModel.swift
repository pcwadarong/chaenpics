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
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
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
        let data: Data? = await withCheckedContinuation { continuation in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                continuation.resume(returning: data)
            }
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
        let work = Task.detached(priority: .userInitiated) { [self] in
            await ThresholdLabCalculation.run(recent, photos: photos, faceModel: faceModel) { done in
                await progress(done, of: total)
            }
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled else {
            phase = .idle
            return
        }
        faceBoxes = result.faceBoxes
        for kind in ThresholdLabKind.allCases {
            let pairs = kind == .similar
                ? ThresholdLab.similarPairs(result.photos, upper: kind.bins.upper)
                : ThresholdLab.facePairs(result.faces, upper: kind.bins.upper)
            queues[kind] = ThresholdLab.sample(pairs, bins: kind.bins, answered: Set((answers[kind] ?? []).map(\.pair.key)))
        }
        phase = .computed
    }

    private func progress(_ done: Int, of total: Int) {
        phase = .computing(done: done, total: total)
    }

    /// 지금 쌍의 답을 저장하고 다음 쌍으로 넘어간다. 저장하지 못하면 그 쌍에 머문다.
    func answer(same: Bool) async {
        guard !isSaving, let pair = current else { return }
        isSaving = true
        defer { isSaving = false }
        let answer = ThresholdLabAnswer(pair: pair, same: same)
        do {
            try await store.save(answer, kind: kind)
            saveError = nil
            answers[kind, default: []].append(answer)
            queues[kind]?.removeFirst()
        } catch {
            saveError = "답을 저장하지 못했어요. 다시 눌러 주세요"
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
