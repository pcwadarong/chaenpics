import Foundation
import Testing
@testable import Chaenpics

/// 날짜 바꾸기 시트가 추천을 읽는 길. 목데이터 저장소와 임시 분석 장부로 `load()`를 지난다.
@MainActor
struct DateSuggestionLoaderTests {
    private let library: MockLibrary

    init() throws {
        library = try .load()
    }

    private func photo(_ id: Photo.ID) throws -> Photo {
        try #require(library.photos.first { $0.id == id })
    }

    /// 임시 파일의 장부. `vectors`의 사진마다 같은 벡터를 적는다.
    private func ledger(recording ids: [Photo.ID]) async throws -> (AnalysisLedger, URL) {
        let file = FileManager.default.temporaryDirectory.appending(path: "date-loader-\(UUID().uuidString).sqlite")
        let ledger = AnalysisLedger(file: file)
        var random = SeededRandom(seed: 5)
        let vector = FeaturePrintAnalyzer.encode(random.unitVector())
        try await ledger.record(ids.map { (photoId: $0, result: vector) }, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        return (ledger, file)
    }

    @Test("사람도 위치도 없는 필름 스캔일 때, 장부에서 대상의 벡터까지 읽어 닮은 장면만으로 추천해야 한다")
    func sceneOnlyThroughLoad() async throws {
        // photo-59는 사람과 위치가 없는 필름 스캔이고, photo-58(2026.04.05)은 위치가 있는 휴대폰 사진이다.
        let scan = try photo("photo-59")
        #expect(scan.dateCertainty == .guessed)
        #expect(try photo("photo-58").dateCertainty == .certain)
        let (ledger, file) = try await ledger(recording: ["photo-59", "photo-58"])
        defer { try? FileManager.default.removeItem(at: file) }
        let loader = DateSuggestionLoader()
        await loader.load([scan], repository: MockPhotoRepository(library: library), ledger: ledger)
        let shown = loader.suggestions(for: [scan])
        #expect(shown.map(\.evidence.id) == ["photo-58"])
        #expect(shown.first?.reasons == [.scene])
    }

    @Test("장부에 근거 사진의 벡터만 있을 때, 대상과 견줄 수 없어 추천이 없어야 한다")
    func sceneNeedsTargetVector() async throws {
        let scan = try photo("photo-59")
        let (ledger, file) = try await ledger(recording: ["photo-58"])
        defer { try? FileManager.default.removeItem(at: file) }
        let loader = DateSuggestionLoader()
        await loader.load([scan], repository: MockPhotoRepository(library: library), ledger: ledger)
        #expect(loader.result?.targets == [scan.id])
        #expect(loader.suggestions(for: [scan]).isEmpty)
    }

    @Test("고른 사진이 상한보다 많을 때, 계산하지 않고 추천을 숨겨야 한다")
    func tooManyTargets() async throws {
        // 근거가 없는 짐작한 사진은 시기를 가르지 않아, 상한 안이면 photo-60(지민)의 추천이 그대로 나온다.
        let scan = try photo("photo-60")
        let blank = (0..<DateSuggestionLoader.maxTargets).map { DateSuggesterTests.photo("blank-\($0)", day: 0, origin: .guessed) }
        let atLimit = [scan] + blank.dropLast()
        let overLimit = [scan] + blank
        let loader = DateSuggestionLoader()
        let repository = MockPhotoRepository(library: library)
        await loader.load(atLimit, repository: repository, ledger: nil)
        #expect(!loader.suggestions(for: atLimit).isEmpty)
        await loader.load(overLimit, repository: repository, ledger: nil)
        #expect(loader.result?.targets == overLimit.map(\.id))
        #expect(loader.suggestions(for: overLimit).isEmpty)
    }

    @Test("앞서 시작한 계산이 늦게 끝날 때, 그 결과가 나중에 고른 사진의 추천으로 보이지 않아야 한다", .timeLimit(.minutes(1)))
    func lateResultIsDropped() async throws {
        let slowScan = try photo("photo-59")
        let scan = try photo("photo-60")
        // 느린 쪽은 장부가 있어 끝나면 photo-58을 추천할 수 있다.
        let (ledger, file) = try await ledger(recording: ["photo-59", "photo-58"])
        defer { try? FileManager.default.removeItem(at: file) }
        let slow = MockPhotoRepository(library: library, trouble: .init(delay: .milliseconds(800)))
        let loader = DateSuggestionLoader()
        let late = Task { await loader.load([slowScan], repository: slow, ledger: ledger) }
        try await Task.sleep(for: .milliseconds(100))
        await loader.load([scan], repository: MockPhotoRepository(library: library), ledger: ledger)
        #expect(loader.result?.targets == [scan.id])
        await late.value
        #expect(loader.result?.targets == [scan.id], "늦게 끝난 계산은 결과를 쓰지 않는다")
        #expect(!loader.suggestions(for: [scan]).isEmpty)
        #expect(loader.suggestions(for: [slowScan]).isEmpty)
    }

    @Test("시트가 닫혀 작업이 취소됐을 때, 장부를 더 읽지 않고 취소를 던져야 한다")
    func vectorsStopWhenCancelled() async throws {
        let (ledger, file) = try await ledger(recording: ["photo-58"])
        defer { try? FileManager.default.removeItem(at: file) }
        let ids = (0..<2_000).map { "p\($0)" }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DateSuggestionLoader.vectors(of: ids, in: ledger)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
