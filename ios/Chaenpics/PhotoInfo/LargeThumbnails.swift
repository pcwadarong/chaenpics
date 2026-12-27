import Observation
import UIKit

/// 큰 썸네일을 보이는 사진과 그 앞뒤만 들고 있는다. 한 장이 10MB 가까이 돼서 지나간 사진을 놓아 주지 않으면
/// 넘기는 만큼 메모리가 찬다. 편집한 사진은 편집을 입힌 그림을 든다(docs/PHOTO_EDIT.md 2절).
@MainActor @Observable
final class LargeThumbnails {
    private(set) var images: [Photo.ID: Loadable<UIImage>] = [:]

    private let fetch: @Sendable (Photo.ID, String?) async throws -> UIImage
    private var reads: [Photo.ID: Task<Void, Never>] = [:]
    /// 들고 있는(읽는 중 포함) 그림에 입힌 편집. 사진의 편집이 이와 다르면 다시 읽는다.
    private var readEdits: [Photo.ID: String?] = [:]

    init(fetchEdited: @escaping @Sendable (Photo.ID, String?) async throws -> UIImage) {
        self.fetch = fetchEdited
    }

    /// 편집과 상관없이 같은 그림을 주는 테스트용.
    convenience init(fetch: @escaping @Sendable (Photo.ID) async throws -> UIImage) {
        self.init { id, _ in try await fetch(id) }
    }

    convenience init(repository: any PhotoRepository) {
        self.init { try await repository.editedThumbnail(for: $0, editJson: $1, size: .large) }
    }

    /// `edit`는 사진의 `editJson`이다. 사진 정보를 아직 읽지 못했으면 nil을 주고, 읽은 뒤에 다시 부르면 편집한 그림으로 바꾼다.
    func show(_ photoId: Photo.ID, in photoIds: [Photo.ID], edit: (Photo.ID) -> String? = { _ in nil }) {
        guard let index = photoIds.firstIndex(of: photoId) else { return }
        // 보이는 사진부터 읽는다.
        let nearby = [index, index + 1, index - 1].filter(photoIds.indices.contains).map { photoIds[$0] }
        for id in Set(images.keys).subtracting(nearby) { release(id) }
        for id in nearby {
            let editJson = edit(id)
            if images[id] == nil || readEdits[id] != editJson { read(id, editJson: editJson) }
        }
    }

    func retry(_ photoId: Photo.ID) {
        guard case .failed = images[photoId] else { return }
        read(photoId, editJson: readEdits[photoId] ?? nil)
    }

    func releaseAll() {
        for id in images.keys { release(id) }
    }

    private func release(_ photoId: Photo.ID) {
        reads.removeValue(forKey: photoId)?.cancel()
        images[photoId] = nil
        readEdits[photoId] = nil
    }

    /// 편집만 바뀐 사진은 새 그림이 올 때까지 앞의 그림을 그대로 보인다.
    private func read(_ photoId: Photo.ID, editJson: String?) {
        reads.removeValue(forKey: photoId)?.cancel()
        if case .loaded = images[photoId] {} else { images[photoId] = .loading }
        readEdits[photoId] = editJson
        reads[photoId] = Task { [weak self, fetch] in
            let image = try? await fetch(photoId, editJson)
            // 놓아 준 뒤에 끝난 읽기가 다시 넣지 않게 한다.
            guard !Task.isCancelled, let self else { return }
            images[photoId] = image.map { .loaded($0) } ?? .failed
            reads[photoId] = nil
        }
    }
}
