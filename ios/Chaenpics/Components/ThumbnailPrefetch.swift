import Foundation

/// 그리드에서 보이는 칸의 앞뒤 한 화면만큼 작은 썸네일 파일을 미리 받는다(docs/CACHING.md 7절).
/// 1만 6천 장을 다 받지 않고 이 범위로 묶는다. 다 받으면 Worker 요청이 1만 6천 개라 하루 한도의 16%다.
/// 빠르게 스크롤해 범위를 벗어난 사진의 받기는 취소한다. 같은 파일을 칸이 받고 있으면 그 받기는 이어진다(`SharedDownloads`).
@MainActor
final class ThumbnailPrefetch {
    private var running: [Photo.ID: Task<Void, Never>] = [:]
    /// 이 범위에서 이미 받아 본 사진. 범위가 조금 움직일 때마다 같은 사진을 다시 묻지 않는다.
    private var done: Set<Photo.ID> = []

    /// 보이는 영역 위아래로 화면 이만큼을 받는다.
    static let screens: CGFloat = 1

    /// `prefetch`는 사진 한 장의 파일을 받는다(`PhotoRepository.prefetchThumbnail`).
    func update(_ photoIds: Set<Photo.ID>, prefetch: @escaping @Sendable (Photo.ID) async -> Void) {
        for id in Set(running.keys).subtracting(photoIds) { running.removeValue(forKey: id)?.cancel() }
        done.formIntersection(photoIds)
        for id in photoIds where running[id] == nil && !done.contains(id) {
            running[id] = Task(priority: .utility) { [weak self] in
                await prefetch(id)
                guard !Task.isCancelled, let self else { return }
                running[id] = nil
                done.insert(id)
            }
        }
    }

    func cancelAll() {
        for task in running.values { task.cancel() }
        running = [:]
        done = []
    }

    /// 받는 중인 사진. 테스트가 본다.
    var prefetching: Set<Photo.ID> { Set(running.keys) }

    /// 보이는 영역과 그 위아래 `screens`만큼에 걸치는 칸의 사진.
    static func photoIds(around viewport: VisibleSections.Viewport, in sections: [PhotoGridSection], tops: SectionTops) -> Set<Photo.ID> {
        let top = -viewport.gridTop
        let window = (top - viewport.height * screens)...(top + viewport.height * (1 + screens))
        var ids: Set<Photo.ID> = []
        for index in tops.indices(overlapping: window) where sections.indices.contains(index) {
            let section = sections[index]
            for cell in section.cells[tops.cells(of: section, overlapping: window).clamped(to: section.cells.indices)] {
                ids.insert(cell.photo.id)
            }
        }
        return ids
    }
}
