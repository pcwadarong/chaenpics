import Foundation
import Observation
import UIKit

/// 설정을 고르고, 파일을 만들고, 공유하는 순서.
/// 설정은 파일이 없을 때만 바꿀 수 있다. 만든 파일을 지워야 설정으로 돌아가서, 예전 설정으로 만든 파일이 공유되지 않는다.
/// 영상을 줄이면 사진을 먼저 만들어 공유하고, 영상은 그 뒤에 하나씩 줄여 따로 공유한다. 영상이 오래 걸려도 사진을 기다리게 하지 않는다.
@MainActor @Observable
final class ExportForm: Identifiable {
    /// 한 번에 만들어 공유하는 묶음.
    struct Stage: Sendable {
        let photos: [Photo]
        let settings: ExportSettings
        /// 사진을 공유한 뒤 따로 줄이는 영상. 취소하면 다 줄인 영상은 남긴다.
        let isVideos: Bool
    }

    enum Phase {
        case choosing
        /// `step`은 지금 만드는 사진이 몇 번째인지. 아직 사진을 읽는 중이면 0이다.
        case making(step: Int)
        case made(ExportReport)
        /// 공유 시트가 파일을 읽고 있을 수 있어 지우지 않는다.
        case sharing(ExportReport)
        /// 사진 한 장을 클립보드에 넣으려고 원본을 받아 그리는 중.
        case copying
    }

    /// 시트를 열 때 읽는 값.
    struct Choices: Sendable {
        let folders: FolderTree
        var presets: [ExportPreset]
    }

    /// 고른 순서대로.
    let photos: [Photo]
    let choices: Loader<Choices>
    let presetForm = ExportPresetForm()
    private(set) var phase = Phase.choosing
    private(set) var errorMessage: String?
    /// 지금 만드는 묶음. 고르는 중이면 nil이다.
    private(set) var stage: Stage?
    /// 영상을 줄이는 동안 알릴 것. 앱을 벗어나 처음부터 다시 줄일 때 보인다.
    private(set) var makingNotice: String?
    /// 지금 줄이는 영상이 0에서 1까지 얼마나 됐는지.
    private(set) var videoProgress: Double?
    /// 연달아 끊겨서 다시 할지 기다리는 영상.
    private(set) var stoppedVideo: Photo?
    /// 영상을 줄이다 취소해서, 다 줄인 영상을 모으는 중.
    private(set) var isStopping = false
    let activity = AppActivity()
    private var nextStages: [Stage] = []
    /// 원본을 받기 시작한 사진. 앞 영상의 늦은 진행률을 거른다.
    private var makingPhotoId: Photo.ID?
    private var retryDecision: CheckedContinuation<Bool, Never>?
    private var savedDraft = ExportDraft()
    private var making: Task<Void, Never>?
    private var isClosed = false
    private let repository: any PhotoRepository
    private let workspace: URL
    private let compressVideo: VideoCompression.Compress
    private let pasteboard: UIPasteboard
    /// 클립보드에 넣었다. 시트가 보고 닫힌 뒤 알림을 띄운다.
    private(set) var didCopy = false

    init(
        photos: [Photo], repository: any PhotoRepository, workspace: URL = ExportWorkspace.url,
        compressVideo: @escaping VideoCompression.Compress = VideoCompressor.compress, pasteboard: UIPasteboard = .general
    ) {
        self.photos = photos
        self.pasteboard = pasteboard
        self.compressVideo = compressVideo
        self.repository = repository
        self.workspace = workspace
        choices = Loader {
            async let folders = repository.folders()
            async let presets = repository.exportPresets()
            return try await Choices(folders: FolderTree(folders: folders, photos: []), presets: presets)
        }
    }

    var isChoosing: Bool { if case .choosing = phase { true } else { false } }

    var draft: ExportDraft {
        get { savedDraft }
        set {
            guard isChoosing else { return }
            savedDraft = newValue
            errorMessage = nil
        }
    }

    var canMake: Bool { isChoosing && draft.settings != nil && !photos.isEmpty }

    /// 만든다. 알릴 것이 없으면 이어서 공유 시트를 연다.
    func make() {
        guard canMake, let settings = draft.settings else { return }
        let videoIds = Set(photos.filter { if case .compressVideo = settings.treatment(of: $0) { true } else { false } }.map(\.id))
        var videoSettings = settings
        // 영상은 ZIP에 넣지 않고 따로 준다. 다 줄일 때까지 사진 ZIP을 기다리게 하지 않는다.
        videoSettings.packaging = .each
        let photos = exportedPhotos
        let stages = [
            Stage(photos: photos.filter { !videoIds.contains($0.id) }, settings: settings, isVideos: false),
            Stage(photos: photos.filter { videoIds.contains($0.id) }, settings: videoSettings, isVideos: true),
        ]
        start(stages.filter { !$0.photos.isEmpty })
    }

