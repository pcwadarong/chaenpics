import Darwin
import Foundation
import Testing
@testable import Chaenpics

/// 정리 탭 "날짜 추천"을 가짜 사진 1만 장(짐작 3천 장)으로 잰다. 오래 걸려 평소에는 돌지 않고,
/// `TEST_RUNNER_CHAENPICS_MEASURE=1`일 때만 돈다. 잰 값은 로그에 남긴다(PR 본문의 표).
@MainActor
struct DateSuggestionScanMeasureTests {
    static let total = 10_000
    static let guessed = 3_000

    @Test(
        "가짜 1만 장에서 날짜 추천을 계산할 때, 시간과 메모리를 재고 두 번째부터는 견주지 않아야 한다",
        .enabled(if: ProcessInfo.processInfo.environment["CHAENPICS_MEASURE"] != nil)
    )
    func measure() async throws {
        var random = SeededRandom(seed: 11)
        // 서울 안 동네 40곳에 모아 찍고, 사람 20명 중 몇이 나온다. 3년에 걸친다.
        let spots = (0..<40).map { _ in
            Coordinate(lat: 37.45 + Double.random(in: 0...0.2, using: &random), lng: 126.85 + Double.random(in: 0...0.3, using: &random))
        }
        let people = (0..<20).map { "person-\($0)" }
        var photos: [Photo] = []
        var photoTags: [PhotoTag] = []
        for index in 0..<Self.total {
            let isGuessed = index < Self.guessed
            var place = Int.random(in: 0..<10, using: &random) < 7 ? spots.randomElement(using: &random) : nil
            var day = Int.random(in: 0..<1_100, using: &random)
            // 여행 150번: 한 번 간 먼 곳에서 확실한 사진 4장과 짐작 사진 2장. 추천이 실제로 나오는 몫이다.
            let trip = isGuessed ? (index < 300 ? index / 2 : nil) : (index < Self.guessed + 600 ? (index - Self.guessed) / 4 : nil)
            if let trip {
                place = Coordinate(lat: 34 + Double(trip) * 0.03, lng: 128.5)
                day = trip * 7
            }
            let photo = DateSuggesterTests.photo(
                "p\(index)", day: day, hour: Double.random(in: 0..<24, using: &random),
                at: place, origin: isGuessed ? .film : .exif
            )
            photos.append(photo)
            if Int.random(in: 0..<10, using: &random) < 3 {
                photoTags.append(PhotoTag(photoId: photo.id, tagId: people.randomElement(using: &random)!))
            }
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "measure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let ledger = AnalysisLedger(file: file.appending(path: "ledger.sqlite"))
        let rows = photos.map { (photoId: $0.id, result: FeaturePrintAnalyzer.encode(random.unitVector())) }
        try await ledger.record(rows, step: FeaturePrintAnalyzer.step, version: FeaturePrintAnalyzer.version)
        let input = DateSuggestionScan.Input(photos: photos, photoTags: photoTags, faces: [], peopleTags: Set(people))

        let memoryBefore = Self.footprint()
        let scan = DateSuggestionScan(cacheFile: DateSuggestionScan.standardFile(next: ledger))
        let clock = ContinuousClock()
        let start = clock.now
        var firstShown: Duration?
        var shownCount = 0
        var peak = memoryBefore
        await scan.run(input, ledger: ledger) { found in
            if firstShown == nil, !found.isEmpty { firstShown = clock.now - start }
            shownCount = found.count
            peak = max(peak, Self.footprint())
        }
        let full = clock.now - start
        #expect(scan.comparedCount == Self.guessed)

        let again = clock.now
        await scan.run(input, ledger: ledger) { _ in }
        let cached = clock.now - again
        #expect(scan.comparedCount == Self.guessed)

        for _ in 0..<100 where !FileManager.default.fileExists(atPath: DateSuggestionScan.standardFile(next: ledger).path()) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let reopenedStart = clock.now
        let reopened = DateSuggestionScan(cacheFile: DateSuggestionScan.standardFile(next: ledger))
        await reopened.run(input, ledger: ledger) { _ in }
        let relaunch = clock.now - reopenedStart
        #expect(reopened.comparedCount == 0)

        let plainStart = clock.now
        let plain = DateSuggestionScan(cacheFile: nil)
        await plain.run(input, ledger: nil) { _ in }
        print("MEASURE without-vectors=\(clock.now - plainStart)")
        print("""
        MEASURE date-suggestion-scan photos=\(Self.total) guessed=\(Self.guessed) suggested=\(shownCount)
        MEASURE first-shown=\(firstShown.map { "\($0)" } ?? "none") full=\(full) cached-rerun=\(cached) relaunch-from-file=\(relaunch)
        MEASURE memory-before=\(memoryBefore / 1_048_576)MB peak=\(peak / 1_048_576)MB delta=\((peak - memoryBefore) / 1_048_576)MB
        """)
    }

    /// 앱이 쓰는 메모리(phys_footprint). Xcode의 메모리 막대와 같은 값이다.
    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
}
