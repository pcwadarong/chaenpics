import CoreGraphics
import Foundation
import Testing
@testable import Chaenpics

private func emptyLedger() -> AnalysisLedger {
    AnalysisLedger(file: URL.temporaryDirectory.appending(path: "FaceEmbeddingTests-\(UUID().uuidString)/ledger.sqlite"))
}

private let fakeVersion = FaceEmbeddingAnalyzer.version(model: ColorModel().name)

/// 얼굴 가운데 32×32의 평균 색을 벡터로 낸다. 빨간 얼굴은 [1, 0, 0], 파란 얼굴은 [0, 0, 1]에 가깝다.
/// 벡터가 어느 위치를 잘라 만든 것인지 색으로 알 수 있다.
private struct ColorModel: FaceEmbeddingModel {
    let name = "color"

    func embedding(of face: [Float]) throws -> [Float] {
        let size = FaceAlignment.size, plane = size * size
        #expect(face.count == 3 * plane)
        var sums: [Float] = [0, 0, 0]
        for v in (size / 2 - 16)..<(size / 2 + 16) {
            for u in (size / 2 - 16)..<(size / 2 + 16) {
                for channel in 0..<3 { sums[channel] += face[channel * plane + v * size + u] }
            }
        }
        // 값은 −1~1이다. 1을 더해 0~2로 옮겨, 없는 색은 0이 되게 한다.
        return sums.map { $0 / 1024 + 1 }
    }
}