    private func start(_ stages: [Stage]) {
        guard let stage = stages.first else { return }
        self.stage = stage
        nextStages = Array(stages.dropFirst())
        errorMessage = nil
        makingNotice = nil
        videoProgress = nil
        isStopping = false
        phase = .making(step: 0)
        making = Task {
            do {
                let report = try await export(stage)
                isStopping = false
                // 다 만든 순간에 취소했으면 만든 파일은 여기서만 지울 수 있다. 영상은 취소해도 다 줄인 것을 남긴다.
                guard !isClosed, !Task.isCancelled || stage.isVideos else { return report.result.discard() }
                if Task.isCancelled, report.exportedCount == 0 {
                    report.result.discard()
                    return finishStages()
                }
                phase = report.isComplete ? .sharing(report) : .made(report)
            } catch {
                isStopping = false
                guard !Task.isCancelled else {
                    // 영상은 cancel()이 단계를 두고 끝나기를 기다리니, 어디서 던졌든 여기서 마무리한다.
                    // 사진은 cancel()이 이미 설정으로 돌렸고 그 뒤에 다시 만들기 시작했을 수 있어 건드리지 않는다.
                    if stage.isVideos, !isClosed { finishStages() }
                    return
                }
                finishStages()
                errorMessage = Self.message(for: error)
            }
        }
    }

    /// 남은 묶음 없이 설정으로 돌아간다.
    private func finishStages() {
        phase = .choosing
        stage = nil
        nextStages = []
        stoppedVideo = nil
    }

    // MARK: 사진 복사

    /// 복사할 사진. 시트를 연 순간 고른 사진으로 정해져, 그 뒤 사진 화면을 넘겨도 바뀌지 않는다.
    var copyTarget: Photo? { PhotoClipboard.target(of: photos) }

    /// 원본을 받아 화면에 보이는 모습으로 그린 뒤 클립보드에 넣는다. 원본을 받지 못하면 썸네일로 대신하지 않고 알린다.
    func copyPhoto() {
        guard isChoosing, let target = copyTarget else { return }
        errorMessage = nil
        phase = .copying
        let (repository, workspace) = (repository, workspace)
        making = Task {
            do {
                // 날짜와 편집은 지금 값으로 그린다. 그 사이 휴지통으로 갔으면 복사하지 않는다.
                guard let latest = try await repository.photosToExport([target.id]).first(where: { $0.id == target.id }) else {
                    throw PhotoClipboard.Failure.gone
                }
                let jpeg = try await PhotoClipboard.make(latest, originals: repository, in: workspace)
                // 취소나 시트 닫기가 그리기와 엇갈려도 클립보드는 건드리지 않는다.
                guard !Task.isCancelled, !isClosed else { return }
                PhotoClipboard.put(jpeg, on: pasteboard)
                phase = .choosing
                didCopy = true
            } catch {
                guard !Task.isCancelled else { return }
                phase = .choosing
                errorMessage = Self.copyMessage(for: error)
            }
        }
    }

    private static func copyMessage(for error: any Error) -> String {
        if error.isOutOfSpace { return ExportText.copyOutOfSpace }
        switch error as? PhotoClipboard.Failure {
        case .gone: return ExportText.notFound
        case .originalDamaged: return ExportText.copyDamaged
        case .notMade: return ExportText.copyNotMade
        case .originalUnavailable, nil: return ExportText.copyUnavailable
        }
    }

    func cancel() {
        if case .copying = phase {
            making?.cancel()
            phase = .choosing
            return
        }
        guard case .making = phase else { return }
        making?.cancel()
        if stage?.isVideos == true, !isClosed {
            // 줄이던 영상만 멈추고, 다 줄인 영상은 모아서 보여 준다.
            isStopping = true
        } else {
            finishStages()
        }
    }

    /// 연달아 끊긴 영상을 다시 줄일지(true), 원본 화질로 넣을지(false) 고른다.
    func decideStoppedVideo(retry: Bool) {
        stoppedVideo = nil
        retryDecision?.resume(returning: retry)
        retryDecision = nil
    }

    private func askRetry(_ photo: Photo) async -> Bool {
        makingNotice = nil
        return await withTaskCancellationHandler {
            await withCheckedContinuation { decision in
                retryDecision = decision
                stoppedVideo = photo
            }
        } onCancel: {
            Task { @MainActor in self.decideStoppedVideo(retry: false) }
        }
    }

