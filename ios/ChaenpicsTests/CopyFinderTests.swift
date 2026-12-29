import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Chaenpics

private let day: TimeInterval = 24 * 60 * 60

private func makeLedger() -> AnalysisLedger {
    AnalysisLedger(file: URL.temporaryDirectory.appending(path: "CopyFinderTests-\(UUID().uuidString)/ledger.sqlite"))
}

/// 파일로 썼다가 다시 읽은 그림. 메신저처럼 줄이고 다시 압축한 사본을 흉내 낸다.
private func reencoded(_ image: CGImage, type: UTType = .jpeg, quality: Double = 0.5, maxEdge: Int = 300) -> CGImage {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    let source = CGImageSourceCreateWithData(data, nil)!
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxEdge,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)!
}

/// 시계 방향으로 90도 돌린 그림. 방향 정보만 다른 사본을 세워 읽으면 이렇게 보인다.
private func turned(_ image: CGImage) -> CGImage {
    let context = CGContext(
        data: nil, width: image.height, height: image.width, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.translateBy(x: 0, y: CGFloat(image.width))
    context.rotate(by: -.pi / 2)
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context.makeImage()!
}

private func flat(gray: CGFloat) -> CGImage {
    let context = CGContext(
        data: nil, width: 512, height: 384, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.setFillColor(CGColor(gray: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 512, height: 384))
    return context.makeImage()!
}

private func signature(_ image: CGImage) throws -> CopySignature { try #require(CopySignature(image: image)) }

@Suite(.timeLimit(.minutes(1)))
struct CopySignatureTests {
    /// 줄이고 다시 압축하거나 PNG로 바꾼 사본은 해시와 격자가 거의 같다.
    @Test func resizedAndRecompressedCopiesStayClose() throws {
        for seed in UInt64(1)...6 {
            let original = try signature(SyntheticScene.image(seed: seed))
            for copy in [
                reencoded(SyntheticScene.image(seed: seed)), reencoded(SyntheticScene.image(seed: seed), type: .png, maxEdge: 200),
            ] {
                let other = try signature(copy)
                #expect(original.hash.distance(other.hash) <= CopyRule.standard.maxHash)
                #expect(original.correlation(other) >= CopyRule.standard.minCorrelation)
                #expect(abs(original.logAspect - other.logAspect) <= CopyRule.standard.aspectTolerance)
            }
        }
    }

    /// 돌린 사본은 격자를 같은 만큼 돌리면 같다. 네 번 돌리면 제자리다.
    @Test func turningTheGridMatchesATurnedCopy() throws {
        let original = try signature(SyntheticScene.image(seed: 3))
        let copy = try signature(turned(SyntheticScene.image(seed: 3)))
        #expect(original.rotated(1).hash.distance(copy.hash) <= 2)
        #expect(original.rotated(1).correlation(copy) >= 0.99)
        #expect(abs(original.rotated(1).logAspect + original.logAspect) < 1e-9)
        #expect(original.rotated(4) == original)
        #expect(original.hash.distance(copy.hash) > CopyRule.standard.maxHash)
    }

    /// 서로 다른 장면은 해시가 멀고, 거의 한 색인 그림은 대비가 낮아 견주지 않는다.
    @Test func differentScenesAndFlatImagesAreApart() throws {
        let scenes = try (UInt64(10)..<20).map { try signature(SyntheticScene.image(seed: $0)) }
        for (index, a) in scenes.enumerated() {
            for b in scenes[(index + 1)...] {
                #expect((0..<4).allSatisfy { a.rotated($0).hash.distance(b.hash) > CopyRule.standard.maxHash })
            }
        }
        #expect(try signature(flat(gray: 0.5)).contrast < CopyRule.standard.minContrast)
        #expect(try signature(SyntheticScene.image(seed: 1)).contrast >= CopyRule.standard.minContrast)
    }

    /// 6비트 이하로 다른 두 해시는 7조각 중 하나가 늘 같다. 112비트가 조각에 빠짐없이 한 번씩 들어간다.
    @Test func closeHashesShareAPiece() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let hash = CopyHash(across: random.next() & (1 << 56 - 1), down: random.next() & (1 << 56 - 1))
            var across = hash.across, down = hash.down
            for bit in (0..<CopyHash.bits).shuffled().prefix(6) {
                if bit < 56 { across ^= 1 << UInt64(bit) } else { down ^= 1 << UInt64(bit - 56) }
            }
            let flipped = CopyHash(across: across, down: down)
            #expect(hash.distance(flipped) == 6)
            #expect(zip(hash.pieces, flipped.pieces).contains { $0 == $1 })
        }
        let one = CopyHash(across: 0, down: 1 << 55)
        #expect(one.pieces.map(\.nonzeroBitCount).reduce(0, +) == 1)
    }

    /// 장부의 값은 261바이트이고 되돌리면 같다. 모양이 다르면 읽지 않는다.
    @Test func roundTripsThroughTheLedgerValue() throws {
        let value = try signature(SyntheticScene.image(seed: 2))
        #expect(value.data.count == 261)
        #expect(CopySignature(value.data) == value)
        #expect(CopySignature(Data(value.data.dropLast())) == nil)
        var other = value.data
        other[0] = 9
        #expect(CopySignature(other) == nil)
    }
}

/// 장부에 격자와 특징값을 적고 라이브러리를 준다.
private struct Fixture {
    let ledger = makeLedger()
    var photos: [Photo] = []
    var members: [SimilarMember] = []

    mutating func add(
        _ id: Photo.ID, scene: UInt64, days: Double = 0, minutes: Double = 0, turned isTurned: Bool = false,
        vector: [Float] = [0, 0], kind: Photo.Kind = .photo, printed: Bool = true
    ) async throws {
        let image = SyntheticScene.image(seed: scene)
        let value = try signature(isTurned ? turned(image) : reencoded(image, quality: 0.8, maxEdge: 512))
        try await ledger.record(id, step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version, result: value.data)
        if printed {
            try await ledger.record(
                id, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, result: FeaturePrintAnalyzer.encode(vector)
            )
        }
        photos.append(.exported(id, kind: kind, takenAt: Photo.exportedAt.addingTimeInterval(days * day + minutes * 60)))
    }

    func finder(rule: CopyRule = .standard) -> CopyFinder {
        let library = SimilarLibrary(photos: photos, groups: [], members: members, dismissedGroupIds: [])
        return CopyFinder(ledger: ledger, rule: rule) { library }
    }
}

private func pairs(_ found: [CopyPair]?) -> [[Photo.ID]] {
    (found ?? []).map { [$0.photoA, $0.photoB] }
}

@Suite(.timeLimit(.minutes(1)))
struct CopyFinderTests {
    /// 날짜가 다른 사본은 짝이 되고, 짝은 작은 id가 앞이며 기준의 버전이 붙는다. 모르는 사진(서버에 없음)과 다른 사진은 짝이 아니다.
    @Test func pairsACopyFromAnotherDay() async throws {
        var fixture = Fixture()
        try await fixture.add("p-b", scene: 1)
        try await fixture.add("p-a", scene: 1, days: 3)
        try await fixture.add("p-c", scene: 2, days: 5)
        let found = await fixture.finder().pairs()
        #expect(pairs(found) == [["p-a", "p-b"]])
        #expect(found?.first?.version == CopyRule.standard.version)
        #expect(try #require(found?.first?.distance) < 0.01)
    }

    /// 30분 안에 찍은 두 장, 같은 비슷한 사진 묶음에 든 두 장, 동영상, 특징값이 먼 두 장은 짝이 아니다.
    @Test func leavesOutWhatOthersAlreadyCover() async throws {
        var fixture = Fixture()
        try await fixture.add("burst-1", scene: 1)
        try await fixture.add("burst-2", scene: 1, minutes: 20)
        try await fixture.add("grouped-1", scene: 2)
        try await fixture.add("grouped-2", scene: 2, days: 2)
        fixture.members = ["grouped-1", "grouped-2"].map { SimilarMember(groupId: "g", photoId: $0, distance: 0, keep: false) }
        try await fixture.add("video-1", scene: 3, kind: .video)
        try await fixture.add("video-2", scene: 3, days: 2, kind: .video)
        try await fixture.add("far-1", scene: 4, vector: [0, 0])
        try await fixture.add("far-2", scene: 4, days: 2, vector: [0.5, 0])
        #expect(pairs(await fixture.finder().pairs()).isEmpty)
    }

    /// 특징값을 아직 계산하지 않은 사진은 견주지 않는다. 계산한 뒤에 다시 부르면 그때 짝이 된다.
    @Test func waitsForTheFeaturePrint() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2, printed: false)
        #expect(pairs(await fixture.finder().pairs()).isEmpty)
        try await fixture.ledger.record(
            "p-2", step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, result: FeaturePrintAnalyzer.encode([0, 0])
        )
        #expect(pairs(await fixture.finder().pairs()) == [["p-1", "p-2"]])
    }

    /// 방향 정보만 다른 사본은 돌려서 찾는다. 돌린 쌍은 특징값이 달라도(돌리면 달라진다) 격자만 본다.
    @Test func findsATurnedCopyWithoutTheFeaturePrint() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 5)
        try await fixture.add("p-2", scene: 5, days: 2, turned: true, vector: [0.9, 0])
        #expect(pairs(await fixture.finder().pairs()) == [["p-1", "p-2"]])
    }

    /// 늘어난 사진만 견준다. 이미 견준 사진의 기록은 그대로이고, 새 사진은 이미 있던 묶음에 들어 짝이 하나 는다.
    @Test func comparesOnlyNewPhotos() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        #expect(pairs(await fixture.finder().pairs()) == [["p-1", "p-2"]])
        let before = await fixture.ledger.results(step: CopyFinder.scannedStep, version: CopyRule.standard.scanKeyVersion)

        try await fixture.add("p-3", scene: 1, days: 4)
        let signatures = await fixture.ledger.results(step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version)
            .compactMapValues(CopySignature.init)
        let found = CopyFinder.candidates(signatures, fresh: ["p-3"], rule: .standard)
        #expect(Set(found.map { $0.other }) == ["p-1", "p-2"] && found.allSatisfy { $0.fresh == "p-3" })

        #expect(pairs(await fixture.finder().pairs()).count == 2)
        let after = await fixture.ledger.results(step: CopyFinder.scannedStep, version: CopyRule.standard.scanKeyVersion)
        #expect(after["p-1"] == before["p-1"] && after["p-2"] == before["p-2"] && after.count == 3)
        #expect(CopyFinder.decode(after["p-3"] ?? Data()).count == 2)
    }

    /// 기준이 바뀌면 모든 사진을 다시 견준다.
    @Test func newRuleScansAgain() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        _ = await fixture.finder().pairs()
        let strict = CopyRule(maxHash: -1)
        #expect(strict.version != CopyRule.standard.version)
        #expect(pairs(await fixture.finder(rule: strict).pairs()).isEmpty)
        #expect(await fixture.ledger.results(step: CopyFinder.scannedStep, version: strict.scanKeyVersion).count == 2)
    }

    /// 사본이 많아도 한 묶음은 10장까지이고 묶음마다 장 수 - 1개의 짝만 낸다. 12장이면 10장과 2장으로 나뉘어 9 + 1짝이다.
    @Test func capsGroupsAndPairs() async throws {
        var fixture = Fixture()
        for index in 0..<12 { try await fixture.add(String(format: "p-%02d", index), scene: 7, days: Double(index)) }
        let found = try #require(await fixture.finder().pairs())
        #expect(found.count == 10)
        var parent = Dictionary(uniqueKeysWithValues: fixture.photos.map { ($0.id, $0.id) })
        func root(_ id: Photo.ID) -> Photo.ID { parent[id] == id ? id : root(parent[id]!) }
        for pair in found { parent[root(pair.photoB)] = root(pair.photoA) }
        #expect(Dictionary(grouping: fixture.photos.map(\.id), by: root).values.map(\.count).sorted() == [2, 10])
    }

    /// 연사 두 장(20분 차)과 그중 하나의 사본(사흘 뒤). 사본은 셋 모두와 닮았지만 연사 두 장은 서로 짝이 아니라
    /// 한 묶음이 될 수 없다. 더 가까운 원본과만 짝이 되고 한 사진이 두 묶음에 들지 않는다.
    @Test func doesNotChainBurstFramesThroughACopy() async throws {
        var fixture = Fixture()
        try await fixture.add("burst-1", scene: 8)
        try await fixture.add("burst-2", scene: 8, minutes: 20)
        try await fixture.add("copy", scene: 8, days: 3)
        let found = pairs(await fixture.finder().pairs())
        #expect(found.count == 1 && found[0].contains("copy"))
    }

    /// 가장 원본에 가까운 사진: 해상도, 촬영 정보, 파일 크기 순이고 모두 같으면 먼저 찍은 것이다.
    @Test func picksTheOriginal() {
        let small = CopyOriginalRank(area: 100, hasExif: true, bytes: 900)
        let large = CopyOriginalRank(area: 200, hasExif: false, bytes: 10)
        let withExif = CopyOriginalRank(area: 200, hasExif: true, bytes: 5)
        let heavier = CopyOriginalRank(area: 200, hasExif: true, bytes: 50)
        #expect([small, large, withExif, heavier].sorted() == [heavier, withExif, large, small])

        let messenger = Photo.exported("p-1", data: Data(count: 10), takenAt: Photo.exportedAt, width: 1280, height: 960)
        let camera = Photo.exported("p-2", data: Data(count: 50), takenAt: Photo.exportedAt.addingTimeInterval(day), width: 4032, height: 3024)
        let earlier = Photo.exported("p-3", data: Data(count: 50), takenAt: Photo.exportedAt, width: 4032, height: 3024)
        #expect(CopyOriginalRank.original(of: [messenger, camera])?.id == "p-2")
        #expect(CopyOriginalRank.original(of: [camera, earlier])?.id == "p-3")
        #expect(CopyOriginalRank.original(of: []) == nil)
    }
}
