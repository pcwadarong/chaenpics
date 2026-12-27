import Foundation
import SwiftUI
import Testing
@testable import Chaenpics

/// 사진 화면에서 라이브 포토를 길게 누르면 그 사진의 짧은 영상만 재생한다.
@MainActor
struct LiveVideosTests {
    private let directory = URL.temporaryDirectory.appending(path: "live-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let first = Self.live("a")
    private let second = Self.live("b")

    private static func live(_ id: String) -> Photo {
        Photo.exported(id, data: Data(id.utf8), liveVideo: Data("영상 \(id)".utf8))
    }

    /// 받기를 `gate`에서 멈춰 둔다. 받은 파일에는 어느 사진의 것인지 적는다.
    private func videos(gate: Gate? = nil, failing: Set<Photo.ID> = []) -> LiveVideos {
        LiveVideos(directory: directory) { photo, url in
            if let gate { _ = await gate.enter() }
            if failing.contains(photo.id) { throw URLError(.notConnectedToInternet) }
            try Data(photo.id.utf8).write(to: url)
        }
    }

    private func loadedId(_ videos: LiveVideos) throws -> String? {
        guard case .loaded(let url) = videos.video else { return nil }
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }

    @Test("길게 누르면 받은 뒤 재생하고, 손을 떼면 바로 멈춰야 한다")
    func holdAndRelease() async throws {
        let gate = Gate()
        let videos = videos(gate: gate)
        videos.hold(first, true)
        #expect(!videos.isPlaying(first.id))

        await gate.waitForCalls(1)
        await gate.open(1)
        try await waitUntil { videos.isPlaying(first.id) }
        #expect(try loadedId(videos) == "a")

        videos.hold(first, false)
        #expect(!videos.isPlaying(first.id))
        // 다시 누르면 받지 않고 바로 재생한다.
        videos.hold(first, true)
        #expect(videos.isPlaying(first.id))
        #expect(await gate.calls == 1)
    }

    @Test("받는 동안 손을 떼면, 다 받은 뒤에 재생하지 않아야 한다")
    func releasedWhileLoading() async throws {
        let gate = Gate()
        let videos = videos(gate: gate)
        videos.hold(first, true)
        await gate.waitForCalls(1)
        videos.hold(first, false)
        await gate.open(1)
        try await waitUntil { if case .loaded = videos.video { true } else { false } }
        #expect(!videos.isPlaying(first.id))
    }

    @Test("받는 동안 다른 사진으로 넘기면, 먼저 사진의 영상이 넘긴 사진에서 재생되지 않아야 한다")
    func movedWhileLoading() async throws {
        let gate = Gate()
        let videos = videos(gate: gate)
        videos.hold(first, true)
        await gate.waitForCalls(1)
        videos.release()
        videos.hold(second, true)
        await gate.waitForCalls(2)

        // 먼저 사진의 받기가 늦게 끝난다.
        await gate.open(1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(videos.video.map { if case .loading = $0 { true } else { false } } == true)
        #expect(!videos.isPlaying(second.id))

        await gate.open(2)
        try await waitUntil { videos.isPlaying(second.id) }
        #expect(try loadedId(videos) == "b")
        #expect(!videos.isPlaying(first.id))
    }

    @Test("넘기거나 닫으면, 받은 영상 파일을 지워야 한다")
    func releaseRemovesFile() async throws {
        let videos = videos()
        videos.hold(first, true)
        try await waitUntil { videos.isPlaying(first.id) }
        guard case .loaded(let url) = videos.video else { Issue.record("받지 못했다"); return }

        videos.release()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(videos.photoId == nil && !videos.isPlaying(first.id))
    }

    @Test("받지 못하면 그 사진에 알리고, 다시 누르면 다시 받아야 한다")
    func retryAfterFailure() async throws {
        let gate = Gate()
        let videos = LiveVideos(directory: directory) { photo, url in
            // 첫 받기만 실패한다.
            if await gate.enter() == 1 { throw URLError(.notConnectedToInternet) }
            try Data(photo.id.utf8).write(to: url)
        }
        await gate.open(1)
        await gate.open(2)
        videos.hold(first, true)
        try await waitUntil { videos.failed(first.id) }
        #expect(!videos.failed(second.id))
        #expect(!videos.isPlaying(first.id))

        videos.hold(first, false)
        videos.hold(first, true)
        try await waitUntil { videos.isPlaying(first.id) }
        #expect(await gate.calls == 2)
    }

    @Test("영상이 끝나면, 누르고 있어도 사진으로 돌아가야 한다")
    func finishedReturnsToPhoto() async throws {
        let videos = videos()
        videos.hold(first, true)
        try await waitUntil { videos.isPlaying(first.id) }
        videos.finished(second.id)
        #expect(videos.isPlaying(first.id))
        videos.finished(first.id)
        #expect(!videos.isPlaying(first.id))
    }

    @Test("VoiceOver로 재생하면, 누르지 않아도 끝까지 재생해야 한다")
    func playOnce() async throws {
        let videos = videos()
        videos.playOnce(first)
        try await waitUntil { videos.isPlaying(first.id) }
        videos.hold(first, false)
        #expect(videos.isPlaying(first.id))
    }

    @Test("영상이 없는 사진은, 눌러도 받지 않아야 한다")
    func stillPhoto() async throws {
        let gate = Gate()
        let videos = videos(gate: gate)
        videos.hold(Photo.exported("still", kind: .live), true)
        videos.playOnce(Photo.exported("still", kind: .photo))
        #expect(videos.photoId == nil)
        #expect(await gate.calls == 0)
    }

    @Test("큰 사진에서 라이브 포토일 때, 라이브 포토로 읽고 VoiceOver 동작으로 재생해야 한다")
    func pagerShowsBadgeAndPlays() async throws {
        let videos = videos()
        let thumbnails = LargeThumbnails { _ in UIGraphicsImageRenderer(size: CGSize(width: 4, height: 3)).image { _ in } }
        var shownId = first.id
        let photos = [first.id: first, "still": Photo.exported("still")]
        let pager = PhotoPager(
            photoIds: [first.id, "still"], photoId: Binding { shownId } set: { shownId = $0 },
            thumbnails: thumbnails, liveVideos: videos, videos: .unavailable, original: ZoomedOriginal { _ in throw CancellationError() }, fill: 0, photo: { photos[$0] }
        )
        let screen = try HostedScreen(pager)
        // LIVE 표시는 버튼 안에 있어 따로 읽히지 않는다. 사진을 "라이브 포토"로 읽는다.
        let livePhoto = {
            screen.elements.first { $0.accessibilityLabel?.hasPrefix("라이브 포토") == true && !$0.accessibilityLabel!.hasSuffix("불러오는 중") }
        }
        try await waitUntil { livePhoto() != nil }

        let photo = try #require(livePhoto())
        let action = try #require(photo.accessibilityCustomActions?.first { $0.name == "라이브 포토 재생" })
        _ = action.actionHandler?(action)
        try await waitUntil { videos.isPlaying(first.id) }
    }
}

@MainActor
struct LiveVideoTapTests {
    @Test("길게 누르던 손을 뗀 직후의 누름만, 사진을 누른 것으로 치지 않아야 한다")
    func tapAfterHold() async throws {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 0) }
        let clock = Clock()
        let photo = Photo.exported("a", data: Data("a".utf8), liveVideo: Data("영상".utf8))
        let videos = LiveVideos(now: { clock.now }) { _, url in try Data().write(to: url) }
        #expect(!videos.ignoresTap(on: photo.id))

        videos.hold(photo, true)
        #expect(videos.ignoresTap(on: photo.id))
        videos.hold(photo, false)
        #expect(videos.ignoresTap(on: photo.id))
        #expect(!videos.ignoresTap(on: "other"))
        // 경계는 소수점 오차가 있어 넉넉히 지난 뒤를 본다.
        clock.now += LiveVideos.tapAfterHold * 2
        #expect(!videos.ignoresTap(on: photo.id))
    }
}

