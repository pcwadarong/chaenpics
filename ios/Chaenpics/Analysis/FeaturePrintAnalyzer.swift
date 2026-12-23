import CoreGraphics
import Foundation
import Vision

/// 비슷한 사진을 찾을 특징값(Vision `VNGenerateImageFeaturePrintRequest`)을 계산한다. 사진이 무엇인지는 모른다.
/// 장부에는 특징값의 숫자를 Float32(리틀 엔디언)로 이어 붙여 남긴다. 묶기는 `SimilarUploader`가 장부를 읽어 따로 한다.
struct FeaturePrintAnalyzer: PhotoAnalyzer {
    static let step = "featureprint"
    /// 개정을 정해 두어야 iOS가 기본 개정을 바꿔도 거리의 크기가 그대로다. 바꾸면 `version`도 바뀌어 모든 사진을 다시 계산한다.
    /// 개정 2는 iOS 17부터 있고 길이 1로 맞춘 768개 숫자를 준다.
    static let revision = VNGenerateImageFeaturePrintRequestRevision2
    static let version = "vision-featureprint-r\(revision)-1"

    var step: String { Self.step }
    var version: String { Self.version }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        try Task.checkCancellation()
        let observation = try Self.featurePrint(of: image)
        try Task.checkCancellation()
        guard let vector = Self.vector(of: observation) else { throw FeaturePrintFailure() }
        return Self.encode(vector)
    }

    static func featurePrint(of image: CGImage) throws -> VNFeaturePrintObservation {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = revision
        // 사진 전체를 본다. 기본값(가운데를 잘라 봄)이면 가로 사진의 양 끝이 달라도 같다고 본다.
        request.imageCropAndScaleOption = .scaleFill
        #if targetEnvironment(simulator)
        // 시뮬레이터의 GPU로는 모델을 열지 못한다(`FaceDetectAnalyzer`와 같다). 폰에서는 iOS가 고르게 둔다.
        let cpu = try request.supportedComputeStageDevices[.main]?.first { if case .cpu = $0 { true } else { false } }
        request.setComputeDevice(cpu, for: .main)
        #endif
        // 썸네일은 읽을 때 이미 똑바로 세웠다(`AnalysisImageSource`).
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        guard let observation = request.results?.first else { throw FeaturePrintFailure() }
        return observation
    }

    /// Vision이 준 숫자. 개정마다 Float이나 Double로 온다.
    static func vector(of observation: VNFeaturePrintObservation) -> [Float]? {
        let data = observation.data
        switch observation.elementType {
        case .float:
            guard data.count == observation.elementCount * MemoryLayout<Float>.size else { return nil }
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        case .double:
            guard data.count == observation.elementCount * MemoryLayout<Double>.size else { return nil }
            return data.withUnsafeBytes { $0.bindMemory(to: Double.self).map(Float.init) }
        default:
            return nil
        }
    }

    static func encode(_ vector: [Float]) -> Data {
        var data = Data(capacity: vector.count * 4)
        for value in vector { withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        return data
    }

    /// 장부의 값을 숫자로 되돌린다. 길이가 4의 배수가 아니거나 비었으면 nil이다.
    static func decode(_ data: Data) -> [Float]? {
        guard !data.isEmpty, data.count % 4 == 0 else { return nil }
        return stride(from: 0, to: data.count, by: 4).map { offset in
            let bits = data[data.startIndex + offset..<data.startIndex + offset + 4]
                .enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * $1.offset) }
            return Float(bitPattern: bits)
        }
    }

    /// 두 특징값의 거리(유클리드). Vision의 `computeDistance`와 같은 값이다. 길이가 다르면 무한대라 묶지 않는다.
    static func distance(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count else { return .infinity }
        var sum: Float = 0
        for index in a.indices {
            let difference = a[index] - b[index]
            sum += difference * difference
        }
        return Double(sum.squareRoot())
    }
}

/// Vision이 특징값을 주지 않았다. 그 사진은 장부에 적지 않고 다음에 다시 해 본다.
struct FeaturePrintFailure: Error {}
