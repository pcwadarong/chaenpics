import Foundation
import Testing
import UIKit
@testable import Chaenpics

extension Loader {
    var isFailed: Bool {
        if case .failed = state { true } else { false }
    }
}

/// 부른 순서대로 번호를 받고, 그 번호가 열릴 때까지 기다린다.
actor Gate {
    private(set) var calls = 0
    private var opened: Set<Int> = []

    func enter() async -> Int {
        calls += 1
        let call = calls
        // 시간 제한에 걸린 테스트가 끝나도록 취소되면 나간다.
        while !opened.contains(call), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        return call
    }

    func open(_ call: Int) { opened.insert(call) }

    func waitForCalls(_ count: Int) async {
        while calls < count, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
    }
}

actor Counter {
    private(set) var count = 0

    func next() -> Int {
        count += 1
        return count
    }
}

/// 폴더 목록을 몇 번째로 읽는지에 따라 늦게 돌려주거나 실패한다.
/// 늦게 돌려주는 값은 부른 순간의 것이라, 그 뒤에 만든 폴더가 들어 있지 않다.
struct ScriptedRepository: PhotoRepository {
    enum Step {
        case normal, wait, fail
    }

    let base: MockPhotoRepository
    let gate = Gate()
    let reads = Counter()
    private let step: @Sendable (_ read: Int) -> Step

    init(base: MockPhotoRepository, step: @escaping @Sendable (_ read: Int) -> Step) {
        self.base = base
        self.step = step
    }

    func folders() async throws -> [Folder] {
        let folders = try await base.folders()
        switch step(await reads.next()) {
        case .normal: break
        case .wait: _ = await gate.enter()
        case .fail: throw URLError(.notConnectedToInternet)
        }
        return folders
    }

    func inboxFolderId() async throws -> Folder.ID { try await base.inboxFolderId() }
    func createFolder(name: String, parentId: Folder.ID?) async throws -> Folder {
        try await base.createFolder(name: name, parentId: parentId)
    }
    func allPhotos() async throws -> [Photo] { try await base.allPhotos() }
    func photos(in folderId: Folder.ID) async throws -> [Photo] { try await base.photos(in: folderId) }
    func photo(id: Photo.ID) async throws -> Photo { try await base.photo(id: id) }
    func memos() async throws -> [Memo] { try await base.memos() }
    func tags() async throws -> [Chaenpics.Tag] { try await base.tags() }
    func photoTags() async throws -> [PhotoTag] { try await base.photoTags() }
    func similarGroups() async throws -> [SimilarGroup] { try await base.similarGroups() }
    func similarMembers() async throws -> [SimilarMember] { try await base.similarMembers() }
    func thumbnail(for photoId: Photo.ID, size: ThumbnailSize) async throws -> UIImage {
        try await base.thumbnail(for: photoId, size: size)
    }
}

@MainActor
func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<2_000 {
        if await condition() { return }
        try await Task.sleep(for: .milliseconds(1))
    }
    Issue.record("2초 안에 조건이 맞지 않았다")
}
