import AVFoundation
import Observation

/// 사진 화면에서 트는 동영상. 보이는 장 하나의 것만 들고, 재생을 눌렀을 때만 받기 시작한다(docs/PLAN.md "사진 화면의 동영상 재생").
/// 원본은 다 받지 않고 필요한 부분만 조각으로 받는다(`OriginalStream`). 편집한 동영상은 줄인 길이와 돌리기, 반전, 자르기를 입혀 튼다.
@MainActor @Observable
final class PhotoVideos {
    /// 재생기를 만드는 중, 다 만듦, 틀지 못함.
    enum Phase: Equatable {
        case preparing
        case ready
        case failed
    }

    /// 재생기를 들고 있는 사진과 그때의 편집. 다른 사진이나 다른 편집이면 이 재생기를 쓰지 않는다.
    private(set) var photoId: Photo.ID?
    private(set) var editJson: String?
    private var stage: Phase?
    /// 재생 중에 받다가 끊겨도 틀지 못한 것으로 본다.
    var phase: Phase? { stage == .ready && player?.hasFailed == true ? .failed : stage }
    /// 다 만든 재생기. 재생 중에 실패해도 다시 틀 자리를 알려고 놓지 않는다.
    private(set) var player: VideoEditPlayer?
    /// 재생할 범위(ms). 줄인 동영상이면 줄인 범위다.
    private(set) var startMs = 0
    private(set) var endMs = 0
    /// 진행 막대를 끄는 중이다. 그동안 장을 넘기거나 정보를 올리지 않는다.
    /// 끄는 중에 틀지 못하게 되면 막대가 화면에서 빠지며 손을 뗐다는 알림이 오지 않을 수 있어, `.ready`일 때만 끄는 중으로 본다.
    var isScrubbing: Bool { scrubbing && phase == .ready }
    private var scrubbing = false
    /// 막대를 잡기 전에 재생 중이었는지. 놓으면 이어 튼다.
    private var wasPlaying = false
    /// 가운데 버튼과 진행 막대를 보이는지. 재생하는 동안 잠시 뒤 숨고, 누르면 다시 나온다.
    private(set) var showsControls = true
    /// 손댄 횟수. 숨기는 시계를 다시 센다.
    private(set) var touches = 0
    var isMuted = false {
        didSet { player?.player.isMuted = isMuted }
    }

    private let open: @MainActor (Photo) -> StreamedVideo
    private var video: StreamedVideo?
    private var preparing: Task<Void, Never>?
    /// 다시 틀 때 이어 갈 자리.
    private var resumeMs: Int?

    init(open: @escaping @MainActor (Photo) -> StreamedVideo) {
        self.open = open
    }

    convenience init(repository: any PhotoRepository) {
        if !Self.leftoversRemoved {
            Self.leftoversRemoved = true
            try? FileManager.default.removeItem(at: CopiedOriginalStream.directory)
        }
        self.init { photo in StreamedVideo(photo: photo, stream: repository.originalStream(of: photo)) }
    }

    /// 재생하다 앱이 꺼지면 받아 둔 사본을 지울 사람이 없다. 앱을 켠 뒤 처음 사진 화면을 열 때 한 번 비운다.
    private static var leftoversRemoved = false

    /// 이 사진의 재생기가 지금 편집으로 만들어져 있는지.
    func isActive(_ photo: Photo) -> Bool { photoId == photo.id && editJson == photo.editJson && phase != nil }

    func isPlaying(_ photo: Photo) -> Bool { isActive(photo) && player?.isPlaying == true }

    /// 재생 범위 안에서 지난 시간과 남은 시간(ms).
    var elapsedMs: Int { max(0, (player?.currentMs ?? startMs) - startMs) }
    var remainingMs: Int { max(0, endMs - (player?.currentMs ?? startMs)) }
    var lengthMs: Int { max(0, endMs - startMs) }

    /// 가운데 버튼. 처음이면 받기 시작하고, 틀고 있으면 멈추고, 멈춰 있으면 튼다.
    func toggle(_ photo: Photo) {
        guard photo.isVideoFile else { return }
        touch()
        if !isActive(photo) || phase == .failed { return start(photo) }
        // 만드는 중에 다시 누르면 그대로 기다린다.
        guard phase == .ready, let player else { return }
        if player.isPlaying { player.pause() } else { player.play(from: startMs, to: endMs) }
    }

