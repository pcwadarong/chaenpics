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
    /// 넣지 못한 사진.
    let missing: [Problem]
    /// 넣었지만 고른 대로 하지 못한 사진.
    let notices: [Problem]

    init(result: ExportResult, settings: ExportSettings, picked: [Photo], goneIds: Set<Photo.ID>) {
        self.result = result
        self.settings = settings
        pickedCount = picked.count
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
        if exportedCount == 0 { return "내보낼 수 있는 사진이 없어요" }
        if missingCount > 0 { return "\(pickedCount.photoCountText) 중 \(exportedCount.photoCountText)만 만들었어요" }
        return "\(exportedCount.photoCountText)을 모두 만들었어요"
    }

    var shareTitle: String {
        missingCount > 0
            ? "\(missingCount.photoCountText) 빼고 \(exportedCount.photoCountText) 공유하기" : "\(exportedCount.photoCountText) 공유하기"
    }

    private static func grouped(_ items: [(message: String, photoId: Photo.ID)], names: [Photo.ID: String]) -> [Problem] {
        let photoIds = Dictionary(grouping: items, by: \.message)
        var seen: Set<String> = []
        return items.map(\.message).filter { seen.insert($0).inserted }.map { message in
            Problem(message: message, fileNames: photoIds[message, default: []].compactMap { names[$0.photoId] })
        }
    }
}
