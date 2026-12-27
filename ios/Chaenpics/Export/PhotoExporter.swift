import AVFoundation
import Foundation

/// 원본을 가져오는 통로. 기기에 보관한 파일인지 서버에서 받는지 내보내는 쪽은 모른다.
protocol OriginalFiles: Sendable {
    /// 원본과 바이트가 같은 사본을 `url`에 만든다. 내보내기는 이 사본만 읽고 지운다.
    func copyOriginal(of photo: Photo, to url: URL) async throws
    /// 라이브 포토의 짧은 영상을 `url`에 받는다. 받은 쪽이 `Photo.liveVideoSha256`과 맞춰 본다.
    func copyLiveVideo(of photo: Photo, to url: URL) async throws
}

/// 내보낸 결과. 공유가 끝나면 `discard()`로 지운다.
struct ExportResult: Sendable {
    struct Exported: Hashable, Sendable {
        let photoId: Photo.ID
        /// 저장한 폴더나 ZIP 안에서의 위치. "여행/2026.10 제주/20261002_1437.jpg"
        let path: String
        /// 라이브 포토의 짧은 영상. 사진과 같은 이름에 확장자만 다르다. "여행/20261002_1437.mov"
        var videoPath: String? = nil
        let notices: [Notice]
    }

    /// 넣었지만 고른 대로 하지 못한 것.
    enum Notice: Hashable, Sendable {
        /// 동영상을 줄이지 못해 원본 화질로 넣었다.
        case videoNotCompressed
        /// 줄이면 오히려 원본보다 커져서 원본 화질로 넣었다.
        case videoLargerWhenCompressed
        /// 날짜를 쓸 수 없는 형식이라 파일의 날짜가 그대로 남았다.
        case dateNotWritten
        /// 여러 장이 든 TIFF나 움직이는 사진이라 첫 장만 JPG로 만들었다.
        case onlyFirstImage
        /// 위치를 빼면서 HDR을 얼마나 밝게 보일지 적은 값도 빠져, 보통 밝기로 보인다.
        case hdrBrightnessLost
        /// 라이브 포토의 짧은 영상을 받지 못했거나 받은 영상이 이 사진의 것이 아니라서 사진만 넣었다.
        case liveVideoUnavailable
        /// 라이브 포토의 짧은 영상에서 위치를 모두 뺐는지 확인하지 못해 사진만 넣었다.
        case liveVideoLocationNotRemovable
        /// 편집한 라이브 포토를 편집한 모습으로 넣어 사진만 넣었다. 영상까지 다시 만드는 길은 무거워 두지 않는다.
        case liveVideoLeftOutForEdit
        /// 색 보정이 있어 HDR 게인맵을 빼고 편집한 모습을 넣었다.
        case hdrDroppedByColor
        /// HDR 게인맵을 쓰지 못해 빼고 편집한 모습을 넣었다.
        case hdrNotWritten
        /// 앱이 모르는 편집이라 화면처럼 편집 전 모습으로 넣었다.
        case editNotReadable
    }

    /// 넣지 못하고 뺀 사진.
    struct Failure: Hashable, Sendable {
        enum Reason: Hashable, Sendable {
            case originalUnavailable
            /// 받은 파일의 SHA-256이 저장할 때와 다르다.
            case originalDamaged
            /// 정보를 끝까지 읽거나 바꿀 수 없어, 위치를 모두 뺐다고 확인하지 못한 파일.
            case locationNotRemovable
            /// 열 수 없는 사진이라 JPG로 줄이지 못했다.
            case notCompressible
            /// 영상을 줄이다 취소해서 만들지 않았다.
            case cancelled
            /// 편집한 모습을 그리지 못했다. 원본으로 바꿔 넣지 않는다.
            case editNotApplied
        }

        let photoId: Photo.ID
        let reason: Reason
    }

    /// 각각 저장이면 사진마다 하나, ZIP이면 하나. 모두 실패하면 비어 있다.
    let files: [URL]
    let exported: [Exported]
    let failures: [Failure]
    fileprivate let directory: URL

