import AVFoundation
import Foundation
import UniformTypeIdentifiers

enum VideoEditCopyError: Error, Equatable {
    /// 시작하기 전에 남은 공간이 모자란다. `missing`은 더 있어야 하는 바이트(어림)다.
    case notEnoughSpace(missing: Int)
}

/// "새 동영상으로 저장"의 새 원본을 만든다(docs/PHOTO_EDIT.md 5절 "새 동영상으로 저장"). 사진의 `EditCopyMaker`와 같은 폴더, 같은 큐를 쓰고,
/// 원본 파일과 R2, 바탕 동영상은 건드리지 않는다.
///
/// - 길이만 잘랐으면 다시 압축하지 않고 화면과 소리를 그대로 옮긴다(`AVAssetExportPresetPassthrough`). HDR(돌비 비전 포함)과 소리가 원본 그대로다.
/// - 돌리기, 반전, 자르기가 있으면 HEVC로 다시 압축한다. 소리는 AAC로 다시 압축되고, HDR 정보는 `videoComposition`이 다시 만든다.
/// - 파일은 디스크에서 디스크로만 흐른다. 받기, 해시, 내보내기 모두 통째로 메모리에 올리지 않는다.
/// - 다 만든 뒤 샘플이 빠짐없이 들어갔는지 확인한 파일만 돌려준다. 그 전에 앱이 뒤로 가거나 꺼지면 큐에 넣지 않고 폴더째 지운다.
enum VideoEditCopyMaker {
    /// 모자라는 공간을 어림할 때 더하는 여유. 썸네일, 내보내기가 잠깐 쓰는 몫이다.
    static let spaceMargin = 100_000_000

