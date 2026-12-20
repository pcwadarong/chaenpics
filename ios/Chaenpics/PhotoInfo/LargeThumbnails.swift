import Observation
import UIKit

/// 큰 썸네일을 보이는 사진과 그 앞뒤만 들고 있는다. 한 장이 10MB 가까이 돼서 지나간 사진을 놓아 주지 않으면
/// 넘기는 만큼 메모리가 찬다.
@MainActor @Observable
final class LargeThumbnails {
    private(set) var images: [Photo.ID: Loadable<UIImage>] = [:]

    private let fetch: @Sendable (Photo.ID) async throws -> UIImage
    private var reads: [Photo.ID: Task<Void, Never>] = [:]

    init(fetch: @escaping @Sendable (Photo.ID) async throws -> UIImage) {
        self.fetch = fetch
    }

    convenience init(repository: any PhotoRepository) {
        self.init { try await repository.thumbnail(for: $0, size: .large) }
    }

    func show(_ photoId: Photo.ID, in photoIds: [Photo.ID]) {
        guard let index = photoIds.firstIndex(of: photoId) else { return }
        // 보이는 사진부터 읽는다.
        let nearby = [index, index + 1, index - 1].filter(photoIds.indices.contains).map { photoIds[$0] }
        for id in Set(images.keys).subtracting(nearby) { release(id) }
        for id in nearby where images[id] == nil { read(id) }
    }

    func retry(_ photoId: Photo.ID) {
        guard case .failed = images[photoId] else { return }
        read(photoId)
    }

    func releaseAll() {
        for id in images.keys { release(id) }
    }

    private func release(_ photoId: Photo.ID) {
        reads.removeValue(forKey: photoId)?.cancel()
        images[photoId] = nil
    }

    private func read(_ photoId: Photo.ID) {
        images[photoId] = .loading
        reads[photoId] = Task { [weak self, fetch] in
            let image = try? await fetch(photoId)
            // 놓아 준 뒤에 끝난 읽기가 다시 넣지 않게 한다.
            guard !Task.isCancelled, let self else { return }
            images[photoId] = image.map { .loaded($0) } ?? .failed
            reads[photoId] = nil
        }
    }
}