/// 왼쪽 반과 오른쪽 반을 다른 색으로 칠한 600×300 그림.
private func halves(left: (CGFloat, CGFloat, CGFloat), right: (CGFloat, CGFloat, CGFloat)) -> CGImage {
    let context = CGContext(
        data: nil, width: 600, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(red: left.0, green: left.1, blue: left.2, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
    context.setFillColor(red: right.0, green: right.1, blue: right.2, alpha: 1)
    context.fill(CGRect(x: 300, y: 0, width: 300, height: 300))
    return context.makeImage()!
}

private let red: (CGFloat, CGFloat, CGFloat) = (1, 0, 0)
private let blue: (CGFloat, CGFloat, CGFloat) = (0, 0, 1)
/// 각 반의 가운데에 있는 얼굴. 같은 높이라 왼쪽이 순번 0이다.
private let leftBox = FaceBox(x: 0.1, y: 0.3, width: 0.15, height: 0.3)
private let rightBox = FaceBox(x: 0.7, y: 0.3, width: 0.15, height: 0.3)

private func recordBoxes(_ ledger: AnalysisLedger, _ boxes: [Photo.ID: [FaceBox]]) async throws {
    for (photoId, faces) in boxes {
        try await ledger.record(
            photoId, step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, result: FaceDetectAnalyzer.encode(faces)
        )
    }
}

private func recordVectors(_ ledger: AnalysisLedger, _ vectors: [Photo.ID: [FaceVector]]) async throws {
    for (photoId, faces) in vectors {
        try await ledger.record(photoId, step: FaceEmbeddingAnalyzer.step, version: fakeVersion, result: FaceEmbeddingAnalyzer.encode(faces))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceAlignmentTests {
    private func close(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-9 && abs(a.y - b.y) < 1e-9 }

    @Test("돌리고 키우고 옮긴 다섯 점일 때, 그 변환을 되돌려 정해진 자리로 보내야 한다")
    func recoversSimilarity() throws {
        let moved = CGAffineTransform(translationX: 140, y: 60).rotated(by: 0.4).scaledBy(x: 2.5, y: 2.5)
        let source = FaceAlignment.template.map { $0.applying(moved) }
        let transform = try #require(FaceAlignment.similarity(from: source))
        for (point, target) in zip(source, FaceAlignment.template) {
            #expect(close(point.applying(transform), target))
        }
    }

    @Test("점이 모두 한 자리이거나 수가 다를 때, 변환을 만들지 않아야 한다")
    func rejectsDegeneratePoints() {
        #expect(FaceAlignment.similarity(from: Array(repeating: CGPoint(x: 3, y: 3), count: 5)) == nil)
        #expect(FaceAlignment.similarity(from: Array(FaceAlignment.template.prefix(4))) == nil)
    }

    @Test("위 줄이 빨갛고 아래 줄이 파란 그림일 때, 모델 입력의 위가 빨갛고 RGB 순서여야 한다")
    func tensorKeepsRowsAndChannels() throws {
        // CGImage의 바이트는 위 줄부터다. 위 56줄은 빨강, 아래 56줄은 파랑.
        let size = FaceAlignment.size
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let offset = (y * size + x) * 4
                bytes[offset + (y < size / 2 ? 0 : 2)] = 255
                bytes[offset + 3] = 255
            }
        }
        let image = try #require(CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
        let pixels = try #require(RGBAPixels(image))
        let tensor = FaceAlignment.tensor(from: pixels, transform: .identity)
        let plane = size * size
        let top = 10 * size + 50, bottom = 100 * size + 50
        #expect(tensor[top] == 1 && tensor[plane + top] == -1 && tensor[2 * plane + top] == -1)
        #expect(tensor[bottom] == -1 && tensor[2 * plane + bottom] == 1)

        // 사진 밖은 검은색이다.
        let outside = FaceAlignment.tensor(from: pixels, transform: CGAffineTransform(translationX: 200, y: 0))
        #expect(outside.allSatisfy { $0 == -1 })
    }

    @Test("고개를 기울인 얼굴 점일 때, 눈을 이은 선을 기준으로 코끝과 입 양 끝을 골라야 한다")
    func picksFivePointsAlongTheEyes() throws {
        // 90도 돌아 누운 얼굴: 눈이 위아래로 있고 "아래"는 사진의 왼쪽이다.
        let points = try #require(FaceEmbeddingAnalyzer.fivePoints(
            leftEye: [CGPoint(x: 100, y: 40), CGPoint(x: 102, y: 40)],
            rightEye: [CGPoint(x: 100, y: 80)],
            nose: [CGPoint(x: 90, y: 60), CGPoint(x: 80, y: 60), CGPoint(x: 85, y: 61)],
            lips: [CGPoint(x: 60, y: 50), CGPoint(x: 62, y: 70), CGPoint(x: 58, y: 60)]
        ))
        // 입이 아래로 오게 돌려 세우면(시계 방향 90도) 위쪽(y 40)의 눈이 왼쪽에 보인다. x로 가르면 반대가 되어 얼굴이 뒤집힌다.
        #expect(points[0] == CGPoint(x: 101, y: 40) && points[1] == CGPoint(x: 100, y: 80))
        #expect(points[2] == CGPoint(x: 80, y: 60))
        // 입 끝도 왼쪽 눈 쪽이 먼저다.
        #expect(points[3] == CGPoint(x: 60, y: 50) && points[4] == CGPoint(x: 62, y: 70))
        // 바로 선 얼굴은 x가 작은 눈이 먼저다.
        let upright = try #require(FaceEmbeddingAnalyzer.fivePoints(
            leftEye: [CGPoint(x: 80, y: 40)], rightEye: [CGPoint(x: 40, y: 40)],
            nose: [CGPoint(x: 60, y: 50), CGPoint(x: 60, y: 62)], lips: [CGPoint(x: 70, y: 80), CGPoint(x: 50, y: 80)]
        ))
        #expect(upright == [CGPoint(x: 40, y: 40), CGPoint(x: 80, y: 40), CGPoint(x: 60, y: 62), CGPoint(x: 50, y: 80), CGPoint(x: 70, y: 80)])
        #expect(FaceEmbeddingAnalyzer.fivePoints(leftEye: [], rightEye: [CGPoint(x: 1, y: 1)], nose: [.zero], lips: [.zero, .zero]) == nil)
    }

    @Test("얼굴 점이 얼굴 크기에 맞지 않게 몰려 있을 때, 쓰지 않고 사각형으로 어림해야 한다")
    func rejectsCrowdedLandmarks() {
        // 폭 100px 얼굴에서 눈 사이 40px, 눈에서 입까지 40px이면 쓴다.
        let upright = [CGPoint(x: 30, y: 40), CGPoint(x: 70, y: 40), CGPoint(x: 50, y: 60), CGPoint(x: 35, y: 80), CGPoint(x: 65, y: 80)]
        #expect(FaceEmbeddingAnalyzer.isPlausible(upright, faceSize: 100))
        // 시뮬레이터의 Vision처럼 다섯 점이 가운데 몇 픽셀에 몰리면 버린다. 그대로 쓰면 뺨 한 조각을 잘라 벡터를 만든다.
        let crowded = [CGPoint(x: 49, y: 50), CGPoint(x: 53, y: 49), CGPoint(x: 51, y: 53), CGPoint(x: 50, y: 54), CGPoint(x: 52, y: 54)]
        #expect(!FaceEmbeddingAnalyzer.isPlausible(crowded, faceSize: 100))
        // 얼굴보다 넓게 퍼져도 버린다.
        #expect(!FaceEmbeddingAnalyzer.isPlausible(upright.map { CGPoint(x: $0.x * 3, y: $0.y * 3) }, faceSize: 100))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FaceEmbeddingAnalyzerTests {
    @Test("한 사진에 얼굴이 둘일 때, 벡터마다 장부의 그 위치를 잘라 만든 것이어야 한다")
    func eachVectorComesFromItsOwnBox() async throws {
        let ledger = emptyLedger()
        try await recordBoxes(ledger, ["photo-a": [leftBox, rightBox], "photo-b": [leftBox, rightBox]])
        let analyzer = FaceEmbeddingAnalyzer(model: ColorModel(), ledger: ledger)

        let a = try await analyzer.analyze(halves(left: red, right: blue), photoId: "photo-a")
        let b = try await analyzer.analyze(halves(left: blue, right: red), photoId: "photo-b")

        let first = try APIClient.decoder.decode([FaceVector].self, from: a)
        #expect(first.map(\.bbox) == [leftBox, rightBox])
        #expect(first.map { $0.embedding.map { $0.rounded() } } == [[1, 0, 0], [0, 0, 1]])
        // 색을 바꾼 사진은 같은 위치에 반대 벡터가 붙는다. 순서가 위치를 따른다.
        let second = try APIClient.decoder.decode([FaceVector].self, from: b)
        #expect(second.map { $0.embedding.map { $0.rounded() } } == [[0, 0, 1], [1, 0, 0]])
    }

    @Test("얼굴 찾기가 장부에 없을 때, 끝난 것으로 남기지 않고 얼굴이 없으면 빈 값으로 끝내야 한다")
    func needsTheDetectedBoxes() async throws {
        let ledger = emptyLedger()
        let analyzer = FaceEmbeddingAnalyzer(model: ColorModel(), ledger: ledger)
        await #expect(throws: FaceEmbeddingError.self) {
            try await analyzer.analyze(halves(left: red, right: blue), photoId: "photo-a")
        }
        try await recordBoxes(ledger, ["photo-a": []])
        let empty = try await analyzer.analyze(halves(left: red, right: blue), photoId: "photo-a")
        #expect(try APIClient.decoder.decode([FaceVector].self, from: empty) == [])
    }

    @Test("큐에 얼굴 찾기 뒤에 넣었을 때, 같은 차례에 그 사진의 위치를 읽어 계산해야 한다")
    func runsAfterDetectionInTheQueue() async throws {
        let ledger = emptyLedger()
        let analyzers = PhotoAnalyzers.all(ledger: ledger, faceModel: ColorModel())
        let steps = analyzers.map(\.step)
        #expect(try #require(steps.firstIndex(of: FaceDetectAnalyzer.step)) < #require(steps.firstIndex(of: FaceEmbeddingAnalyzer.step)))
        #expect(!PhotoAnalyzers.all(ledger: ledger, faceModel: nil).map(\.step).contains(FaceEmbeddingAnalyzer.step))

        // 단색 그림이라 얼굴이 없다. 얼굴 찾기가 먼저 끝나야 벡터 계산도 끝난다.
        let queue = AnalysisQueue(ledger: ledger, images: SolidImages(), analyzers: analyzers.filter { $0.step.hasPrefix("faces") })
        let report = await queue.run(["photo-a"])
        #expect(report.failed.isEmpty)
        #expect(await ledger.done(step: FaceEmbeddingAnalyzer.step, version: fakeVersion) == ["photo-a"])
    }

    @Test("모델이 낸 벡터일 때, 길이 1로 맞추고 자릿수를 줄이고 쓸 수 없는 값은 비워야 한다")
    func storesUnitVectors() {
        #expect(FaceEmbeddingAnalyzer.stored([3, 4]) == [0.6, 0.8])
        let rounded = FaceEmbeddingAnalyzer.stored([1, 2, 3])
        #expect(rounded == [0.2673, 0.5345, 0.8018])
        #expect(FaceEmbeddingAnalyzer.stored([0, 0]) == [])
        #expect(FaceEmbeddingAnalyzer.stored([.nan, 1]) == [])
    }

    @Test("모델이나 얼굴 찾기가 바뀔 때, 버전이 바뀌어 다시 계산해야 한다")
    func versionFollowsModelAndDetection() {
        let version = FaceEmbeddingAnalyzer.version(model: "w600k_mbf")
        #expect(version.contains(FaceDetectAnalyzer.version) && version.contains("w600k_mbf"))
        #expect(version != FaceEmbeddingAnalyzer.version(model: "other"))
    }
}

