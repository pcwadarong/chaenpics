import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Chaenpics

/// 진짜 얼굴 벡터 모델을 얼굴 사진 몇 장에 돌려 본다. 모델(`ios/tools/make-face-model.sh`)과 사진 폴더가 있을 때만 돈다. CI에서는 건너뛴다.
///
/// 사진은 레포에 넣지 않는다. 퍼블릭 도메인이나 합성 얼굴을 맥의 폴더에 두고 `사람_번호.jpg`로 이름을 붙여 폴더를 넘긴다.
/// `TEST_RUNNER_FACE_SAMPLES=/tmp/faces xcodebuild ... -only-testing:ChaenpicsTests/FaceModelCheckTests test`
///
/// 시뮬레이터의 Vision은 얼굴 점을 쓸 수 없게 줘서(`FaceEmbeddingAnalyzer.isPlausible`) 얼굴을 사각형으로만 어림해 자른다.
/// 기울어진 얼굴은 덜 맞아 같은 사람끼리도 멀어질 수 있어, 같은 사람이 더 가까운지는 폰에서만 본다.
@Suite(.enabled(if: CoreMLFaceEmbeddingModel.bundled() != nil && ProcessInfo.processInfo.environment["FACE_SAMPLES"] != nil))
struct FaceModelCheckTests {
    @Test("진짜 모델로 얼굴 사진을 계산할 때, 512차원이고 같은 사람끼리가 다른 사람끼리보다 가까워야 한다")
    func samePersonIsCloser() async throws {
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["FACE_SAMPLES"]))
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { ["jpg", "jpeg", "png"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let ledger = AnalysisLedger(file: URL.temporaryDirectory.appending(path: "FaceModelCheck-\(UUID().uuidString)/ledger.sqlite"))
        let model = try #require(CoreMLFaceEmbeddingModel.bundled())
        let embedder = FaceEmbeddingAnalyzer(model: model, ledger: ledger)

        var vectors: [(name: String, person: String, vector: [Double])] = []
        for file in files {
            // 앱처럼 긴 변 512px 썸네일로 계산한다(`SavedThumbnailSource`).
            let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
            let image = try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: ThumbnailSize.small.maxEdge,
            ] as CFDictionary))
            let name = file.deletingPathExtension().lastPathComponent
            let boxes = try await FaceDetectAnalyzer().analyze(image, photoId: name)
            try await ledger.record(name, step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, result: boxes)
            let faces = try APIClient.decoder.decode([FaceVector].self, from: await embedder.analyze(image, photoId: name))
            // 가장 큰 얼굴을 그 사진의 사람으로 본다.
            let face = try #require(faces.max { $0.bbox.width * $0.bbox.height < $1.bbox.width * $1.bbox.height }, "\(name)에서 얼굴을 못 찾음")
            #expect(face.embedding.count == 512)
            #expect(abs(face.embedding.reduce(0) { $0 + $1 * $1 }.squareRoot() - 1) < 0.01)
            vectors.append((name, String(name.split(separator: "_")[0]), face.embedding))
        }

        var same: [Double] = [], different: [Double] = []
        for i in vectors.indices {
            for j in vectors.indices where j > i {
                let distance = 1 - zip(vectors[i].vector, vectors[j].vector).reduce(0) { $0 + $1.0 * $1.1 }
                let isSame = vectors[i].person == vectors[j].person
                if isSame { same.append(distance) } else { different.append(distance) }
                print("얼굴 거리 \(vectors[i].name) ~ \(vectors[j].name): \(String(format: "%.3f", distance))\(isSame ? " (같은 사람)" : "")")
            }
        }
        print("얼굴 거리 요약: 같은 사람 \(same.count)쌍 최대 \(same.max() ?? .nan), 다른 사람 \(different.count)쌍 최소 \(different.min() ?? .nan)")
        #expect(!same.isEmpty && !different.isEmpty)
        #if !targetEnvironment(simulator)
        #expect(same.max()! < different.min()!)
        #endif
    }
}
