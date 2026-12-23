import CoreGraphics
import Foundation
import Vision

/// 사진에서 얼굴 위치를 찾는다(Vision 얼굴 사각형). 누구인지는 구분하지 않는다. 벡터를 만드는 모델은 아직 없다.
/// 장부에는 찾은 위치를 서버 형식(`FaceBox`, 왼쪽 위 원점)으로 바꿔 JSON 배열로 남긴다. 얼굴이 없으면 `[]`로 남겨 끝난 사진이 된다.
/// 올리기는 `FaceUploader`가 장부를 읽어 따로 한다.
struct FaceDetectAnalyzer: PhotoAnalyzer {
    static let step = "faces"
    /// 개정을 정해 두어야 iOS가 기본 개정을 바꿔도 같은 사진에서 같은 얼굴이 나온다. 바꾸면 `version`도 바뀌어 다시 계산한다.
    static let revision = VNDetectFaceRectanglesRequestRevision3
    static let version = "vision-face-rect-r\(revision)-1"

    var step: String { Self.step }
    var version: String { Self.version }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        try Task.checkCancellation()
        let request = VNDetectFaceRectanglesRequest()
        request.revision = Self.revision
        #if targetEnvironment(simulator)
        // 시뮬레이터의 GPU로는 얼굴 모델을 열지 못한다("Could not create inference context"). 폰에서는 iOS가 고르게 둔다.
        let cpu = try request.supportedComputeStageDevices[.main]?.first { if case .cpu = $0 { true } else { false } }
        request.setComputeDevice(cpu, for: .main)
        #endif
        // 썸네일은 읽을 때 이미 똑바로 세웠다(`AnalysisImageSource`).
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        try Task.checkCancellation()
        return try Self.encode(Self.boxes(fromVision: (request.results ?? []).map(\.boundingBox)))
    }

    /// Vision의 위치(왼쪽 아래 원점)를 서버 형식(왼쪽 위 원점)으로 바꾸고 사진 밖으로 나간 부분을 자른다.
    /// 잘라서 넓이가 없어지면 뺀다. 위에서 아래, 왼쪽에서 오른쪽 순으로 정렬해 순번(`faceId`)이 정해지게 한다.
    static func boxes(fromVision rects: [CGRect]) -> [FaceBox] {
        rects.compactMap(box(fromVision:)).sorted { ($0.y, $0.x, $0.height, $0.width) < ($1.y, $1.x, $1.height, $1.width) }
    }

    static func box(fromVision rect: CGRect) -> FaceBox? {
        let values = [rect.minX, rect.minY, rect.maxX, rect.maxY].map(Double.init)
        guard values.allSatisfy(\.isFinite) else { return nil }
        let clamp = { (value: Double) in min(max(value, 0), 1) }
        let left = clamp(values[0]), right = clamp(values[2])
        let top = clamp(1 - values[3]), bottom = clamp(1 - values[1])
        guard right > left, bottom > top else { return nil }
        return FaceBox(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 사진 id와 순번으로 만든다. 같은 사진을 다시 계산해도 같은 얼굴에 같은 id가 나와서 서버가 건너뛴다(얼굴이 늘지 않는다).
    /// 순번은 숫자라 마지막 `-` 뒤로 사진 id와 갈라져, 다른 사진의 얼굴과 id가 겹치지 않는다.
    static func faceId(photoId: Photo.ID, index: Int) -> Face.ID {
        "face-\(photoId)-\(index)"
    }

    static func encode(_ boxes: [FaceBox]) throws -> Data {
        try APIClient.encoder.encode(boxes)
    }

    /// 장부에 남긴 값을 올릴 얼굴로 바꾼다. 읽지 못하면 nil이다.
    static func faces(from result: Data, photoId: Photo.ID) -> [DetectedFace]? {
        guard let boxes = try? APIClient.decoder.decode([FaceBox].self, from: result) else { return nil }
        return boxes.enumerated().map { index, box in
            DetectedFace(id: faceId(photoId: photoId, index: index), photoId: photoId, bbox: box)
        }
    }
}