private final class OpenCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private struct SolidImages: AnalysisImageSource {
    func image(for photoId: Photo.ID) async throws -> CGImage? { halves(left: red, right: red) }
}

/// 한 얼굴의 벡터가 다른 얼굴이나 다른 사진에 저장되면, 이름을 붙일 때 다른 사람에게 붙는다. 그래서 하나씩 꼼꼼히 본다.
@Suite(.timeLimit(.minutes(1)))
struct FaceVectorUploadTests {
    private let v1: [Double] = [1, 0, 0], v2: [Double] = [0, 1, 0], v3: [Double] = [0, 0, 1]
    private let otherBox = FaceBox(x: 0.5, y: 0.2, width: 0.2, height: 0.2)

    private func uploader(_ ledger: AnalysisLedger, _ repository: MockPhotoRepository, vectors: Bool = true) -> FaceUploader {
        FaceUploader(ledger: ledger, faceModel: vectors ? ColorModel() : nil) { faces, changeId in
            try await repository.addFaces(faces, changeId: changeId)
        }
    }

    private func face(_ id: Face.ID, in repository: MockPhotoRepository) async throws -> Face {
        try #require(try await repository.faces().first { $0.id == id })
    }

    @Test("두 사진의 얼굴 셋에 벡터가 있을 때, 벡터마다 그 사진의 그 얼굴 id로 저장되어야 한다")
    func vectorsGoToTheirOwnFaces() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        try await recordBoxes(ledger, ["photo-01": [leftBox, otherBox], "photo-02": [rightBox]])
        try await recordVectors(ledger, [
            "photo-01": [FaceVector(bbox: leftBox, embedding: v1), FaceVector(bbox: otherBox, embedding: v2)],
            "photo-02": [FaceVector(bbox: rightBox, embedding: v3)],
        ])