    /// `parent/{saveId}` 폴더에 새 동영상과 썸네일을 만든다. 실패하거나 취소되면 그 폴더를 지운다.
    /// `localOriginal`은 편집 화면이 미리 받아 둔 원본이다. 있으면 다시 받지 않고 복제한다(APFS에서는 공간을 더 쓰지 않는다).
    /// `progress`는 내보내기의 진행(0~1)이다. 받고 확인하는 동안은 nil이다.
    static func make(
        base: Photo, edit: PhotoEdit, tagIds: [Tag.ID], saveId: String, originals: any OriginalFiles, localOriginal: URL?,
        in parent: URL, available: Int? = availableBytes(), progress: @escaping @Sendable (Double?) -> Void = { _ in }
    ) async throws -> (folder: URL, copy: EditCopy) {
        let needed = neededBytes(base: base, edit: edit, downloads: localOriginal == nil)
        if let available, available < needed { throw VideoEditCopyError.notEnoughSpace(missing: needed - available) }
        let folder = parent.appending(path: saveId, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            progress(nil)
            // AVFoundation은 확장자로 형식을 알아본다. 확장자 없이 두면 열지 못한다(-11828).
            let ext = (base.fileName as NSString).pathExtension
            let source = folder.appending(path: "base.\(ext.isEmpty ? "mov" : ext)")
            if let localOriginal {
                try FileManager.default.copyItem(at: localOriginal, to: source)
            } else {
                try await originals.copyOriginal(of: base, to: source)
            }
            try Task.checkCancellation()
            guard try FileDigest.sha256(of: source) == base.sha256.lowercased() else { throw EditCopyError.originalDamaged }
            let output = folder.appending(path: "original.mov")
            let made = try await export(source, edit: edit, serverMs: base.durationMs, to: output, progress: progress)
            try FileManager.default.removeItem(at: source)
            let thumbnails = try await Thumbnails.make(from: output, isVideo: true, in: folder)
            guard let small = thumbnails[.small], let large = thumbnails[.large] else { throw EditCopyError.notRendered }
            let digests = try FileDigest.digests(of: output)
            let bytes = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let photo = EditCopyMaker.newPhoto(
                base: base, saveId: saveId, type: .quickTimeMovie, digests: digests, bytes: bytes,
                width: Int(made.size.width), height: Int(made.size.height), durationMs: made.durationMs, kind: base.kind
            )
            let copy = EditCopy(
                id: saveId, basePhotoId: base.id, folder: saveId, original: output.lastPathComponent,
                thumbSmall: small.lastPathComponent, thumbLarge: large.lastPathComponent, photo: photo,
                tagBatches: EditCopy.batches(of: tagIds), state: .prepared
            )
            return (folder, copy)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// 시작하기 전에 있어야 하는 공간(어림). 받을 원본과, 자른 길이만큼의 새 파일이다.
    /// 다시 압축하면 원본보다 커질 수 있어 자른 몫의 두 배로 본다. 길이만 자르면 원본 바이트를 그대로 옮겨 자른 몫만큼이다.
    static func neededBytes(base: Photo, edit: PhotoEdit, downloads: Bool) -> Int {
        let fraction: Double
        if let trim = edit.trim, let total = base.durationMs, total > 0 {
            fraction = min(1, Double(trim.lengthMs) / Double(total))
        } else {
            fraction = 1
        }
        let output = Double(base.bytes) * fraction * (edit.changesGeometry ? 2 : 1)
        return (downloads ? base.bytes : 0) + Int(output.rounded(.up)) + spaceMargin
    }

    /// 앱이 쓸 수 있는 남은 공간. 시스템이 지울 수 있는 캐시까지 친 값이다(`volumeAvailableCapacityForImportantUsage`).
    static func availableBytes(at url: URL = .temporaryDirectory) -> Int? {
        (try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { Int($0) }
    }

    /// 자른 길이와 화면으로 `output`(MOV)을 쓴다. 다 쓴 뒤 샘플이 모두 있는지, 길이가 맞는지 확인하고 만든 시각을 원본 값으로 되돌린다.
    /// 취소되면 내보내기를 멈추고 `CancellationError`를 던진다. 반쯤 쓴 파일은 부르는 쪽이 폴더째 지운다.
    static func export(
        _ source: URL, edit: PhotoEdit, serverMs: Int?, to output: URL, progress: @escaping @Sendable (Double?) -> Void = { _ in }
    ) async throws -> (size: CGSize, durationMs: Int) {
        let asset = AVURLAsset(url: source, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let fileMs = VideoTrim.milliseconds(try await asset.load(.duration))
        let range = timeRange(of: edit.trim, fileMs: fileMs)
        let reencodes = edit.changesGeometry
        guard let session = AVAssetExportSession(
            asset: asset, presetName: reencodes ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetPassthrough
        ) else { throw EditCopyError.notRendered }
        session.timeRange = range
        // nil이면 원본의 정보(찍은 날, 위치, 기종)를 그대로 옮긴다(AVAssetExportSession.h의 `metadata`).
        session.metadata = nil
        if reencodes {
            let composition = try await VideoEditPlayer.geometry(of: edit).videoComposition(for: asset)
            guard let mutable = composition.mutableCopy() as? AVMutableVideoComposition else { throw EditCopyError.notRendered }
            // 자른 화면에 맞는 HDR 정보를 다시 만든다. 원본 프레임의 정보를 그대로 붙이면 자르기 전 화면의 밝기 값이 남는다.
            mutable.perFrameHDRDisplayMetadataPolicy = .generate
            session.videoComposition = mutable
        }
        let sourceCreation = try MovieFile(source).creationTime()
        nonisolated(unsafe) let watched = session
        let watcher = Task {
            if #available(iOS 18, *) {
                for await state in watched.states(updateInterval: 0.2) {
                    if case .exporting(let made) = state { progress(made.fractionCompleted) }
                }
            } else {
                while !Task.isCancelled {
                    progress(Double(watched.progress))
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        defer { watcher.cancel() }
        try await session.export(to: output, as: .mov)
        progress(1)
        let expectedMs = VideoTrim.milliseconds(range.duration)
        guard let made = try await check(output, expectedMs: expectedMs, hasSound: try await hasSound(asset)) else {
            throw EditCopyError.notRendered
        }
        try MovieFile(output).setCreationTime(sourceCreation)
        return made
    }

    /// 자를 시간 범위. 서버 길이와 파일 길이가 조금 달라 끝이 파일보다 길면 파일 끝까지다.
    static func timeRange(of trim: PhotoEdit.Trim?, fileMs: Int) -> CMTimeRange {
        guard let trim else { return VideoTrim.timeRange(startMs: 0, endMs: fileMs) }
        let end = min(trim.endMs, fileMs)
        return VideoTrim.timeRange(startMs: min(trim.startMs, max(0, end - VideoTrim.minimumMs)), endMs: end)
    }

    /// 다 쓴 파일이 온전한지. 공간이 모자라면 표만 쓰고 샘플은 쓰지 못한 채 끝났다고 할 수 있다(`MovieFile.hasAllSamples`).
    /// 길이는 소리 조각과 키 프레임 때문에 조금 다를 수 있어 0.25초까지 본다. 맞으면 방향을 적용한 화면 크기와 ms 길이를 준다.
    static func check(_ output: URL, expectedMs: Int, hasSound: Bool) async throws -> (size: CGSize, durationMs: Int)? {
        guard (try? MovieFile(output).hasAllSamples()) == true else { return nil }
        let asset = AVURLAsset(url: output, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let picture = try await asset.loadTracks(withMediaType: .video).first,
              try await self.hasSound(asset) == hasSound
        else { return nil }
        let (natural, preferred, bytes) = try await picture.load(.naturalSize, .preferredTransform, .totalSampleDataLength)
        let durationMs = VideoTrim.milliseconds(try await asset.load(.duration))
        guard bytes > 0, abs(durationMs - expectedMs) <= 250 else { return nil }
        let shown = CGRect(origin: .zero, size: natural).applying(preferred).size
        return (CGSize(width: abs(shown.width).rounded(), height: abs(shown.height).rounded()), durationMs)
    }

    private static func hasSound(_ asset: AVAsset) async throws -> Bool {
        try await !asset.loadTracks(withMediaType: .audio).isEmpty
    }
}
