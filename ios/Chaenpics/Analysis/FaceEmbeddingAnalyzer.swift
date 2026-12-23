import CoreGraphics
import CoreML
import Foundation
import os
import Vision

/// 정렬한 얼굴 하나로 벡터를 내는 모델. 진짜는 `CoreMLFaceEmbeddingModel`이고, 테스트는 가짜를 넣는다.
protocol FaceEmbeddingModel: Sendable {
    /// 장부의 버전에 들어간다. 다른 모델의 벡터는 거리를 비교할 수 없어서, 바뀌면 모든 얼굴을 다시 계산한다.
    var name: String { get }
    /// `FaceAlignment.tensor`가 만든 값([3, 112, 112])으로 벡터를 낸다. 길이는 맞추지 않아도 된다.
    func embedding(of face: [Float]) throws -> [Float]
    /// 쓸 수 있는지. false면 분석과 올리기가 모델이 없는 것과 같은 길로 간다(벡터 계산을 건너뛰고 얼굴은 `[]`로 올린다).
    var isReady: Bool { get }
}

extension FaceEmbeddingModel {
    var isReady: Bool { true }
}

/// 얼굴마다 벡터를 만든다. 얼굴 위치는 다시 찾지 않고 `FaceDetectAnalyzer`가 장부에 남긴 것을 그 순서대로 읽는다.
/// 서버의 얼굴 id가 그 순서의 순번이라(`FaceDetectAnalyzer.faceId`), 다시 찾아 순서나 개수가 달라지면 다른 얼굴의 id에 벡터가 붙는다.
/// 그래서 장부에 벡터를 위치와 함께 남기고, 올릴 때(`FaceUploader`) 위치가 같은지 다시 본다.
///
/// 같은 사진의 얼굴 찾기가 먼저 끝나 있어야 한다. `AnalysisQueue`는 분석기를 넣은 순서대로 돌려 얼굴 찾기를 앞에 둔다.
struct FaceEmbeddingAnalyzer: PhotoAnalyzer {
    static let step = "faces.vector"
    /// 벡터를 담는 자릿수. 길이 1인 512차원 벡터에서 소수 넷째 자리로 줄여도 코사인 거리는 0.0001 안쪽으로만 달라진다.
    /// 그대로 두면 얼굴 하나가 서버에 10KB쯤이라, 수만 개면 D1 용량을 먼저 채운다.
    static let decimals = 10_000.0

    let model: any FaceEmbeddingModel
    let ledger: AnalysisLedger

    var step: String { Self.step }
    var version: String { Self.version(model: model.name) }
    var isReady: Bool { model.isReady }