    func pause() { player?.pause() }

    /// 다른 장으로 넘겼거나, 정보를 올렸거나, 화면이나 앱을 떠났다. 멈추고 재생기와 받던 조각을 놓는다.
    func release() {
        preparing?.cancel()
        preparing = nil
        player?.stop()
        video?.cancel()
        player = nil
        video = nil
        photoId = nil
        editJson = nil
        stage = nil
        resumeMs = nil
        scrubbing = false
        wasPlaying = false
        showsControls = true
        Self.deactivateAudio()
    }

    /// 진행 막대를 잡았다. 재생 중이면 멈췄다가 놓을 때 이어 튼다.
    func beginScrub() {
        guard phase == .ready, let player else { return }
        scrubbing = true
        wasPlaying = player.isPlaying
        // 끄는 동안은 멈춰 그 자리를 보인다. 놓으면 이어 튼다.
        if wasPlaying { player.pause() }
        touch()
    }

    /// 재생 범위 안의 `elapsedMs` 자리를 보인다.
    func scrub(to elapsedMs: Int) {
        guard phase == .ready, let player else { return }
        player.seek(to: startMs + min(max(0, elapsedMs), lengthMs))
    }

    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        if wasPlaying, phase == .ready, let player { player.play(from: startMs, to: endMs) }
        wasPlaying = false
        touch()
    }

    /// 화면을 눌렀다. 컨트롤이 숨어 있으면 보이고, 보이면 숨긴다(사진 앱과 같다).
    func toggleControls() {
        showsControls.toggle()
        touches += 1
    }

    /// 가만히 두었다. 재생 중이면 컨트롤을 숨긴다.
    func hideControlsIfPlaying() {
        guard player?.isPlaying == true, !isScrubbing else { return }
        showsControls = false
    }

    private func touch() {
        showsControls = true
        touches += 1
    }

    /// 재생기를 만들고 편집을 입힌 뒤 틀기 시작한다. 그사이 넘기거나 편집이 바뀌면 버린다.
    private func start(_ photo: Photo) {
        let resume = isActive(photo) ? (resumeMs ?? player?.currentMs) : nil
        release()
        photoId = photo.id
        editJson = photo.editJson
        stage = .preparing
        resumeMs = resume
        let video = open(photo)
        self.video = video
        preparing = Task { [weak self] in
            do {
                let player = try await VideoEditPlayer(asset: video.asset)
                let range = try await Self.prepare(player, for: photo)
                guard let self, !Task.isCancelled, self.photoId == photo.id, self.editJson == photo.editJson else {
                    player.stop()
                    return
                }
                self.player = player
                (startMs, endMs) = range
                player.player.isMuted = isMuted
                stage = .ready
                preparing = nil
                Self.activateAudio()
                if let resume = resumeMs, resume > startMs, resume < endMs - 50 { player.seek(to: resume) }
                resumeMs = nil
                player.play(from: startMs, to: endMs)
            } catch {
                guard let self, !Task.isCancelled, self.photoId == photo.id else { return }
                video.cancel()
                stage = .failed
                preparing = nil
            }
        }
    }

    /// 편집을 입히고 재생할 범위를 정한다. 앱이 모르는 편집이면 사진처럼 원본 그대로 처음부터 끝까지 튼다(docs/PHOTO_EDIT.md 1-6).
    /// 편집을 입히지 못하면 편집 전 모습을 틀지 않고 던진다.
    static func prepare(_ player: VideoEditPlayer, for photo: Photo) async throws -> (Int, Int) {
        guard case .edited(let edit) = photo.edit else {
            try await player.show(PhotoEdit(), makesFrames: false)
            return (0, player.fileMs)
        }
        try await player.show(edit, makesFrames: false)
        let range = VideoEditCopyMaker.timeRange(of: edit.trim, fileMs: player.fileMs)
        return (VideoTrim.milliseconds(range.start), VideoTrim.milliseconds(range.end))
    }

    /// 사진 앱처럼 무음 모드에서도 소리를 내고, 다른 앱의 음악은 멈춘다. 놓으면 다른 앱이 이어 틀게 알린다.
    private static func activateAudio() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    private static func deactivateAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