        let report = await uploader(ledger, repository).upload()

        #expect(report == FaceUploadReport(sent: ["photo-01", "photo-02"], added: 3))
        let saved = try await repository.faces().filter { $0.id.hasPrefix("face-photo-0") }
        #expect(Dictionary(uniqueKeysWithValues: saved.map { ($0.id, $0.photoId) }) == [
            "face-photo-01-0": "photo-01", "face-photo-01-1": "photo-01", "face-photo-02-0": "photo-02",
        ])
        #expect(try await face("face-photo-01-0", in: repository).embedding == v1)
        #expect(try await face("face-photo-01-1", in: repository).embedding == v2)
        #expect(try await face("face-photo-02-0", in: repository).embedding == v3)
        #expect(try await face("face-photo-01-1", in: repository).bbox == otherBox)
    }

    @Test("장부의 벡터가 얼굴 위치나 개수와 맞지 않을 때, 그 사진은 올리지 않고 나머지만 올려야 한다")
    func mismatchedLedgerIsNotSent() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        try await recordBoxes(ledger, ["photo-01": [leftBox, otherBox], "photo-02": [rightBox], "photo-03": [leftBox]])
        try await recordVectors(ledger, [
            // 순서가 바뀌었다.
            "photo-01": [FaceVector(bbox: otherBox, embedding: v2), FaceVector(bbox: leftBox, embedding: v1)],
            "photo-02": [FaceVector(bbox: rightBox, embedding: v3)],
            // 하나가 모자라다.
            "photo-03": [],
        ])

        let report = await uploader(ledger, repository).upload()

        #expect(report.sent == ["photo-02"])
        #expect(try await repository.faces().filter { ["photo-01", "photo-03"].contains($0.photoId) && $0.id.hasPrefix("face-photo") }.isEmpty)
        // 적지 않아 다음에도 올리지 않고 남는다. 다른 얼굴에 벡터를 붙이느니 벡터 없이 남는 편이 낫다.
        let left = await ledger.results(
            step: FaceDetectAnalyzer.step, version: FaceDetectAnalyzer.version, notDoneIn: FaceUploader.sentStep, nextVersion: fakeVersion
        )
        #expect(left.map(\.photoId) == ["photo-01", "photo-03"])
    }

    @Test("얼굴은 찾았지만 벡터를 아직 계산하지 않았을 때, 기다렸다가 계산한 뒤에 올려야 한다")
    func waitsForVectors() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        try await recordBoxes(ledger, ["photo-01": [leftBox]])

        #expect(await uploader(ledger, repository).upload() == FaceUploadReport())
        #expect(try await repository.faces().first { $0.photoId == "photo-01" && $0.id.hasPrefix("face-photo") } == nil)

        try await recordVectors(ledger, ["photo-01": [FaceVector(bbox: leftBox, embedding: v1)]])
        #expect(await uploader(ledger, repository).upload() == FaceUploadReport(sent: ["photo-01"], added: 1))
        #expect(try await face("face-photo-01-0", in: repository).embedding == v1)
    }

    @Test("모델 없이 올리고 이름을 붙인 뒤 모델이 들어올 때, 같은 얼굴에 벡터만 채워지고 이름은 남아야 한다")
    func modelArrivalFillsTheSameFaces() async throws {
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        try await recordBoxes(ledger, ["photo-01": [leftBox, otherBox], "photo-02": []])
        #expect(await uploader(ledger, repository, vectors: false).upload().added == 2)
        let named = try await repository.nameFaces(["face-photo-01-0"], as: .new("이나무"), confirmedCount: 1, changeId: PhotoChange.newId())
        let before = try await repository.faces().count

        try await recordVectors(ledger, [
            "photo-01": [FaceVector(bbox: leftBox, embedding: v1), FaceVector(bbox: otherBox, embedding: v2)], "photo-02": [],
        ])
        let report = await uploader(ledger, repository).upload()

        #expect(report == FaceUploadReport(sent: ["photo-01"], filled: 2))
        #expect(try await repository.faces().count == before)
        let first = try await face("face-photo-01-0", in: repository)
        #expect(first.embedding == v1 && first.tagId == named.tag.id && first.bbox == leftBox)
        #expect(try await face("face-photo-01-1", in: repository).embedding == v2)
        // 다 올렸다고 적어 다시 보내지 않는다.
        #expect(await uploader(ledger, repository).upload() == FaceUploadReport())
    }

    @Test("모델 파일을 열지 못할 때, 한 번만 열어 보고 모델이 없는 것처럼 벡터 없이 올려야 한다")
    func brokenModelActsLikeNoModel() async throws {
        let opens = OpenCount()
        let model = CoreMLFaceEmbeddingModel(url: URL(filePath: "/nonexistent/FaceEmbedding.mlmodelc")) { _, _ in
            opens.add()
            throw CocoaError(.fileReadCorruptFile)
        }
        let ledger = emptyLedger()
        let repository = MockPhotoRepository(library: try .load())
        try await recordBoxes(ledger, ["photo-01": [leftBox], "photo-02": [rightBox]])

        let analyzers = PhotoAnalyzers.all(ledger: ledger, faceModel: model).filter { $0.step.hasPrefix("faces") }
        let queue = AnalysisQueue(ledger: ledger, images: SolidImages(), analyzers: analyzers)
        let report = await queue.run(["photo-01", "photo-02"])
        let sent = await FaceUploader(ledger: ledger, faceModel: model) { faces, changeId in
            try await repository.addFaces(faces, changeId: changeId)
        }.upload()

        // 사진마다 실패로 세지 않고, 벡터는 적지 않는다.
        #expect(report.failed.isEmpty)
        #expect(await ledger.done(step: FaceEmbeddingAnalyzer.step, version: FaceEmbeddingAnalyzer.version(model: model.name)).isEmpty)
        #expect(sent == FaceUploadReport(sent: ["photo-01", "photo-02"], added: 2))
        #expect(try await face("face-photo-01-0", in: repository).embedding == [])
        #expect(opens.value == 1)
        #expect(throws: FaceEmbeddingError.modelUnavailable) { try model.embedding(of: []) }
        #expect(opens.value == 1)
    }

    @Test("서버의 얼굴 위치와 다를 때, 채우지 않고 알린 뒤 다시 올리지 않아야 한다")
    func serverMismatchIsReportedOnce() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let first = emptyLedger()
        try await recordBoxes(first, ["photo-01": [leftBox]])
        _ = await uploader(first, repository, vectors: false).upload()

        // 다른 폰(장부가 새것)이 얼굴 폭의 3분의 2만큼 옆에서 찾았다. 겹침(IoU)이 0.2라 옆 얼굴일 수 있다.
        let moved = FaceBox(x: leftBox.x + 0.1, y: leftBox.y, width: leftBox.width, height: leftBox.height)
        let second = emptyLedger()
        try await recordBoxes(second, ["photo-01": [moved]])
        try await recordVectors(second, ["photo-01": [FaceVector(bbox: moved, embedding: v1)]])

        let report = await uploader(second, repository).upload()

        #expect(report == FaceUploadReport(sent: ["photo-01"], mismatched: ["face-photo-01-0"]))
        let saved = try await face("face-photo-01-0", in: repository)
        #expect(saved.embedding == [] && saved.bbox == leftBox)
        #expect(await uploader(second, repository).upload() == FaceUploadReport())
    }

    @Test("서버의 얼굴 위치와 조금만 다를 때, 같은 얼굴로 보고 벡터를 채워야 한다")
    func slightlyMovedBoxStillFills() async throws {
        let repository = MockPhotoRepository(library: try .load())
        let first = emptyLedger()
        try await recordBoxes(first, ["photo-01": [leftBox]])
        _ = await uploader(first, repository, vectors: false).upload()

        let moved = FaceBox(x: leftBox.x + 0.01, y: leftBox.y + 0.02, width: leftBox.width, height: leftBox.height)
        let second = emptyLedger()
        try await recordBoxes(second, ["photo-01": [moved]])
        try await recordVectors(second, ["photo-01": [FaceVector(bbox: moved, embedding: v1)]])

        #expect(await uploader(second, repository).upload() == FaceUploadReport(sent: ["photo-01"], filled: 1))
        // 위치는 서버의 것이 남는다.
        let saved = try await face("face-photo-01-0", in: repository)
        #expect(saved.embedding == v1 && saved.bbox == leftBox)
    }

    @Test("이미 벡터가 있는 얼굴일 때, 다른 벡터로 다시 보내도 덮지 않아야 한다")
    func existingVectorIsKept() async throws {
        let repository = MockPhotoRepository(library: try .load())
        for vector in [v1, v2] {
            let ledger = emptyLedger()
            try await recordBoxes(ledger, ["photo-01": [leftBox]])
            try await recordVectors(ledger, ["photo-01": [FaceVector(bbox: leftBox, embedding: vector)]])
            _ = await uploader(ledger, repository).upload()
        }
        #expect(try await face("face-photo-01-0", in: repository).embedding == v1)
    }

    @Test("채우기 전의 서버가 답할 때, 없는 칸은 빈 목록으로 읽어야 한다")
    func decodesOlderAnswers() throws {
        let old = try APIClient.decoder.decode(AddedFaces.self, from: Data(#"{"added": [], "skipped": ["face-x"]}"#.utf8))
        #expect(old == AddedFaces(added: [], skipped: ["face-x"]))
        let new = try APIClient.decoder.decode(AddedFaces.self, from: Data(#"""
            {"change_id": "c", "added": [], "skipped": [], "mismatched": ["face-y"],
             "filled": [{"id": "face-z", "photo_id": "photo-01", "tag_id": null, "embedding": [1, 0], "bbox": null}]}
            """#.utf8))
        #expect(new.filled.map(\.id) == ["face-z"] && new.filled[0].embedding == [1, 0] && new.mismatched == ["face-y"])
    }
}
