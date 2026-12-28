import Foundation
import os
import UIKit

/// 서버 저장소가 사진 파일을 읽을 때 같이 쓰는 것. 저장소는 값 타입이라 복사돼도 같은 것을 보게 한 곳에 둔다(docs/CACHING.md 7절).
final class PhotoFileLoads: @unchecked Sendable {
    /// 풀어 둔 작은 썸네일. 스크롤해 돌아온 칸이 디스크에서 다시 읽고 다시 풀지 않게 한다.
    /// 키에 원본 해시와 편집 글자의 해시가 들어가서 다른 사진이나 편집 전의 그림을 꺼내지 않는다.
    let memory: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = PhotoFileLoads.memoryLimit
        return cache
    }()
    let downloads = SharedDownloads()
    let hashes = ContentHashes()

    static let memoryLimit = 100 * 1024 * 1024

    func remembered(_ key: String) -> UIImage? { memory.object(forKey: key as NSString) }

    func remember(_ image: UIImage, as key: String) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        memory.setObject(image, forKey: key as NSString, cost: Int(pixels) * 4)
    }
}

/// 받아 둔 목록에서 사진의 원본 해시를 찾는다. 1만 6천 장을 읽을 때마다 훑지 않게 사전으로 들고, 목록이 바뀌면 다시 만든다.
final class ContentHashes: Sendable {
    private struct Key: Equatable {
        let revision: String
        let photos: Int
        let trashed: Int
    }

    private struct State {
        var key: Key?
        var hashes: [Photo.ID: String] = [:]
        /// 모르는 id 때문에 다시 만든 목록. 같은 목록으로는 한 번만 다시 만든다.
        var missedIn: Key?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// 휴지통의 사진도 찾는다. 목록에 없는 사진이면 nil이다.
    func hash(of photoId: Photo.ID, in library: HTTPLibrary) -> String? {
        let key = Key(revision: library.revision, photos: library.photos.count, trashed: library.trashed.count)
        return state.withLock { state in
            if state.key != key { Self.rebuild(&state, key: key, from: library) }
            if let hash = state.hashes[photoId] { return hash }
            // `revision`과 장 수가 같아도 이 앱의 쓰기로 고친 목록은 사진이 바뀌었을 수 있다(`HTTPLibrarySync.apply`).
            guard state.missedIn != key else { return nil }
            Self.rebuild(&state, key: key, from: library)
            state.missedIn = key
            return state.hashes[photoId]
        }
    }

    private static func rebuild(_ state: inout State, key: Key, from library: HTTPLibrary) {
        var hashes: [Photo.ID: String] = [:]
        hashes.reserveCapacity(library.photos.count + library.trashed.count)
        for photo in library.photos { hashes[photo.id] = photo.sha256 }
        for trashed in library.trashed { hashes[trashed.photo.id] = trashed.photo.sha256 }
        state = State(key: key, hashes: hashes, missedIn: state.key == key ? state.missedIn : nil)
    }
}

/// 같은 파일을 여럿이 함께 받을 때 한 번만 받는다. 그리드 칸과 미리 받기가 같은 썸네일을 동시에 찾는 일이 잦다.
/// 기다리던 쪽이 모두 취소되면 받기도 멈춘다. 하나라도 남아 있으면 계속 받아서, 지나간 칸의 미리 받기를 취소해도
/// 보이는 칸의 받기는 끊기지 않는다.
actor SharedDownloads {
    private struct Entry {
        let id: UUID
        let task: Task<Void, any Error>
        var waiters: Int
    }

    private var running: [URL: Entry] = [:]

    func run(_ destination: URL, _ work: @escaping @Sendable () async throws -> Void) async throws {
        // 이미 멈춘 쪽이 새 받기를 열면 떠나기 전에 요청이 나간다.
        try Task.checkCancellation()
        let (id, task) = join(destination, work)
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { await self.leave(destination, id) }
        }
    }

    /// 지금 받는 수. 테스트가 본다.
    var count: Int { running.count }

    private func join(_ destination: URL, _ work: @escaping @Sendable () async throws -> Void) -> (UUID, Task<Void, any Error>) {
        if var entry = running[destination] {
            entry.waiters += 1
            running[destination] = entry
            return (entry.id, entry.task)
        }
        let id = UUID()
        let task = Task {
            do {
                try await work()
                self.finish(destination, id)
            } catch {
                self.finish(destination, id)
                throw error
            }
        }
        running[destination] = Entry(id: id, task: task, waiters: 1)
        return (id, task)
    }

    private func leave(_ destination: URL, _ id: UUID) {
        guard var entry = running[destination], entry.id == id else { return }
        entry.waiters -= 1
        guard entry.waiters <= 0 else {
            running[destination] = entry
            return
        }
        // 지금 멈추는 받기에 새로 오는 쪽이 붙지 않게 먼저 뺀다.
        running[destination] = nil
        entry.task.cancel()
    }

    private func finish(_ destination: URL, _ id: UUID) {
        if running[destination]?.id == id { running[destination] = nil }
    }
}