    /// 얼굴 찾기의 버전을 품는다. 얼굴 찾기가 바뀌면 위치도 바뀌어 벡터를 다시 계산한다. 끝의 숫자는 정렬 방법의 버전이다.
    static func version(model: String) -> String { "\(FaceDetectAnalyzer.version)+\(model)-1" }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        try Task.checkCancellation()
        guard let found = await ledger.result(for: photoId, step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version),
              let boxes = try? APIClient.decoder.decode([FaceBox].self, from: found)
        else { throw FaceEmbeddingError.facesNotFound }
        return try Self.encode(Self.vectors(of: boxes, in: image, model: model))
    }

    /// 얼굴 위치마다 벡터. 순서는 `boxes`와 같다. 기준값 실험실도 같은 계산을 써야 실험한 거리가 앱의 거리와 같다.
    static func vectors(of boxes: [FaceBox], in image: CGImage, model: any FaceEmbeddingModel) throws -> [FaceVector] {
        guard !boxes.isEmpty else { return [] }
        guard let pixels = RGBAPixels(image) else { throw FaceEmbeddingError.unreadableImage }
        let landmarks = Self.landmarks(of: boxes, in: image)
        var faces: [FaceVector] = []
        for (box, points) in zip(boxes, landmarks) {
            try Task.checkCancellation()
            let source = points ?? FaceAlignment.estimatedLandmarks(for: box, width: pixels.width, height: pixels.height)
            // 점이 겹쳐 변환을 못 구하면 그 얼굴만 벡터 없이 둔다. 다른 얼굴과 묶이지 않는다.
            guard let transform = FaceAlignment.similarity(from: source) else {
                faces.append(FaceVector(bbox: box, embedding: []))
                continue
            }
            let vector = try model.embedding(of: FaceAlignment.tensor(from: pixels, transform: transform))
            faces.append(FaceVector(bbox: box, embedding: Self.stored(vector)))
        }
        return faces
    }

    /// 길이를 1로 맞추고 자릿수를 줄인다. 길이가 0이거나 숫자가 아닌 값이 있으면 `[]`라 묶지 않는다.
    static func stored(_ vector: [Float]) -> [Double] {
        let values = vector.map(Double.init)
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard norm > 0, norm.isFinite else { return [] }
        return values.map { ($0 / norm * decimals).rounded() / decimals }
    }

    static func encode(_ faces: [FaceVector]) throws -> Data {
        try APIClient.encoder.encode(faces)
    }

    /// 장부에 남긴 벡터를 얼굴에 붙인다. 개수나 위치가 하나라도 다르면 nil이다. 그 사진은 올리지 않는다.
    static func attach(_ result: Data, to faces: [DetectedFace]) -> [DetectedFace]? {
        guard let vectors = try? APIClient.decoder.decode([FaceVector].self, from: result), vectors.count == faces.count,
              zip(vectors, faces).allSatisfy({ $0.bbox == $1.bbox })
        else { return nil }
        return zip(faces, vectors).map { face, vector in
            var face = face
            face.embedding = vector.embedding
            return face
        }
    }

    /// 얼굴마다 다섯 점(픽셀, 왼쪽 위 원점). 찾지 못한 얼굴은 nil이고, 그 얼굴은 사각형으로 어림한다.
    private static func landmarks(of boxes: [FaceBox], in image: CGImage) -> [[CGPoint]?] {
        let request = VNDetectFaceLandmarksRequest()
        request.revision = VNDetectFaceLandmarksRequestRevision3
        // 위치를 다시 찾지 않고 장부의 위치에서 점만 찾는다. Vision은 왼쪽 아래가 원점이다.
        request.inputFaceObservations = boxes.map {
            VNFaceObservation(boundingBox: CGRect(x: $0.x, y: 1 - $0.y - $0.height, width: $0.width, height: $0.height))
        }
        do {
            #if targetEnvironment(simulator)
            // 얼굴 찾기와 같은 이유로 시뮬레이터에서는 CPU로 돌린다(`FaceDetectAnalyzer`).
            let cpu = try request.supportedComputeStageDevices[.main]?.first { if case .cpu = $0 { true } else { false } }
            request.setComputeDevice(cpu, for: .main)
            #endif
            try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        } catch {
            return boxes.map { _ in nil }
        }
        let size = CGSize(width: image.width, height: image.height)
        let results = request.results ?? []
        return boxes.map { box in
            // 결과의 순서를 믿지 않고 넣은 위치와 가장 가까운 결과를 고른다.
            let center = CGPoint(x: box.x + box.width / 2, y: 1 - box.y - box.height / 2)
            let nearest = results.min {
                hypot($0.boundingBox.midX - center.x, $0.boundingBox.midY - center.y)
                    < hypot($1.boundingBox.midX - center.x, $1.boundingBox.midY - center.y)
            }
            guard let nearest, abs(nearest.boundingBox.midX - center.x) < box.width / 4,
                  abs(nearest.boundingBox.midY - center.y) < box.height / 4,
                  let landmarks = nearest.landmarks
            else { return nil }
            let flip = { (points: [CGPoint]) in points.map { CGPoint(x: $0.x - 0.5, y: size.height - $0.y - 0.5) } }
            let points = fivePoints(
                leftEye: (landmarks.leftPupil ?? landmarks.leftEye).map { flip($0.pointsInImage(imageSize: size)) },
                rightEye: (landmarks.rightPupil ?? landmarks.rightEye).map { flip($0.pointsInImage(imageSize: size)) },
                nose: landmarks.noseCrest.map { flip($0.pointsInImage(imageSize: size)) },
                lips: landmarks.outerLips.map { flip($0.pointsInImage(imageSize: size)) }
            )
            return points.flatMap { isPlausible($0, faceSize: box.width * size.width) ? $0 : nil }
        }
    }

    /// 다섯 점이 얼굴 사각형에 맞는 크기인지. 두 눈 사이와 눈에서 입까지가 얼굴 폭의 4분의 1에서 4분의 3 사이여야 한다.
    /// 시뮬레이터의 Vision은 얼굴 점을 모두 사각형 가운데 몇 픽셀에 몰아 주어(눈 사이 5px 안팎), 그대로 쓰면 뺨 한 조각을 잘라 벡터를 만든다.
    /// 폰에서도 점이 이렇게 어긋나면 같은 이유로 버리고 사각형으로 어림한다.
    static func isPlausible(_ points: [CGPoint], faceSize: Double) -> Bool {
        guard points.count == 5, faceSize > 0 else { return false }
        let eyes = hypot(points[1].x - points[0].x, points[1].y - points[0].y)
        let eyeMiddle = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
        let mouthMiddle = CGPoint(x: (points[3].x + points[4].x) / 2, y: (points[3].y + points[4].y) / 2)
        let eyesToMouth = hypot(mouthMiddle.x - eyeMiddle.x, mouthMiddle.y - eyeMiddle.y)
        let range = (faceSize * 0.25)...(faceSize * 0.75)
        return range.contains(eyes) && range.contains(eyesToMouth)
    }

    /// Vision의 얼굴 점에서 InsightFace의 다섯 점을 고른다. 하나라도 없으면 nil이다.
    /// 눈은 점들의 가운데, 코끝은 콧등 점 중 두 눈을 이은 선에서 가장 아래, 입 끝은 입술 바깥 점 중 눈을 이은 방향으로 양 끝이다.
    /// 고개가 기울거나 옆으로 누워도 눈을 이은 선을 기준으로 보아 같은 점이 골라진다.
    static func fivePoints(leftEye: [CGPoint]?, rightEye: [CGPoint]?, nose: [CGPoint]?, lips: [CGPoint]?) -> [CGPoint]? {
        func center(_ points: [CGPoint]) -> CGPoint {
            CGPoint(x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).reduce(0, +) / Double(points.count))
        }
        guard let leftEye, let rightEye, let nose, let lips, !leftEye.isEmpty, !rightEye.isEmpty, !nose.isEmpty, lips.count >= 2
        else { return nil }
        let dot = { (a: CGPoint, b: CGPoint) in a.x * b.x + a.y * b.y }
        // 템플릿의 첫 점은 입이 아래로 오게 세웠을 때 왼쪽에 보이는 눈이다. Vision의 left는 사람 기준이라 쓰지 않고,
        // 눈을 이은 방향을 90도 돌린 "아래"에 입이 오도록 두 눈의 순서를 정한다. x로 가르면 옆으로 누운 얼굴이 뒤집힌다.
        var eyes = [center(leftEye), center(rightEye)]
        let mouth = center(lips)
        let middle = CGPoint(x: (eyes[0].x + eyes[1].x) / 2, y: (eyes[0].y + eyes[1].y) / 2)
        var across = CGPoint(x: eyes[1].x - eyes[0].x, y: eyes[1].y - eyes[0].y)
        guard hypot(across.x, across.y) > 0 else { return nil }
        if dot(CGPoint(x: mouth.x - middle.x, y: mouth.y - middle.y), CGPoint(x: -across.y, y: across.x)) < 0 {
            eyes.swapAt(0, 1)
            across = CGPoint(x: -across.x, y: -across.y)
        }
        let down = CGPoint(x: -across.y, y: across.x)
        let tip = nose.max { dot($0, down) < dot($1, down) }!
        let mouthLeft = lips.min { dot($0, across) < dot($1, across) }!
        let mouthRight = lips.max { dot($0, across) < dot($1, across) }!
        return [eyes[0], eyes[1], tip, mouthLeft, mouthRight]
    }
}

