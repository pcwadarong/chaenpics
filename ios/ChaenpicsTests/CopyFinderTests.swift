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
                #expect(original.difference(other) <= CopyRule.standard.maxDifference)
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

    /// 어두운 바탕에 밝은 곳 하나: 밝은 곳을 조금 어둡게 한 다른 사진은 모양이 같아 상관이 1에 가깝지만 밝기 차이로 가른다.
    @Test func brightnessTellsSameShapedPhotosApart() {
        let grid = (0..<256).map { index -> UInt8 in
            let row = index / 16, column = index % 16
            return (5...9).contains(row) && (6...10).contains(column) ? 230 : 10
        }
        let a = CopySignature(width: 512, height: 384, grid: grid)
        let b = CopySignature(width: 512, height: 384, grid: grid.map { $0 > 100 ? 220 : 10 })
        #expect(a.correlation(b) > 0.999)
        #expect(a.difference(b) > CopyRule.standard.maxDifference)
        #expect(CopyRule.standard.judge(a, b) == nil)
        #expect(CopyRule.standard.judge(a, a)?.turns == 0)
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
        try await add(id, value.data, days: days, minutes: minutes, vector: vector, kind: kind, printed: printed)
    }

    mutating func add(
        _ id: Photo.ID, _ value: Data, days: Double = 0, minutes: Double = 0, vector: [Float] = [0, 0], kind: Photo.Kind = .photo,
        printed: Bool = true
    ) async throws {
        try await ledger.record(id, step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version, result: value)
        if printed {
            try await ledger.record(
                id, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version, result: FeaturePrintAnalyzer.encode(vector)
            )
        }
        photos.append(.exported(id, kind: kind, takenAt: Photo.exportedAt.addingTimeInterval(days * day + minutes * 60)))
    }

    mutating func trash(_ id: Photo.ID) {
        guard let index = photos.firstIndex(where: { $0.id == id }) else { return }
        photos[index].deletedAt = Photo.exportedAt
    }

    func finder(rule: CopyRule = .standard) -> CopyFinder {
        let library = SimilarLibrary(photos: photos, groups: [], members: members, dismissedGroupIds: [])
        return CopyFinder(ledger: ledger, rule: rule) { library }
    }

    func scanned(_ rule: CopyRule = .standard) async -> [Photo.ID: Data] {
        await ledger.results(step: CopyFinder.scannedStep, version: rule.scanKeyVersion)
    }
}

private func pairs(_ found: [CopyPair]?) -> [[Photo.ID]] {
    (found ?? []).map { [$0.photoA, $0.photoB] }
}

/// 위아래로 돌려도 거의 같은 격자. 대칭인 바탕에 작은 비대칭을 더한다.
private func nearlySymmetric(seed: UInt64, wobble: Int) -> CopySignature {
    var generator = SeededNumbers(seed: seed)
    let base = (0..<256).map { _ in Int(generator.next() % 160) + 40 }
    let grid = (0..<256).map { index -> UInt8 in
        let symmetric = (base[index] + base[255 - index]) / 2
        let noise = Int(generator.next() % UInt64(2 * wobble + 1)) - wobble
        return UInt8(clamping: symmetric + noise)
    }
    return CopySignature(width: 512, height: 384, grid: grid)
}

private struct SeededNumbers {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

/// 이미 다른 계산을 끝낸 사진에 격자만 새로 계산되는지 보려고, 부르면 센다.
private final class CountingAnalyzer: PhotoAnalyzer, @unchecked Sendable {
    let step = "done-before"
    let version = "1"
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }

    func analyze(_ image: CGImage, photoId: Photo.ID) async throws -> Data {
        lock.withLock { count += 1 }
        return Data()
    }
}

private struct SceneImages: AnalysisImageSource {
    func image(for photoId: Photo.ID) async throws -> CGImage? { SyntheticScene.image(seed: 4) }
}

@Suite(.timeLimit(.minutes(1)))
struct CopyFinderTests {
    /// 날짜가 다른 사본은 짝이 되고, 짝은 작은 id가 앞이며 기준의 번호가 붙는다. 다른 사진은 짝이 아니다.
    @Test func pairsACopyFromAnotherDay() async throws {
        var fixture = Fixture()
        try await fixture.add("p-b", scene: 1)
        try await fixture.add("p-a", scene: 1, days: 3)
        try await fixture.add("p-c", scene: 2, days: 5)
        let found = await fixture.finder().pairs()
        #expect(pairs(found) == [["p-a", "p-b"]])
        #expect(found?.first?.method == 1)
        #expect(try #require(found?.first?.distance) < 0.01)
    }

