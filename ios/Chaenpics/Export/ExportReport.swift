/// 만든 파일과, 공유하기 전에 사용자가 알아야 할 것.
struct ExportReport: Sendable {
    /// 같은 까닭으로 묶은 사진.
    struct Problem: Identifiable, Hashable, Sendable {
        let message: String
        let fileNames: [String]

        var id: String { message }
    }

    let result: ExportResult
    let settings: ExportSettings
    let pickedCount: Int
    /// 사진을 먼저 공유한 뒤 따로 줄인 영상의 결과.
    let isVideos: Bool
    /// 넣지 못한 사진.
    let missing: [Problem]
    /// 넣었지만 고른 대로 하지 못한 사진.
    let notices: [Problem]

    init(result: ExportResult, settings: ExportSettings, picked: [Photo], goneIds: Set<Photo.ID>, isVideos: Bool = false) {
        self.result = result
        self.settings = settings
        pickedCount = picked.count
        self.isVideos = isVideos
        let names = picked.values(of: \.fileName)
        let gone = picked.filter { goneIds.contains($0.id) }.map { (ExportText.notFound, $0.id) }
        missing = Self.grouped(gone + result.failures.map { ($0.reason.message, $0.photoId) }, names: names)
        notices = Self.grouped(
            result.exported.flatMap { exported in exported.notices.map { ($0.message, exported.photoId) } }, names: names
        )
    }

    var exportedCount: Int { result.exported.count }
    var missingCount: Int { pickedCount - exportedCount }
    /// 알릴 것이 없을 때만 바로 공유 시트를 연다.
    var isComplete: Bool { missingCount == 0 && notices.isEmpty }

    var title: String {
        if exportedCount == 0 { return isVideos ? "내보낼 수 있는 영상이 없어요" : "내보낼 수 있는 사진이 없어요" }
        if missingCount > 0 { return "\(count(pickedCount)) 중 \(count(exportedCount, isFirst: false))만 만들었어요" }
        return isVideos ? "\(count(exportedCount))를 모두 줄였어요" : "\(count(exportedCount))을 모두 만들었어요"
    }

    var shareTitle: String {
        missingCount > 0
            ? "\(count(missingCount)) 빼고 \(count(exportedCount, isFirst: false)) 공유하기" : "\(count(exportedCount)) 공유하기"
    }

    /// "3장", "영상 3개". 한 문장에 영상이 두 번 나오면 뒤에서는 "3개"만 쓴다.
    private func count(_ count: Int, isFirst: Bool = true) -> String {
        guard isVideos else { return count.photoCountText }
        return isFirst ? "영상 \(count.countText)개" : "\(count.countText)개"
    }

    private static func grouped(_ items: [(message: String, photoId: Photo.ID)], names: [Photo.ID: String]) -> [Problem] {
        let photoIds = Dictionary(grouping: items, by: \.message)
        var seen: Set<String> = []
        return items.map(\.message).filter { seen.insert($0).inserted }.map { message in
            Problem(message: message, fileNames: photoIds[message, default: []].compactMap { names[$0.photoId] })
        }
    }
}