/// 장부에 남는 얼굴 하나의 벡터. 어느 위치의 얼굴인지 함께 둔다.
struct FaceVector: Codable, Hashable, Sendable {
    let bbox: FaceBox
    /// 길이 1. 계산하지 못한 얼굴은 `[]`다.
    let embedding: [Double]
}

enum FaceEmbeddingError: Error {
    /// 이 사진의 얼굴 찾기가 아직 장부에 없다. 다음에 돌릴 때 다시 해 본다.
    case facesNotFound
    case unreadableImage
    case noOutput
    /// 모델 파일을 열지 못했다. 한 번 실패하면 다시 열지 않는다.
    case modelUnavailable
}

/// 앱에 들어 있는 얼굴 벡터 모델(InsightFace buffalo_s w600k_mbf, 512차원). `ios/tools/make-face-model.sh`가 만든다.
/// 라이선스 때문에 레포에 없어서(docs/FACE_MODEL.md) 없는 빌드가 많다. 없으면 `bundled()`가 nil이고 앱은 벡터 없이 얼굴을 올린다.
/// 파일은 처음 쓸 때 연다. 앱을 켤 때 열면 메인 스레드에서 시간이 든다.
final class CoreMLFaceEmbeddingModel: FaceEmbeddingModel, @unchecked Sendable {
    /// `make-face-model.sh`가 SHA-256으로 고정한 원본 파일. 원본을 바꾸면 이름도 바꿔 모든 얼굴을 다시 계산하게 한다.
    static let modelName = "w600k_mbf"
    private static let log = Logger(subsystem: "com.chaenpics", category: "FaceEmbedding")

