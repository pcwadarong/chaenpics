import Foundation

/// 그리드에서 보이는 칸의 앞뒤 한 화면만큼 작은 썸네일 파일을 가까운 것부터 미리 받는다(docs/CACHING.md 7절).
/// 1만 6천 장을 다 받지 않고 이 범위로 묶는다. 다 받으면 Worker 요청이 1만 6천 개라 하루 한도의 16%다.
/// 빠르게 스크롤해 범위를 벗어난 사진의 받기는 취소한다. 같은 파일을 칸이 받고 있으면 그 받기는 이어진다(`SharedDownloads`).
@MainActor
final class ThumbnailPrefetch {
    private var running: [Photo.ID: Task<Void, Never>] = [:]
    /// 아직 시작하지 않은 사진. 앞쪽이 보이는 영역에 가깝다.
    private var waiting: [Photo.ID] = []
    /// 이 범위에서 이미 받아 본 사진. 범위가 조금 움직일 때마다 같은 사진을 다시 묻지 않는다.
    private var done: Set<Photo.ID> = []
    private var prefetch: (@Sendable (Photo.ID) async -> Void)?

    /// 보이는 영역 위아래로 화면 이만큼을 받는다.
    static let screens: CGFloat = 1
    /// 한꺼번에 받는 수. 보이는 칸의 받기와 같은 연결을 나눠 쓰므로 적게 둔다.
    static let concurrency = 4

    /// `photoIds`는 가까운 것부터 둔다. `prefetch`는 사진 한 장의 파일을 받는다(`PhotoRepository.prefetchThumbnail`).
    func update(_ photoIds: [Photo.ID], prefetch: @escaping @Sendable (Photo.ID) async -> Void) {
        let window = Set(photoIds)
        for id in Set(running.keys).subtracting(window) { running.removeValue(forKey: id)?.cancel() }
        done.formIntersection(window)
        self.prefetch = prefetch
        waiting = photoIds.filter { running[$0] == nil && !done.contains($0) }
        startWaiting()
    }

    private func startWaiting() {
        guard let prefetch else { return }
        while running.count < Self.concurrency, !waiting.isEmpty {
            let id = waiting.removeFirst()
            running[id] = Task(priority: .utility) { [weak self] in
                await prefetch(id)
                guard !Task.isCancelled, let self else { return }
                running[id] = nil
                done.insert(id)
                startWaiting()
            }
        }
    }

    func cancelAll() {
        for task in running.values { task.cancel() }
        running = [:]
        waiting = []
        done = []
    }

    /// 받는 중인 사진. 테스트가 본다.
    var prefetching: Set<Photo.ID> { Set(running.keys) }

    /// 보이는 영역 위아래 `screens`만큼에 걸치는 칸의 사진을 보이는 영역에 가까운 것부터 둔다.
    /// 보이는 칸은 칸이 직접 받으므로 넣지 않는다. 넣으면 빈 캐시에서 6칸, 10칸일 때 보이는 칸이 미리 받기 뒤에 줄 선다.
    static func photoIds(around viewport: VisibleSections.Viewport, in sections: [PhotoGridSection], tops: SectionTops) -> [Photo.ID] {
        let top = -viewport.gridTop
        let rings = 4
        let step = viewport.height * screens / CGFloat(rings)
        var seen: Set<Photo.ID> = []
        var ids: [Photo.ID] = []
        for ring in 0...rings {
            let reach = step * CGFloat(ring)
            let window = (top - reach)...(top + viewport.height + reach)
            for index in tops.indices(overlapping: window) where sections.indices.contains(index) {
                let section = sections[index]
                for cell in section.cells[tops.cells(of: section, overlapping: window).clamped(to: section.cells.indices)]
                where seen.insert(cell.photo.id).inserted && ring > 0 {
                    ids.append(cell.photo.id)
                }
            }
        }
        return ids
    }
}