    func discard() { try? FileManager.default.removeItem(at: directory) }
}

/// 영상을 줄이는 동안 일어나는 일을 화면에 잇는다. 기본값은 화면 없이 쓸 때의 동작이다.
struct VideoCompression: Sendable {
    typealias Compress = @Sendable (
        _ original: URL, _ copy: URL, _ video: ExportSettings.Video, _ date: ShotTime?, _ removesLocation: Bool,
        _ progress: @escaping @Sendable (Double) -> Void
    ) async throws -> Void

    var compress: Compress = VideoCompressor.compress
    /// 앱이 앞에 있을 때만 `work`를 돌린다. 도는 중에 앱이 뒤로 가면 멈추고 `VideoInterrupted`를 던진다.
    /// 하드웨어 인코더는 앱이 뒤로 가면 쓸 수 없다.
    var whileActive: @Sendable (_ work: @escaping @Sendable () async throws -> Void) async throws -> Void = { try await $0() }
    /// 끊긴 영상을 처음부터 다시 줄이기 전에 부른다.
    var restarting: @Sendable (Photo) async -> Void = { _ in }
    /// 같은 영상이 연달아 끊겼다. true면 다시 줄이고, false면 원본 화질로 넣는다.
    var shouldRetry: @Sendable (Photo) async -> Bool = { _ in false }
    /// 줄이는 영상이 0에서 1까지 얼마나 됐는지.
    var progress: @Sendable (Photo.ID, Double) -> Void = { _, _ in }

    /// 연달아 이만큼 끊기면 자동으로 다시 하지 않고 묻는다.
    static let retriesBeforeAsking = 2
}

/// 영상을 줄이다 앱이 뒤로 가서 멈췄다.
struct VideoInterrupted: Error {}

/// 고른 사진을 설정대로 파일이나 ZIP으로 만든다. 원본에는 쓰지 않는다.
struct PhotoExporter: Sendable {
    private let originals: any OriginalFiles
    private let folders: FolderTree
    private let workspace: URL
    private let freeSpace: @Sendable (URL) -> Int?
    private let videos: VideoCompression
    /// 취소하면 다 만든 파일은 남기고, 남은 사진은 `.cancelled`로 돌려준다. 거짓이면 모두 지우고 던진다.
    private let keepsDoneWhenCancelled: Bool

    init(
        originals: any OriginalFiles, folders: [Folder],
        workspace: URL = .temporaryDirectory.appending(path: "export", directoryHint: .isDirectory),
        videos: VideoCompression = VideoCompression(), keepsDoneWhenCancelled: Bool = false,
        freeSpace: @escaping @Sendable (URL) -> Int? = { try? $0.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity }
    ) {
        self.freeSpace = freeSpace
        self.originals = originals
        self.folders = FolderTree(folders: folders, photos: [])
        self.workspace = workspace
        self.videos = videos
        self.keepsDoneWhenCancelled = keepsDoneWhenCancelled
    }