    let name = modelName
    private let url: URL
    private let open: @Sendable (URL, MLModelConfiguration) throws -> MLModel
    /// `loaded`와 `failed`를 지킨다. 예측은 분석 큐가 한 장씩 부르지만, 열기가 겹치지 않게 막는다.
    private let lock = NSLock()
    private var loaded: MLModel?
    /// 열기에 한 번 실패했다. 파일이 깨졌으면 다시 열어도 같아서, 사진마다 열지 않고 모델이 없는 것처럼 둔다.
    private var failed = false

    init(
        url: URL,
        open: @escaping @Sendable (URL, MLModelConfiguration) throws -> MLModel = { try MLModel(contentsOf: $0, configuration: $1) }
    ) {
        self.url = url
        self.open = open
    }

    static func bundled(in bundle: Bundle = .main) -> CoreMLFaceEmbeddingModel? {
        bundle.url(forResource: "FaceEmbedding", withExtension: "mlmodelc", subdirectory: "FaceModel").map { CoreMLFaceEmbeddingModel(url: $0) }
    }

    /// 처음 물을 때 연다. 분석 큐와 올리기가 메인 액터 밖에서 묻는다.
    var isReady: Bool { (try? model()) != nil }

    private func model() throws -> MLModel {
        try lock.withLock {
            if let loaded { return loaded }
            if failed { throw FaceEmbeddingError.modelUnavailable }
            let configuration = MLModelConfiguration()
            #if targetEnvironment(simulator)
            configuration.computeUnits = .cpuOnly
            #endif
            do {
                let model = try open(url, configuration)
                loaded = model
                return model
            } catch {
                failed = true
                Self.log.error("얼굴 벡터 모델을 열지 못했다. 이번 실행에서는 벡터 없이 얼굴을 올린다: \(String(describing: error))")
                throw FaceEmbeddingError.modelUnavailable
            }
        }
    }

    func embedding(of face: [Float]) throws -> [Float] {
        let model = try model()
        let side = FaceAlignment.size as NSNumber
        let input = try MLMultiArray(shape: [1, 3, side, side], dataType: .float32)
        guard face.count == input.count else { throw FaceEmbeddingError.noOutput }
        input.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
            _ = buffer.update(from: face)
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["face": input]))
        guard let vector = output.featureValue(for: "embedding")?.multiArrayValue else { throw FaceEmbeddingError.noOutput }
        return (0..<vector.count).map { vector[$0].floatValue }
    }
}
