import Foundation
import Observation

/// 사진 화면에서 길게 누른 라이브 포토의 짧은 영상. 보이는 사진 한 장의 것만 받아 둔다.
/// 처음 누를 때 받는다. 넘겨 보기만 하는 사진까지 받으면 그만큼 데이터를 쓴다.
@MainActor @Observable
final class LiveVideos {
    /// 받은 영상과 그 사진. 사진 id를 함께 들고 있어서, 넘긴 뒤에 끝난 받기가 다른 사진에서 재생되지 않는다.
    private(set) var photoId: Photo.ID?
    private(set) var video: Loadable<URL>?
    /// 지금 영상을 보여 주는지. 손을 떼거나 영상이 끝나면 사진으로 돌아간다.
    private(set) var isPlaying = false

    private let fetch: @Sendable (Photo, URL) async throws -> Void
    private let directory: URL
    private let now: @Sendable () -> Date
    private var isHolding = false
    private var holdEndedAt: Date?
    /// VoiceOver의 재생 동작은 누르고 있지 않아서 끝까지 재생한다.
    private var playsToEnd = false
    private var read: Task<Void, Never>?

    init(
        directory: URL = LiveVideos.standardDirectory,
        now: @escaping @Sendable () -> Date = { .now },
        fetch: @escaping @Sendable (Photo, URL) async throws -> Void
    ) {
        self.directory = directory
        self.now = now
        self.fetch = fetch
    }

    convenience init(repository: any PhotoRepository) {
        if !Self.leftoversRemoved {
            Self.leftoversRemoved = true
            Self.removeLeftovers()
        }
        self.init { try await repository.copyLiveVideo(of: $0, to: $1) }
    }

    static let standardDirectory = URL.temporaryDirectory.appending(path: "LiveVideos", directoryHint: .isDirectory)
    private static var leftoversRemoved = false

    /// 재생하다 앱이 꺼지면 받은 영상을 지울 사람이 없다. 앱을 켠 뒤 처음 사진 화면을 열 때 한 번 비운다.
    /// 그때는 아직 받은 영상이 없어서 쓰는 중인 파일을 지우지 않는다.
    static func removeLeftovers(in directory: URL = standardDirectory) {
        try? FileManager.default.removeItem(at: directory)
    }

    /// 이 사진의 영상이 지금 보이는지.
    func isPlaying(_ photoId: Photo.ID) -> Bool { isPlaying && self.photoId == photoId }

    /// 길게 누르던 손을 막 뗀 누름인지. 그 누름은 사진을 누른 것으로 치지 않는다.
    func ignoresTap(on photoId: Photo.ID) -> Bool {
        guard self.photoId == photoId else { return false }
        if isHolding { return true }
        return holdEndedAt.map { now().timeIntervalSince($0) < Self.tapAfterHold } ?? false
    }

    /// 손을 뗀 그 누름이 버튼에 닿는 데는 한 프레임쯤 걸린다. 길게 잡으면 바로 이어 누른 것까지 먹는다.
    static let tapAfterHold: TimeInterval = 0.15

    /// 이 사진의 영상을 받지 못했는지.
    func failed(_ photoId: Photo.ID) -> Bool {
        guard self.photoId == photoId, case .failed = video else { return false }
        return true
    }

    /// 누르기 시작하면 받고, 받은 뒤에도 누르고 있으면 재생한다. 손을 떼면 바로 멈춘다.
    func hold(_ photo: Photo, _ isHolding: Bool) {
        guard photo.hasLiveVideo else { return }
        if isHolding {
            prepare(photo)
            self.isHolding = true
            playsToEnd = false
            startIfReady()
        } else if photoId == photo.id {
            self.isHolding = false
            holdEndedAt = now()
            if !playsToEnd { isPlaying = false }
        }
    }

    /// 누르지 않고 끝까지 한 번 재생한다.
    func playOnce(_ photo: Photo) {
        guard photo.hasLiveVideo else { return }
        prepare(photo)
        playsToEnd = true
        startIfReady()
    }

    /// 영상이 끝났다. 누르고 있어도 사진으로 돌아간다(사진 앱과 같다).
    func finished(_ photoId: Photo.ID) {
        guard self.photoId == photoId else { return }
        isPlaying = false
        playsToEnd = false
    }

    /// 다른 사진으로 넘기거나 화면을 닫으면 받은 영상을 지운다.
    func release() {
        read?.cancel()
        read = nil
        if case .loaded(let url) = video { try? FileManager.default.removeItem(at: url) }
        photoId = nil
        video = nil
        isPlaying = false
        isHolding = false
        holdEndedAt = nil
        playsToEnd = false
    }

    private func prepare(_ photo: Photo) {
        if photoId != photo.id { release() }
        photoId = photo.id
        switch video {
        case .loaded, .loading: return
        case .failed, nil: load(photo)
        }
    }

    private func startIfReady() {
        guard case .loaded = video, isHolding || playsToEnd else { return }
        isPlaying = true
    }

    private func load(_ photo: Photo) {
        video = .loading
        let url = directory.appending(path: "\(UUID().uuidString).mov")
        read = Task { [weak self, fetch, directory] in
            let loaded: URL? = await {
                do {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    try await fetch(photo, url)
                    return url
                } catch {
                    try? FileManager.default.removeItem(at: url)
                    return nil
                }
            }()
            // 넘기거나 닫은 뒤에 끝난 받기는 버린다. 다른 사진에서 이 영상이 재생되면 안 된다.
            guard let self, !Task.isCancelled, photoId == photo.id else {
                if let loaded { try? FileManager.default.removeItem(at: loaded) }
                return
            }
            video = loaded.map { .loaded($0) } ?? .failed
            read = nil
            if loaded == nil { playsToEnd = false }
            startIfReady()
        }
    }
}
