import AVFoundation
import CryptoKit
import Foundation

/// 원본을 가져오는 통로. 기기에 보관한 파일인지 서버에서 받는지 내보내는 쪽은 모른다.
protocol OriginalFiles: Sendable {
    /// 원본과 바이트가 같은 사본을 `url`에 만든다. 내보내기는 이 사본만 읽고 지운다.
    func copyOriginal(of photo: Photo, to url: URL) async throws
}

/// 내보낸 결과. 공유가 끝나면 `discard()`로 지운다.
struct ExportResult: Sendable {
    struct Exported: Hashable, Sendable {
        let photoId: Photo.ID
        /// 저장한 폴더나 ZIP 안에서의 위치. "여행/2026.10 제주/20261002_1437.jpg"
        let path: String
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
        /// 라이브 포토의 사진만 넣었다. 짧은 영상은 아직 저장하지 않아 내보낼 파일이 없다.
        case livePhotoVideoMissing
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
            return try await export(photos, settings: settings, now: now, in: directory)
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
            do {
                copy = try await makeCopy(of: photo, settings: settings, in: work)
            } catch let failure as CopyFailure {
                failures.append(.init(photoId: photo.id, reason: failure.reason))
                continue
            } catch where keepsDoneWhenCancelled && Task.isCancelled {
                failures += photos[index...].map { .init(photoId: $0.id, reason: .cancelled) }
                break
            }

            let path = names.path(
                for: fileName(of: photo, copy: copy.url, settings: settings),
                in: settings.packaging == .zip(keepsFolders: true) ? folderPath(of: photo, names: &names) : ""
            )
            if let zip {
                try zip.add(copy.url, as: path)
            } else {
                let file = output.appending(path: path, directoryHint: .notDirectory)
                try FileManager.default.moveItem(at: copy.url, to: file)
                files.append(file)
            }
            exported.append(.init(photoId: photo.id, path: path, notices: copy.notices))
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
        guard try await orFail(.originalUnavailable, { try Self.sha256(of: original) }) == photo.sha256.lowercased()
        else { throw CopyFailure(reason: .originalDamaged) }

        let date = settings.dateToWrite(to: photo)
        var notices: [ExportResult.Notice] = photo.kind == .live ? [.livePhotoVideoMissing] : []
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

        // 위치 빼기를 켜면 위치가 없어 보여도 늘 사본을 만든다. 없다고 잘못 판단하면 좌표가 그대로 나간다.
        let removesLocation = settings.removesLocation
        guard removesLocation || date != nil else { return (original, notices) }
        let copy = work.appending(path: "copy.\(original.pathExtension)")
        do {
            let keepsHDR = try await orFail(.locationNotRemovable, needing: photo) {
                if photo.isVideoFile {
                    try await VideoCopy.rewrite(original, to: copy, date: date, removesLocation: removesLocation)
                    return true
                } else {
                    return try autoreleasepool {
                        try ImageCopy.rewrite(original, to: copy, date: date, removesLocation: removesLocation)
                    }
                }
            }
            return (copy, notices + (keepsHDR ? [] : [.hdrBrightnessLost]))
        } catch is CopyFailure where !removesLocation {
            return (original, notices + [.dateNotWritten])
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
        var interruptions = 0
        while true {
            do {
                try await videos.whileActive { [videos] in
                    try await videos.compress(original, copy, video, date, settings.removesLocation) { videos.progress(photo.id, $0) }
                }
                let size = try copy.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max
                guard size < photo.bytes else {
                    try? FileManager.default.removeItem(at: copy)
                    return .larger
                }
                return .made(copy)
            } catch {
                // 멈춘 영상의 반쯤 쓴 파일은 바로 지운다. 다음 시도와 원본 화질의 사본이 그만큼 공간을 쓴다.
                try? FileManager.default.removeItem(at: copy)
                try Task.checkCancellation()
                if error.isOutOfSpace { throw error }
                guard error is VideoInterrupted else {
                    if let free = freeSpace(workspace), free < photo.bytes { throw CocoaError(.fileWriteOutOfSpace) }
                    return .failed
                }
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

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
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
