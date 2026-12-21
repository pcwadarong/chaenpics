import Foundation
import Observation

/// 설정을 고르고, 파일을 만들고, 공유하는 순서.
/// 설정은 파일이 없을 때만 바꿀 수 있다. 만든 파일을 지워야 설정으로 돌아가서, 예전 설정으로 만든 파일이 공유되지 않는다.
@MainActor @Observable
final class ExportForm: Identifiable {
    enum Phase {
        case choosing
        /// `step`은 지금 만드는 사진이 몇 번째인지. 아직 사진을 읽는 중이면 0이다.
        case making(step: Int)
        case made(ExportReport)
        /// 공유 시트가 파일을 읽고 있을 수 있어 지우지 않는다.
        case sharing(ExportReport)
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
    private var savedDraft = ExportDraft()
    private var making: Task<Void, Never>?
    private var isClosed = false
    private let repository: any PhotoRepository
    private let workspace: URL

    init(photos: [Photo], repository: any PhotoRepository, workspace: URL = ExportWorkspace.url) {
        self.photos = photos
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
        errorMessage = nil
        phase = .making(step: 0)
        making = Task {
            do {
                let report = try await export(settings)
                // 다 만든 순간에 취소했으면 만든 파일은 여기서만 지울 수 있다.
                guard !Task.isCancelled else { return report.result.discard() }
                phase = report.isComplete ? .sharing(report) : .made(report)
            } catch {
                // 취소한 뒤에 다시 만들기 시작했을 수 있어, 앞의 일이 지금 상태를 바꾸지 않게 한다.
                guard !Task.isCancelled else { return }
                phase = .choosing
                errorMessage = Self.message(for: error)
            }
        }
    }

    func cancel() {
        guard case .making = phase else { return }
        making?.cancel()
        phase = .choosing
    }

    /// 만든 파일을 지우고 설정으로 돌아간다.
    func chooseAgain() {
        guard case .made(let report) = phase else { return }
        report.result.discard()
        errorMessage = nil
        phase = .choosing
    }

    func share() {
        guard case .made(let report) = phase, report.exportedCount > 0 else { return }
        errorMessage = nil
        phase = .sharing(report)
    }

    /// `files`의 공유가 끝났다. 마쳤으면 파일을 지우고 true를 돌려준다. 그만뒀으면 다시 공유할 수 있게 남겨 둔다.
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
            phase = .choosing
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

    private func export(_ settings: ExportSettings) async throws -> ExportReport {
        // 시트를 열어 둔 사이에 휴지통으로 간 사진은 빼고, 날짜와 폴더는 지금 값으로 쓴다.
        async let folders = repository.folders()
        let latest = Dictionary(
            uniqueKeysWithValues: try await repository.photosToExport(Set(photos.map(\.id))).map { ($0.id, $0) }
        )
        let found = photos.compactMap { latest[$0.id] }
        guard !found.isEmpty else { throw AllPhotosGoneError() }

        let originals = CountedOriginals(base: repository) { [weak self] in await self?.advance() }
        let result = try await PhotoExporter(originals: originals, folders: try await folders, workspace: workspace)
            .export(found, settings: settings)
        return ExportReport(
            result: result, settings: settings, picked: photos,
            goneIds: Set(photos.map(\.id)).subtracting(found.map(\.id))
        )
    }

    private func advance() {
        guard !Task.isCancelled, case .making(let step) = phase else { return }
        phase = .making(step: step + 1)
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
    let started: @Sendable () async -> Void

    func copyOriginal(of photo: Photo, to url: URL) async throws {
        await started()
        try await base.copyOriginal(of: photo, to: url)
    }
}

/// 시트에 보이는 글.
extension ExportForm {
    var title: String { "\(photos.count.photoCountText) 내보내기" }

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
        return [photos.count.photoCountText, settings.estimatedSize(of: photos).text, quality].joined(separator: " · ")
    }

    var makeTitle: String { draft.isZip ? "ZIP 만들어 저장" : "\(photos.count.photoCountText) 저장하기" }

    func makingText(step: Int) -> String {
        step == 0 ? "사진을 확인하는 중" : "\(photos.count.photoCountText) 중 \(step.countText)번째 만드는 중"
    }

    /// 압축을 골랐을 때 줄이지 못하는 동영상의 수.
    var keptVideoCount: Int {
        guard let settings = draft.settings else { return 0 }
        return photos.count { settings.treatment(of: $0) == .keepVideo }
    }
}