struct LivePhotoKeyTests {
    @Test("영상 키가 live/{sha256}.mov 모양일 때만, 영상이 있는 라이브 포토로 봐야 한다", arguments: [
        ("live/\(String(repeating: "a", count: 64)).mov", true),
        ("live/\(String(repeating: "A", count: 64)).mov", true),
        ("live/abc.mov", false),
        ("originals/\(String(repeating: "a", count: 64)).mov", false),
        ("live/\(String(repeating: "a", count: 64)).mp4", false),
    ])
    func keyShape(_ key: String, _ hasVideo: Bool) {
        var photo = Photo.exported("live", kind: .live)
        photo.liveVideoKey = key
        #expect(photo.hasLiveVideo == hasVideo)
        #expect(photo.badgeText == (hasVideo ? "LIVE" : nil))
        #expect(photo.spokenSummary.hasPrefix(hasVideo ? "라이브 포토" : "사진"))
        if hasVideo { #expect(photo.liveVideoSha256 == String(repeating: "a", count: 64)) }
    }

    @Test("라이브 포토가 아닌 사진에 키가 있을 때, 재생 표시를 하지 않아야 한다")
    func onlyLiveKind() {
        var photo = Photo.exported("a", kind: .photo)
        photo.liveVideoKey = "live/\(String(repeating: "a", count: 64)).mov"
        #expect(!photo.hasLiveVideo)
    }

    @Test("목데이터의 라이브 포토는 영상 키가 있고, 다른 사진에는 없어야 한다")
    func mockLibrary() throws {
        let photos = try MockLibrary.load().photos
        let live = photos.filter { $0.kind == .live }
        let others = photos.filter { $0.kind != .live }
        #expect(!live.isEmpty)
        #expect(live.filter { !$0.hasLiveVideo }.isEmpty)
        #expect(others.compactMap(\.liveVideoKey).isEmpty)
    }
}

@MainActor
struct LiveVideoLeftoverTests {
    @Test("앱이 꺼져 남은 영상이 있을 때, 비우면 폴더째 지워야 한다")
    func removesLeftovers() throws {
        let directory = URL.temporaryDirectory.appending(path: "live-leftover-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([1]).write(to: directory.appending(path: "old.mov"))
        LiveVideos.removeLeftovers(in: directory)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}