    /// 번호는 기준의 열쇠로 정해진다. 격자, 해시, 특징값의 이름이나 기준값을 바꾸고 `methods`에 새 번호를 더하지 않으면 여기서 실패한다.
    /// 번호는 1부터 겹치지 않게 커지고 서버의 범위(1~999,999,999) 안이다.
    @Test func methodNumberFollowsTheRule() {
        #expect(CopyRule.standard.method == 1, "표에 없는 열쇠: \(CopyRule.standard.methodKey)")
        let numbers = CopyRule.methods.values.sorted()
        #expect(numbers == Array(1...numbers.count))
        #expect(numbers.allSatisfy { (1...999_999_999).contains($0) })
        #expect(CopyRule(maxHash: 5).method == nil)
        #expect(CopyRule(window: 60).method == nil)
    }

    /// 30분 안에 찍은 두 장, 같은 비슷한 사진 묶음에 든 두 장, 동영상, 스크린샷, 특징값이 먼 두 장은 짝이 아니다.
    /// 동영상과 스크린샷은 견주지도 않는다.
    @Test func leavesOutWhatOthersAlreadyCover() async throws {
        var fixture = Fixture()
        try await fixture.add("burst-1", scene: 1)
        try await fixture.add("burst-2", scene: 1, minutes: 20)
        try await fixture.add("grouped-1", scene: 2)
        try await fixture.add("grouped-2", scene: 2, days: 2)
        fixture.members = ["grouped-1", "grouped-2"].map { SimilarMember(groupId: "g", photoId: $0, distance: 0, keep: false) }
        try await fixture.add("video-1", scene: 3, kind: .video)
        try await fixture.add("video-2", scene: 3, days: 2, kind: .video)
        try await fixture.add("shot-1", scene: 6, kind: .screenshot)
        try await fixture.add("shot-2", scene: 6, days: 2, kind: .screenshot)
        try await fixture.add("far-1", scene: 4, vector: [0, 0])
        try await fixture.add("far-2", scene: 4, days: 2, vector: [0.5, 0])
        #expect(pairs(await fixture.finder().pairs()).isEmpty)
        let scanned = await fixture.scanned()
        #expect(scanned["video-1"] == nil && scanned["shot-1"] == nil && scanned["far-1"] != nil)
    }

    /// 휴지통에 간 사진을 빼고 남은 사진끼리 짝이 나온다. 되살리면 다시 견주지 않아도 짝이 돌아온다.
    @Test func trashedPhotoLeavesTheRestPaired() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        try await fixture.add("p-3", scene: 1, days: 4)
        #expect(pairs(await fixture.finder().pairs()).count == 3)
        var trashed = fixture
        trashed.trash("p-2")
        #expect(pairs(await trashed.finder().pairs()) == [["p-1", "p-3"]])
        #expect(pairs(await fixture.finder().pairs()).count == 3)

        // 견주기 전에 휴지통에 간 사진은 견주지 않고, 되살린 뒤에 견준다.
        var late = Fixture()
        try await late.add("q-1", scene: 2)
        try await late.add("q-2", scene: 2, days: 2)
        late.trash("q-2")
        #expect(pairs(await late.finder().pairs()).isEmpty)
        #expect(await late.scanned()["q-2"] == nil)
        late.photos = late.photos.map { var photo = $0; photo.deletedAt = nil; return photo }
        #expect(pairs(await late.finder().pairs()) == [["q-1", "q-2"]])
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