    /// 만든 파일을 지우고 설정으로 돌아간다.
    func chooseAgain() {
        guard case .made(let report) = phase else { return }
        report.result.discard()
        errorMessage = nil
        finishStages()
    }

    /// 사진을 하나도 만들지 못했을 때, 이유를 본 뒤 남은 영상으로 넘어간다.
    func continueToVideos() {
        guard case .made(let report) = phase, report.exportedCount == 0, !nextStages.isEmpty else { return }
        report.result.discard()
        start(nextStages)
    }

    func share() {
        guard case .made(let report) = phase, report.exportedCount > 0 else { return }
        errorMessage = nil
        phase = .sharing(report)
    }

    /// `files`의 공유가 끝났다. 마쳤으면 파일을 지우고, 남은 영상이 없으면 true를 돌려준다. 남은 영상이 있으면 이어서 줄인다.
    /// 그만뒀으면 다시 공유할 수 있게 남겨 둔다.
    @discardableResult
    func finishSharing(_ files: [URL], _ outcome: ShareOutcome) -> Bool {
        let report: ExportReport
        switch phase {
        case .sharing(let shared): report = shared
        // 공유 시트가 먼저 닫히고 저장이 나중에 끝나는 활동이 있다.
        case .made(let made) where outcome == .completed: report = made
        default: return false
        }
        // 앞에서 공유한 파일의 소식이 늦게 오면, 그 뒤에 새로 만든 파일을 지우지 않는다.
        guard report.result.files == files else { return false }
        if outcome == .completed || isClosed {
            report.result.discard()
            let next = nextStages
            finishStages()
            if outcome == .completed, !isClosed, !next.isEmpty {
                start(next)
                return false
            }
        } else {
            phase = .made(report)
            if outcome == .failed { errorMessage = ExportText.shareFailed }
        }
        return outcome == .completed
    }

    /// 시트가 닫혔다. 공유 중인 파일은 공유가 끝난 뒤에 지운다.
    func close() {
        isClosed = true
        cancel()
        chooseAgain()
    }

    func savePreset(_ settings: ExportSettings) -> Task<ExportPreset?, Never>? {
        presetForm.startSaving(settings) { [repository, choices] preset, replacing in
            let saved = try await repository.saveExportPreset(preset, replacing: replacing)
            choices.update { choices in
                if let index = choices.presets.firstIndex(where: { $0.id == saved.id }) {
                    choices.presets[index] = saved
                } else {
                    choices.presets.append(saved)
                }
            }
            return saved
        }
    }

    private func export(_ stage: Stage) async throws -> ExportReport {
        let photos = stage.photos
        // 시트를 열어 둔 사이에 휴지통으로 간 사진은 빼고, 날짜와 폴더는 지금 값으로 쓴다.
        async let folders = repository.folders()
        let latest = Dictionary(
            uniqueKeysWithValues: try await repository.photosToExport(Set(photos.map(\.id))).map { ($0.id, $0) }
        )
        let found = photos.compactMap { latest[$0.id] }
        // 남은 영상이 있으면 멈추지 않고, 사진이 모두 없어졌다는 결과를 보여 준 뒤 영상으로 넘어간다.
        guard !found.isEmpty || !nextStages.isEmpty else { throw AllPhotosGoneError() }

        let originals = CountedOriginals(base: repository) { [weak self] photo in await self?.advance(to: photo) }
        let activity = activity
        let videos = VideoCompression(
            compress: compressVideo,
            whileActive: { work in try await activity.whileActive(work) },
            restarting: { [weak self] _ in await self?.showRestarting() },
            shouldRetry: { [weak self] photo in await self?.askRetry(photo) ?? false },
            progress: { [weak self] photoId, value in Task { @MainActor in self?.showProgress(value, of: photoId) } }
        )
        let result = try await PhotoExporter(
            originals: originals, folders: try await folders, workspace: workspace, videos: videos,
            keepsDoneWhenCancelled: stage.isVideos
        ).export(found, settings: stage.settings)
        return ExportReport(
            result: result, settings: stage.settings, picked: photos,
            goneIds: Set(photos.map(\.id)).subtracting(found.map(\.id)), isVideos: stage.isVideos
        )
    }

    private func advance(to photo: Photo) {
        guard !Task.isCancelled, case .making(let step) = phase else { return }
        phase = .making(step: step + 1)
        makingPhotoId = photo.id
        makingNotice = nil
        videoProgress = nil
    }

    private func showRestarting() {
        videoProgress = nil
        makingNotice = ExportText.videoRestarting
    }