    /// 한 장씩 만들고, 실패한 사진은 빼고 이유를 남긴다. 취소하거나 저장 공간이 모자라면 만들던 파일을 모두 지우고 던진다.
    func export(_ photos: [Photo], settings: ExportSettings, now: Date = .now) async throws -> ExportResult {
        let directory = workspace.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            return try await export(settings.exported(photos), settings: settings, now: now, in: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func export(
        _ photos: [Photo], settings: ExportSettings, now: Date, in directory: URL
    ) async throws -> ExportResult {
        let output = directory.appending(path: "output", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let zipURL = output.appending(path: Self.zipName(at: now))
        let zip = settings.packaging == .each ? nil : try ZipWriter(url: zipURL, date: now)

        var names = ExportNames()
        /// 묶음의 표지와 같은 이름으로 잡아 둔 RAW의 경로.
        var rawPaths: [Photo.ID: String] = [:]
        let rawsByBundle = Dictionary(grouping: photos.filter { $0.isRaw && $0.bundleId != nil }, by: { $0.bundleId! })
        var files: [URL] = []
        var exported: [ExportResult.Exported] = []
        var failures: [ExportResult.Failure] = []
        for (index, photo) in photos.enumerated() {
            if keepsDoneWhenCancelled, Task.isCancelled {
                failures += photos[index...].map { .init(photoId: $0.id, reason: .cancelled) }
                break
            }
            try Task.checkCancellation()
            // 한 장이 끝날 때마다 받은 원본과 중간 파일을 지워, 빈 공간이 한 장만큼만 더 든다.
            let work = directory.appending(path: "work", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }

            let copy: (url: URL, notices: [ExportResult.Notice])
            let video: (url: URL?, notices: [ExportResult.Notice])
            do {
                copy = try await makeCopy(of: photo, settings: settings, in: work)
                video = try await makeLiveVideoCopy(of: photo, settings: settings, in: work)
            } catch let failure as CopyFailure {
                failures.append(.init(photoId: photo.id, reason: failure.reason))
                continue
            } catch where keepsDoneWhenCancelled && Task.isCancelled {
                failures += photos[index...].map { .init(photoId: $0.id, reason: .cancelled) }
                break
            }

            let name = fileName(of: photo, copy: copy.url, settings: settings)
            let folder = settings.packaging == .zip(keepsFolders: true) ? folderPath(of: photo, names: &names) : ""
            // RAW와 JPEG 묶음은 같은 이름의 두 파일로 넣는다(`20261002_1437.jpg`, `20261002_1437.dng`).
            // 표지를 넣을 때 RAW의 이름까지 함께 잡아야 둘에 같은 번호가 붙는다. 라이브 영상이 있으면 영상이 먼저다.
            let raw = photo.isRaw ? nil : photo.bundleId.flatMap { rawsByBundle[$0]?.first }
            let paths: (photo: String, video: String?)
            if let videoURL = video.url {
                paths = names.paths(for: name, pairedWith: videoURL.pathExtension, in: folder)
            } else if let raw {
                let pair = names.paths(for: name, pairedWith: Self.fileExtension(of: raw), in: folder)
                rawPaths[raw.id] = pair.1
                paths = (pair.0, nil)
            } else if let reserved = rawPaths[photo.id] {
                paths = (reserved, nil)
            } else {
                paths = (names.path(for: name, in: folder), nil)
            }
            var made = [(url: copy.url, path: paths.photo)]
            if let url = video.url, let path = paths.video { made.append((url, path)) }
            for (url, path) in made {
                if let zip {
                    try zip.add(url, as: path)
                } else {
                    let file = output.appending(path: path, directoryHint: .notDirectory)
                    try FileManager.default.moveItem(at: url, to: file)
                    files.append(file)
                }
            }
            exported.append(.init(photoId: photo.id, path: paths.photo, videoPath: paths.video, notices: copy.notices + video.notices))
        }
        try zip?.finish()
        if !keepsDoneWhenCancelled { try Task.checkCancellation() }
        if zip != nil, !exported.isEmpty { files = [zipURL] }
        let result = ExportResult(files: files, exported: exported, failures: failures, directory: directory)
        if files.isEmpty { result.discard() }
        return result
    }

    /// 이 사진만 빼고 계속하는 실패. 다른 에러는 내보내기 전체를 멈춘다.
    private struct CopyFailure: Error {
        let reason: ExportResult.Failure.Reason
    }

    private func makeCopy(
        of photo: Photo, settings: ExportSettings, in work: URL
    ) async throws -> (url: URL, notices: [ExportResult.Notice]) {
        let original = work.appending(path: "original.\(Self.fileExtension(of: photo))")
        try await orFail(.originalUnavailable) { try await originals.copyOriginal(of: photo, to: original) }
        guard try await orFail(.originalUnavailable, { try FileDigest.sha256(of: original) }) == photo.sha256.lowercased()
        else { throw CopyFailure(reason: .originalDamaged) }

        let date = settings.dateToWrite(to: photo)
        var notices: [ExportResult.Notice] = []
        if let edit = settings.editToApply(to: photo) {
            if photo.isVideoFile {
                return try await makeEditedVideoCopy(of: photo, original, edit: edit, date: date, settings: settings, in: work)
            }
            return try await makeEditedCopy(of: photo, original, edit: edit, date: date, settings: settings, in: work)
        }
        if photo.edit == .unreadable, !photo.isRaw,
           settings.quality != .original || settings.editedPhotos == .edited {
            notices.append(.editNotReadable)
        }
        switch settings.treatment(of: photo) {
        case .compress(let maxEdge):
            let jpeg = work.appending(path: "copy.jpg")
            let imageCount = try await orFail(.notCompressible, needing: photo) {
                try autoreleasepool {
                    try ImageCopy.compress(
                        original, to: jpeg, maxEdge: maxEdge, date: date, removesLocation: settings.removesLocation
                    )
                }
            }
            return (jpeg, notices + (imageCount > 1 ? [.onlyFirstImage] : []))
        case .compressVideo(let video):
            switch try await compressVideo(photo, original, video: video, date: date, settings: settings, in: work) {
            case .made(let copy): return (copy, notices)
            case .larger: notices.append(.videoLargerWhenCompressed)
            case .failed: notices.append(.videoNotCompressed)
            // 사용자가 원본 화질로 넣기를 골랐다.
            case .keptByChoice: break
            }
        case .keep: break
        }

        return try await withInfo(of: photo, original, date: date, settings: settings, notices: notices, in: work)
    }

    /// 편집을 입혀 그린 사본(docs/PHOTO_EDIT.md 3절). 받은 원본의 해시는 이미 맞춰 봤다. 그린 파일도 원본과 같은
    /// 위치 빼기와 날짜 쓰기를 거친다. 그리지 못하면 이 사진만 빼고, 원본으로 바꿔 넣지 않는다.
    private func makeEditedCopy(
        of photo: Photo, _ original: URL, edit: PhotoEdit, date: ShotTime?, settings: ExportSettings, in work: URL
    ) async throws -> (url: URL, notices: [ExportResult.Notice]) {
        let maxEdge: Int? = if case .compress(let maxEdge) = settings.treatment(of: photo) { maxEdge } else { nil }
        // 압축은 블로그에 올릴 JPG다. 원본 화질은 원본이 HEIC면 HEIC, 아니면 JPG다.
        let type = maxEdge == nil ? EditedImageFile.type(of: photo) : .jpeg
        let edited = work.appending(path: "edited.\(EditedImageFile.fileExtension(of: type))")
        func draw(keepsHDR: Bool) async throws -> EditedImageFile.Written {
            try await orFail(.editNotApplied, needing: photo) {
                try EditedImageFile.write(
                    original, edit: edit, to: edited, type: type,
                    quality: maxEdge == nil ? EditedImageFile.quality : ImageCopy.jpegQuality, maxEdge: maxEdge, keepsHDR: keepsHDR
                )
            }
        }
        var written = try await draw(keepsHDR: maxEdge == nil)
        var notices: [ExportResult.Notice] = written.imageCount > 1 ? [.onlyFirstImage] : []
        if written.hdr == .kept, settings.removesLocation || date != nil {
            do {
                return try await withInfo(
                    of: photo, edited, date: date, settings: settings, notices: notices, keepsBaseWhenDateFails: false, in: work
                )
            } catch is CopyFailure {
                // 게인맵이 든 그린 파일의 정보를 바꾸거나 끝까지 확인하지 못했다(Core Image가 쓴 JPEG의 ISO 게인맵).
                // 위치가 남을 수 있는 파일을 내보내지 않고, 게인맵을 빼고 다시 그려 같은 규칙을 거친다.
                written = try await draw(keepsHDR: false)
                notices.append(settings.removesLocation ? .hdrBrightnessLost : .hdrNotWritten)
            }
        }
        // 그린 뒤에는 받은 원본을 쓰지 않는다. 빈 공간이 원본만큼 덜 든다.
        try? FileManager.default.removeItem(at: original)
        switch written.hdr {
        case .none, .kept: break
        case .droppedByColor: notices.append(.hdrDroppedByColor)
        case .notWritten: notices.append(.hdrNotWritten)
        }
        return try await withInfo(of: photo, edited, date: date, settings: settings, notices: notices, in: work)
    }

    /// 편집을 입힌 동영상(docs/PHOTO_EDIT.md 3절). "새 동영상으로 저장"과 같은 `VideoEditCopyMaker.export`로 줄인 길이와 돌리기, 반전, 자르기를 입힌다.
    /// 길이만 줄였으면 다시 압축하지 않고 옮긴다. 그 뒤는 원본 동영상과 같은 길이다. 압축이면 다시 줄이고, 위치 빼기와 날짜 쓰기를 거친다.
    /// 만들지 못하면 이 동영상만 빼고, 원본으로 바꿔 넣지 않는다.
    private func makeEditedVideoCopy(
        of photo: Photo, _ original: URL, edit: PhotoEdit, date: ShotTime?, settings: ExportSettings, in work: URL
    ) async throws -> (url: URL, notices: [ExportResult.Notice]) {
        let edited = work.appending(path: "edited.mov")
        // 다시 압축하면 하드웨어 인코더를 써서, 줄이기처럼 앱이 앞에 있을 때만 만든다.
        let made = try await runVideo(photo, cleaning: edited) { [videos] in
            _ = try await VideoEditCopyMaker.export(original, edit: edit, serverMs: photo.durationMs, to: edited) {
                if let value = $0 { videos.progress(photo.id, value) }
            }
        }
        switch made {
        case .done: break
        // 원본 화질로 넣기를 골라도 편집 전 모습으로 바꿔 넣지 않는다.
        case .failed, .keptByChoice: throw CopyFailure(reason: .editNotApplied)
        }
        // 만든 뒤에는 받은 원본을 쓰지 않는다. 빈 공간이 원본만큼 덜 든다.
        try? FileManager.default.removeItem(at: original)
        var notices: [ExportResult.Notice] = []
        if case .compressVideo(let video) = settings.treatment(of: photo) {
            switch try await compressVideo(photo, edited, video: video, date: date, settings: settings, in: work) {
            case .made(let copy): return (copy, [])
            case .larger: notices.append(.videoLargerWhenCompressed)
            case .failed: notices.append(.videoNotCompressed)
            case .keptByChoice: break
            }
        }
        return try await withInfo(of: photo, edited, date: date, settings: settings, notices: notices, in: work)
    }

    /// 위치를 빼고 바꾼 날짜를 쓴 사본. 둘 다 할 일이 없으면 `base`를 그대로 준다.
    /// 날짜만 쓰다 실패하면 `base`를 넣고 알린다. `keepsBaseWhenDateFails`가 거짓이면 대신 `CopyFailure`를 던진다.
    private func withInfo(
        of photo: Photo, _ base: URL, date: ShotTime?, settings: ExportSettings, notices: [ExportResult.Notice],
        keepsBaseWhenDateFails: Bool = true, in work: URL
    ) async throws -> (url: URL, notices: [ExportResult.Notice]) {
        // 위치 빼기를 켜면 위치가 없어 보여도 늘 사본을 만든다. 없다고 잘못 판단하면 좌표가 그대로 나간다.
        let removesLocation = settings.removesLocation
        guard removesLocation || date != nil else { return (base, notices) }
        let copy = work.appending(path: "copy.\(base.pathExtension)")
        do {
            let keepsHDR = try await orFail(.locationNotRemovable, needing: photo) {
                if photo.isVideoFile {
                    try await VideoCopy.rewrite(base, to: copy, date: date, removesLocation: removesLocation)
                    return true
                } else {
                    return try autoreleasepool {
                        try ImageCopy.rewrite(base, to: copy, date: date, removesLocation: removesLocation)
                    }
                }
            }
            return (copy, notices + (keepsHDR ? [] : [.hdrBrightnessLost]))
        } catch is CopyFailure where !removesLocation && keepsBaseWhenDateFails {
            return (base, notices + [.dateNotWritten])
        }
    }

    /// 원본 화질이면 라이브 포토의 짧은 영상도 사진 옆에 넣는다. 압축이면 블로그에 올릴 사진이라 사진만 넣는다.
    /// 영상을 넣지 못해도 사진은 넣고 알린다. 다른 사진의 영상이 붙어 나가지 않게, 받은 영상의 해시를 이 사진의 영상 키와 맞춰 본다.
    private func makeLiveVideoCopy(
        of photo: Photo, settings: ExportSettings, in work: URL
    ) async throws -> (url: URL?, notices: [ExportResult.Notice]) {
        // 키가 없거나 읽을 수 없는 라이브 포토는 화면처럼 사진으로 본다. 무엇을 받을지 몰라 받지 않고, 알릴 것도 없다.
        guard photo.hasLiveVideo, let expected = photo.liveVideoSha256, settings.treatment(of: photo) == .keep
        else { return (nil, []) }
        // 편집한 모습의 사진 옆에 편집 전 영상을 붙이지 않는다(docs/PHOTO_EDIT.md 3절).
        guard settings.editToApply(to: photo) == nil else { return (nil, [.liveVideoLeftOutForEdit]) }
        let original = work.appending(path: "live.mov")
        do {
            try await originals.copyLiveVideo(of: photo, to: original)
            guard try FileDigest.sha256(of: original) == expected else { return (nil, [.liveVideoUnavailable]) }
        } catch {
            try Task.checkCancellation()
            if error.isOutOfSpace { throw error }
            return (nil, [.liveVideoUnavailable])
        }

        // 사진과 같은 규칙이다. 위치 빼기를 켜면 늘 사본을 만들고, 확인하지 못하면 영상을 넣지 않는다.
        let date = settings.dateToWrite(to: photo)
        guard settings.removesLocation || date != nil else { return (original, []) }
        let copy = work.appending(path: "live-copy.mov")
        do {
            try await VideoCopy.rewrite(original, to: copy, date: date, removesLocation: settings.removesLocation)
            return (copy, [])
        } catch {
            try Task.checkCancellation()
            if error.isOutOfSpace { throw error }
            return settings.removesLocation ? (nil, [.liveVideoLocationNotRemovable]) : (original, [.dateNotWritten])
        }
    }

    private enum VideoOutcome {
        case made(URL)
        case larger, failed, keptByChoice
    }

    /// 줄인 영상을 만든다. 줄이지 못하면 원본 화질의 사본으로 돌아가도록 이유만 돌려준다.
    /// 원본 화질의 사본도 위치와 날짜 규칙과 확인을 그대로 거치니, 줄이다 실패해도 위치가 남은 파일이 나가지 않는다.
    private func compressVideo(
        _ photo: Photo, _ original: URL, video: ExportSettings.Video, date: ShotTime?, settings: ExportSettings, in work: URL
    ) async throws -> VideoOutcome {
        let copy = work.appending(path: "compressed.mp4")
        let run = try await runVideo(photo, cleaning: copy) { [videos] in
            try await videos.compress(original, copy, video, date, settings.removesLocation) { videos.progress(photo.id, $0) }
        }
        switch run {
        case .done:
            let size = try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
            guard size < photo.bytes else {
                try? FileManager.default.removeItem(at: copy)
                return .larger
            }
            return .made(copy)
        case .failed:
            if let free = freeSpace(workspace), free < photo.bytes { throw CocoaError(.fileWriteOutOfSpace) }
            return .failed
        case .keptByChoice: return .keptByChoice
        }
    }

    private enum VideoRun {
        case done
        case failed(any Error)
        /// 연달아 끊겨 다시 하지 않기로 골랐다.
        case keptByChoice
    }

    /// 영상을 다시 쓰는 일을 앱이 앞에 있을 때만 돌린다. 뒤로 가서 끊기면 처음부터 다시 하고, 연달아 끊기면 다시 할지 묻는다.
    /// 취소와 저장 공간 부족은 던진다. `output`은 실패할 때마다 지운다. 다음 시도와 다른 사본이 그만큼 공간을 쓴다.
    private func runVideo(
        _ photo: Photo, cleaning output: URL, _ work: @escaping @Sendable () async throws -> Void
    ) async throws -> VideoRun {
        var interruptions = 0
        while true {
            do {
                try await videos.whileActive(work)
                return .done
            } catch {
                try? FileManager.default.removeItem(at: output)
                try Task.checkCancellation()
                if error.isOutOfSpace { throw error }
                guard error is VideoInterrupted else { return .failed(error) }
                interruptions += 1
                if interruptions < VideoCompression.retriesBeforeAsking {
                    await videos.restarting(photo)
                } else if await videos.shouldRetry(photo) {
                    interruptions = 0
                } else {
                    try Task.checkCancellation()
                    return .keptByChoice
                }
            }
        }
    }

    /// 사본을 만드는 일이면 `photo`를 준다. ImageIO는 왜 못 썼는지 알려 주지 않아서, 실패하면 빈 공간을 직접 본다.
    private func orFail<Value>(
        _ reason: ExportResult.Failure.Reason, needing photo: Photo? = nil, _ make: () async throws -> Value
    ) async throws -> Value {
        do {
            return try await make()
        } catch {
            // 취소하면 URLSession은 URLError를 던진다.
            try Task.checkCancellation()
            if error.isOutOfSpace { throw error }
            // 다른 정보가 남은 사본은 다 쓰고 나서 안 것이다.
            if case ExportCopyError.otherInfoRemains = error { throw CopyFailure(reason: .locationNotRemovable) }
            if error.isUnsupportedFormat { throw CopyFailure(reason: reason) }
            if let photo, let free = freeSpace(workspace), free < max(photo.bytes, photo.width * photo.height * 4) {
                throw CocoaError(.fileWriteOutOfSpace)
            }
            throw CopyFailure(reason: reason)
        }
    }

    private func fileName(of photo: Photo, copy: URL, settings: ExportSettings) -> String {
        switch settings.naming {
        case .takenAt: return "\(ShotTime(of: photo).fileNameText).\(copy.pathExtension)"
        case .original:
            // 내용의 형식이 바뀌지 않았으면 "HEIC" 같은 대문자까지 그대로 둔다.
            let name = photo.fileName as NSString
            let fileExtension = name.pathExtension.lowercased() == copy.pathExtension ? name.pathExtension : copy.pathExtension
            // " .jpg"처럼 쓸 이름이 없으면, 이름을 다듬다가 확장자의 점까지 떼어 낸다. 그래서 확장자를 빼고 다듬는다.
            return "\(ExportNames.safeName(name.deletingPathExtension)).\(fileExtension)"
        }
    }

    private func folderPath(of photo: Photo, names: inout ExportNames) -> String {
        names.directory(of: folders.folder(photo.folderId).map(folders.path) ?? [])
    }

    /// 저장 키에는 가져올 때 정한 확장자가 붙어 있다.
    private static func fileExtension(of photo: Photo) -> String { (photo.r2Key as NSString).pathExtension.lowercased() }

    private static func zipName(at date: Date) -> String {
        let style = Date.VerbatimFormatStyle(
            format: "\(year: .padded(4))\(month: .twoDigits)\(day: .twoDigits)_\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)
        )
        return "Chaenpics_\(date.formatted(style)).zip"
    }
}

extension Error {
    /// 원본을 열거나 읽지 못해서, 사본을 쓰기 전에 실패했다.
    var isUnsupportedFormat: Bool {
        if let error = self as? ExportCopyError, case .unsupported = error { return true }
        let error = self as NSError
        return error.domain == AVFoundationErrorDomain && [AVError.fileFormatNotRecognized, .fileFailedToParse].map(\.rawValue).contains(error.code)
    }

    /// 다음 사진도 실패하므로 한 장씩 넘기지 않는다.
    var isOutOfSpace: Bool {
        let error = self as NSError
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        if error.domain == AVFoundationErrorDomain, error.code == AVError.diskFull.rawValue { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        return error.underlyingErrors.contains { $0.isOutOfSpace }
    }
}