    /// 망가진 격자 값은 건너뛰고 적지도 않는다. 다른 사진끼리는 그대로 짝이 된다.
    @Test func skipsABrokenSignature() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        try await fixture.add("broken", Data([1, 2, 3]), days: 4)
        #expect(pairs(await fixture.finder().pairs()) == [["p-1", "p-2"]])
        #expect(await fixture.scanned()["broken"] == nil)
    }

    /// 방향 정보만 다른 사본은 돌려서 찾는다. 돌린 쌍은 특징값이 달라도(돌리면 달라진다) 격자만 본다.
    @Test func findsATurnedCopyWithoutTheFeaturePrint() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 5)
        try await fixture.add("p-2", scene: 5, days: 2, turned: true, vector: [0.9, 0])
        #expect(pairs(await fixture.finder().pairs()) == [["p-1", "p-2"]])
    }

    /// 위아래가 대칭에 가까운 사진. 돌린 쪽이 조금 더 비슷해도 돌리지 않은 쪽이 격자를 통과하면 그쪽으로 보고 특징값까지 본다.
    /// 특징값이 멀면 짝이 아니다. 돌린 쪽으로 골랐다면 특징값을 건너뛰어 짝이 됐다.
    @Test func nearlySymmetricPhotoStillNeedsTheFeaturePrint() async throws {
        let a = nearlySymmetric(seed: 1, wobble: 1)
        let b = a.rotated(2)
        try #require(a.rotated(2).correlation(b) > a.correlation(b))
        let judgement = try #require(CopyRule.standard.judge(a, b))
        #expect(judgement.turns == 0 && judgement.needsFeature)

        var fixture = Fixture()
        try await fixture.add("p-1", a.data, vector: [0, 0])
        try await fixture.add("p-2", b.data, days: 2, vector: [0.5, 0])
        #expect(pairs(await fixture.finder().pairs()).isEmpty)

        // 돌리지 않은 쪽이 격자를 못 넘어도 사진이 돌려서 비슷하면(자기 자신과 0.9 넘게 닮음) 돌린 쪽으로도 받지 않는다.
        // 돌린 쪽만 보면 똑같은 격자라(상관 1, 해시 0) 자기 닮음이 아니었다면 짝이었다.
        let loose = nearlySymmetric(seed: 2, wobble: 15)
        let turnedLoose = loose.rotated(2)
        let selfSimilarity = loose.correlation(turnedLoose)
        try #require(selfSimilarity < CopyRule.standard.minCorrelation && selfSimilarity > CopyRule.standard.maxSelfSimilarity)
        #expect(loose.rotated(2).correlation(turnedLoose) > CopyRule.standard.minTurnedCorrelation)
        #expect(CopyRule.standard.judge(loose, turnedLoose) == nil)
        #expect(CopyRule(maxSelfSimilarity: 1).judge(loose, turnedLoose)?.turns == 2)
    }

    /// 늘어난 사진만 견준다. 이미 견준 사진의 기록과 전에 낸 짝은 그대로이고, 새 사진은 묶음에 들어 짝이 는다.
    @Test func comparesOnlyNewPhotos() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        let first = pairs(await fixture.finder().pairs())
        #expect(first == [["p-1", "p-2"]])
        let before = await fixture.scanned()

        try await fixture.add("p-3", scene: 1, days: 4)
        let signatures = await fixture.ledger.results(step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version)
            .compactMapValues(CopySignature.init)
        let found = CopyFinder.candidates(signatures, fresh: ["p-3"], rule: .standard)
        #expect(Set(found.map { $0.other }) == ["p-1", "p-2"] && found.allSatisfy { $0.fresh == "p-3" })

        let second = pairs(await fixture.finder().pairs())
        #expect(second == [["p-1", "p-2"], ["p-1", "p-3"], ["p-2", "p-3"]])
        #expect(Set(first).isSubset(of: Set(second)))
        let after = await fixture.scanned()
        #expect(after["p-1"] == before["p-1"] && after["p-2"] == before["p-2"] && after.count == 3)
        #expect(CopyFinder.decode(after["p-3"] ?? Data()).count == 2)
    }

    /// 기준이 바뀌면 모든 사진을 다시 견준다. 표에 없는 기준은 짝을 서버에 내지 않는다.
    @Test func newRuleScansAgain() async throws {
        var fixture = Fixture()
        try await fixture.add("p-1", scene: 1)
        try await fixture.add("p-2", scene: 1, days: 2)
        _ = await fixture.finder().pairs()
        let other = CopyRule(maxHash: 5)
        #expect(other.scanKeyVersion != CopyRule.standard.scanKeyVersion)
        #expect(pairs(await fixture.finder(rule: other).pairs()).isEmpty)
        #expect(await fixture.scanned(other).count == 2)
    }

    /// 사본이 많아도 한 묶음은 10장까지이고 묶음 안의 모든 쌍을 낸다. 12장이면 10장과 2장으로 나뉘어 45 + 1짝이다.
    @Test func capsGroupsAndListsEveryDirectPair() async throws {
        var fixture = Fixture()
        for index in 0..<12 { try await fixture.add(String(format: "p-%02d", index), scene: 7, days: Double(index)) }
        let found = try #require(await fixture.finder().pairs())
        #expect(found.count == 46)
        var parent = Dictionary(uniqueKeysWithValues: fixture.photos.map { ($0.id, $0.id) })
        func root(_ id: Photo.ID) -> Photo.ID { parent[id] == id ? id : root(parent[id]!) }
        for pair in found { parent[root(pair.photoB)] = root(pair.photoA) }
        #expect(Dictionary(grouping: fixture.photos.map(\.id), by: root).values.map(\.count).sorted() == [2, 10])
    }

    /// 똑같은 사진이 아주 많아도 한 사진의 격자 후보는 256개, 장부에 남기는 짝은 32개까지다. 사진 수의 제곱으로 늘지 않는다.
    @Test func manyIdenticalPhotosKeepFewCandidates() async throws {
        let value = try signature(SyntheticScene.image(seed: 9))
        let ids = (0..<300).map { String(format: "p-%03d", $0) }
        let found = CopyFinder.candidates(Dictionary(uniqueKeysWithValues: ids.map { ($0, value) }), fresh: ids, rule: .standard)
        let perPhoto = Dictionary(grouping: found, by: \.fresh).values.map(\.count)
        #expect(perPhoto.max() == CopyRule.standard.maxCandidatesPerPhoto)
        #expect(found.count <= ids.count * CopyRule.standard.maxCandidatesPerPhoto)

        var fixture = Fixture()
        for (index, id) in ids.enumerated() { try await fixture.add(id, value.data, days: Double(index)) }
        let started = ContinuousClock.now
        let pairs = try #require(await fixture.finder().pairs())
        print("똑같은 사진 300장 처음 견줌: \(ContinuousClock.now - started), 짝 \(pairs.count)")
        let scanned = await fixture.scanned()
        #expect(scanned.values.map { CopyFinder.decode($0).count }.max() == CopyRule.standard.maxMatchesPerPhoto)
        #expect(scanned.values.contains(where: CopyFinder.isTruncated))
    }

    /// 격자는 같은데 특징값이 먼 사진이 32장을 넘어도 진짜 사본을 밀어내지 않는다. 짝은 특징값까지 본 뒤에 자른다.
    @Test func featurePrintMissesDoNotCrowdOutTheCopy() async throws {
        var fixture = Fixture()
        for index in 0..<40 { try await fixture.add(String(format: "d-%02d", index), scene: 3, days: Double(index), vector: [0.5, 0]) }
        try await fixture.add("x", scene: 3, days: 50)
        try await fixture.add("z", scene: 3, days: 60)
        #expect(pairs(await fixture.finder().pairs()).contains(["x", "z"]))
    }

    /// 똑같은 사진이 33장을 넘으면 한 사진에 짝을 32개까지만 남겨 뒤의 사진이 처음에는 묶음에 들지 못한다.
    /// 앞의 묶음을 휴지통에 넣으면 짝을 잘라 적은 사진을 남은 사진하고만 다시 견줘 묶음에 든다.
    @Test func leftOutCopiesJoinOnceTheFirstGroupIsCleared() async throws {
        var fixture = Fixture()
        let ids = (0..<40).map { String(format: "p-%02d", $0) }
        let value = try signature(reencoded(SyntheticScene.image(seed: 1), quality: 0.8, maxEdge: 512))
        for (index, id) in ids.enumerated() { try await fixture.add(id, value.data, days: Double(index)) }
        let first = Set(pairs(await fixture.finder().pairs()).joined())
        #expect(first == Set(ids[..<33]))
        #expect(await fixture.scanned().filter { CopyFinder.isTruncated($0.value) }.keys.sorted() == Array(ids[33...]))

        for id in ids[..<10] { fixture.trash(id) }
        let second = Set(pairs(await fixture.finder().pairs()).joined())
        #expect(second == Set(ids[10...]))
        let rescanned = await fixture.scanned()
        #expect(ids[33...].allSatisfy { !CopyFinder.isTruncated(rescanned[$0]!) })
        // 이미 견준 사진은 다시 견주지 않아서 다시 부르면 같은 짝이다.
        #expect(Set(pairs(await fixture.finder().pairs()).joined()) == second)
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

    /// 이미 다른 계산을 끝낸 사진에는 격자만 새로 계산한다. 끝낸 계산은 다시 부르지 않는다.
    @Test func fillsOnlyTheSignatureForAnalyzedPhotos() async throws {
        let ledger = makeLedger()
        let done = CountingAnalyzer()
        try await ledger.record(["p-1", "p-2"], step: done.step, version: done.version, result: Data())
        let queue = AnalysisQueue(ledger: ledger, images: SceneImages(), analyzers: [done, CopySignatureAnalyzer()])
        #expect(await queue.pending(["p-1", "p-2"]) == ["p-1", "p-2"])
        _ = await queue.run(["p-1", "p-2"])
        #expect(done.calls == 0)
        #expect(await ledger.done(step: CopySignatureAnalyzer.step, version: CopySignatureAnalyzer.version) == ["p-1", "p-2"])
        #expect(await queue.pending(["p-1", "p-2"]).isEmpty)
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