    /// 진행률은 메인으로 넘어오는 사이에 다음 영상이 시작됐을 수 있어, 지금 영상의 것만 보인다.
    private func showProgress(_ value: Double, of photoId: Photo.ID) {
        guard case .making = phase, !isStopping, photoId == makingPhotoId else { return }
        videoProgress = value
    }

    private static func message(for error: any Error) -> String {
        if error is AllPhotosGoneError { return ExportText.allGone }
        return error.isOutOfSpace ? ExportText.outOfSpace : ExportText.failed
    }
}

enum ShareOutcome: Sendable {
    case completed, cancelled, failed
}

private struct AllPhotosGoneError: Error {}

/// 원본을 하나 받기 시작할 때마다 알린다.
private struct CountedOriginals: OriginalFiles {
    let base: any OriginalFiles
    let started: @Sendable (Photo) async -> Void

    func copyOriginal(of photo: Photo, to url: URL) async throws {
        await started(photo)
        try await base.copyOriginal(of: photo, to: url)
    }

    /// 영상은 사진을 받은 뒤 같은 장에서 받으니 다시 세지 않는다.
    func copyLiveVideo(of photo: Photo, to url: URL) async throws {
        try await base.copyLiveVideo(of: photo, to: url)
    }
}

/// 시트에 보이는 글.
extension ExportForm {
    var title: String { "\(photos.count.photoCountText) 내보내기" }

    /// 실제로 나가는 사진. 압축이면 RAW와 함께 찍은 사진의 RAW를 뺀다. 저장 버튼과 진행 글이 이 수를 센다.
    var exportedPhotos: [Photo] { draft.isCompressed ? photos.withoutBundledRaws : photos }

    /// "2026.10 제주 · 원본 52.3MB"
    var subtitle: String {
        let size = "원본 \(photos.reduce(0) { $0 + $1.bytes }.byteText)"
        let folders = Set(photos.map(\.folderId)).compactMap { choices.value?.folders.folder($0) }
        guard let first = folders.first else { return size }
        return (folders.count == 1 ? first.name : "폴더 \(folders.count.countText)곳") + " · \(size)"
    }

    /// "14장 · 약 14.6MB · 긴 변 2048px"
    var summary: String {
        guard let settings = draft.settings else { return "긴 변 크기를 적어 주세요" }
        let quality = draft.maxEdge.flatMap { draft.isCompressed ? "긴 변 \($0)px" : nil } ?? "원본"
        let video = draft.isCompressed && hasVideos ? ["영상 \(Self.videoTitle(settings.video))"] : []
        return ([exportedPhotos.count.photoCountText, settings.estimatedSize(of: photos).text, quality] + video)
            .joined(separator: " · ")
    }

    /// 영상 화질 칸의 이름.
    static func videoTitle(_ video: ExportSettings.Video) -> String {
        video == .original ? "원본" : video.rawValue
    }

    var makeTitle: String { draft.isZip ? "ZIP 만들어 저장" : "\(exportedPhotos.count.photoCountText) 저장하기" }

    func makingText(step: Int) -> String {
        let photos = stage?.photos ?? exportedPhotos
        guard stage?.isVideos == true else {
            return step == 0 ? "사진을 확인하는 중" : "\(photos.count.photoCountText) 중 \(step.countText)번째 만드는 중"
        }
        if isStopping { return "줄인 영상을 모으는 중" }
        if step == 0 { return "영상을 확인하는 중" }
        let percent = videoProgress.map { " · \(Int($0 * 100))%" } ?? ""
        return "영상 \(step.countText)/\(photos.count.countText) 줄이는 중\(percent)"
    }

    /// 지금 공유하는 사진 다음에 줄일 영상의 수.
    var waitingVideoCount: Int { nextStages.reduce(0) { $0 + $1.photos.count } }

    /// 고른 사진에 동영상이 있어 영상 화질 줄을 보여 줄지.
    var hasVideos: Bool { photos.contains(where: \.isVideoFile) }

    /// 고른 사진에 편집한 사진이 있어, 원본 화질에서 "편집한 사진" 줄을 보여 줄지.
    var hasEditedPhotos: Bool { photos.contains { $0.exportedEdit != nil } }

    /// 고른 사진에 라이브 포토가 있어, 압축하면 사진만 넣는다고 미리 알릴지.
    var hasLivePhotos: Bool { photos.contains(where: \.hasLiveVideo) }
    /// 압축하면 빠지는 RAW가 있다. 표지와 함께 고른 묶음의 RAW다.
    var hasBundledRaws: Bool { photos.withoutBundledRaws.count < photos.count }
}
