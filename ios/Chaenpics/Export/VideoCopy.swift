import AVFoundation
import UniformTypeIdentifiers

/// 동영상의 사본을 만든다. 화면과 소리는 다시 압축하지 않고, 받은 파일은 읽기만 한다.
enum VideoCopy {
    static func hasLocation(_ url: URL) throws -> Bool {
        try LocationMarkers.isFound(in: MovieFile(url).metadataBytes())
    }

    static func rewrite(_ url: URL, to copy: URL, date: ShotTime?, removesLocation: Bool) async throws {
        let asset = AVURLAsset(url: url)
        guard let type = UTType(filenameExtension: url.pathExtension).map({ AVFileType($0.identifier) }),
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough),
              session.supportedFileTypes.contains(type)
        else { throw ExportCopyError.unsupported }
        let sourceCreation = try MovieFile(url).creationTime()

        var items: [AVMetadataItem] = []
        for format in try await asset.load(.availableMetadataFormats) {
            items += try await asset.loadMetadata(for: format)
        }
        if removesLocation { items.removeAll(where: isLocation) }
        if let date {
            items.removeAll(where: isCreationDate)
            items.append(creationDate(date, in: type))
        }
        session.metadata = items
        // 빈 목록은 정하지 않은 것으로 여겨 원본의 정보를 위치까지 모두 복사한다.
        if items.isEmpty { session.metadataItemFilter = .forSharing() }
        session.outputURL = copy
        session.outputFileType = type
        try await run(session)

        // 내보내면 만든 시각이 지금으로 바뀐다. 날짜를 바꾸지 않았으면 원본의 값을 다시 적는다.
        try MovieFile(copy).setCreationTime(date.map { MovieFile.movieTime(of: $0.date) } ?? sourceCreation)
        if removesLocation, try hasLocation(copy) { throw ExportCopyError.notApplied }
    }

    private static func run(_ session: AVAssetExportSession) async throws {
        nonisolated(unsafe) let session = session
        await withTaskCancellationHandler {
            await session.export()
        } onCancel: {
            session.cancelExport()
        }
        try Task.checkCancellation()
        guard session.status == .completed else { throw session.error ?? ExportCopyError.notApplied }
    }

    private static func isLocation(_ item: AVMetadataItem) -> Bool {
        let identifier = item.identifier?.rawValue.lowercased() ?? ""
        return item.commonKey == .commonKeyLocation
            || ["location", "xyz", "loci", "gps", "gpmf"].contains(where: identifier.contains)
    }

    private static func isCreationDate(_ item: AVMetadataItem) -> Bool {
        item.commonKey == .commonKeyCreationDate || item.identifier == .quickTimeMetadataCreationDate
    }

    private static func creationDate(_ date: ShotTime, in type: AVFileType) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = type == .mov ? .quickTimeMetadataCreationDate : .commonIdentifierCreationDate
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.value = date.quickTimeText as NSString
        return item
    }
}

/// MOV와 MP4의 상자 구조. AVFoundation은 만든 시각을 정하지 못하고, 모르는 상자는 알려 주지 않아서 직접 읽는다.
struct MovieFile {
    private struct Box {
        let type: String
        let start: UInt64
        let contentStart: UInt64
        let end: UInt64
    }

    private let url: URL

    init(_ url: URL) { self.url = url }

    /// 1904년부터 세는 초.
    static func movieTime(of date: Date) -> UInt64 { UInt64(max(0, date.timeIntervalSince1970 + 2_082_844_800)) }

    /// 화면과 소리(`mdat`)를 뺀 나머지. 긴 동영상도 몇 MB다.
    func metadataBytes() throws -> Data {
        try withHandle { handle in
            try topBoxes(handle).filter { $0.type != "mdat" }.reduce(into: Data()) { bytes, box in
                bytes += try read(handle, from: box.start, to: box.end)
            }
        }
    }

    func creationTime() throws -> UInt64 {
        try withHandle { handle in
            guard let header = try timeBoxes(handle).first(where: { $0.type == "mvhd" }) else { throw ExportCopyError.unsupported }
            return try read(handle, from: header.contentStart + 4, to: header.contentStart + 4 + timeSize(of: header, handle)).number
        }
    }

    /// 파일 크기를 바꾸지 않고 동영상과 트랙의 만든 시각 자리에 덮어쓴다.
    func setCreationTime(_ time: UInt64) throws {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        for box in try timeBoxes(handle) {
            let size = try timeSize(of: box, handle)
            guard size == 8 || time <= UInt32.max else { throw ExportCopyError.notApplied }
            try handle.seek(toOffset: box.contentStart + 4)
            try handle.write(contentsOf: withUnsafeBytes(of: time.bigEndian) { Data($0.suffix(Int(size))) })
        }
    }

    private func withHandle<Value>(_ read: (FileHandle) throws -> Value) throws -> Value {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try read(handle)
    }

    private func topBoxes(_ handle: FileHandle) throws -> [Box] {
        let boxes = try boxes(handle, from: 0, to: handle.seekToEnd())
        guard boxes.contains(where: { $0.type == "moov" }) else { throw ExportCopyError.unsupported }
        return boxes
    }

    private func timeBoxes(_ handle: FileHandle) throws -> [Box] {
        func inside(_ parents: [Box], _ type: String) throws -> [Box] {
            try parents.flatMap { try boxes(handle, from: $0.contentStart, to: $0.end) }.filter { $0.type == type }
        }
        let movie = try topBoxes(handle).filter { $0.type == "moov" }
        let tracks = try inside(movie, "trak")
        return try inside(movie, "mvhd") + inside(tracks, "tkhd") + inside(inside(tracks, "mdia"), "mdhd")
    }

    /// 버전이 1이면 시각을 8바이트로, 0이면 4바이트로 적는다.
    private func timeSize(of box: Box, _ handle: FileHandle) throws -> UInt64 {
        try read(handle, from: box.contentStart, to: box.contentStart + 1).number == 1 ? 8 : 4
    }

    private func boxes(_ handle: FileHandle, from start: UInt64, to end: UInt64) throws -> [Box] {
        var boxes: [Box] = []
        var position = start
        while position + 8 <= end {
            let header = try read(handle, from: position, to: position + 8)
            var size = header.prefix(4).number
            var headerSize: UInt64 = 8
            switch size {
            case 0: size = end - position
            case 1:
                size = try read(handle, from: position + 8, to: position + 16).number
                headerSize = 16
            default: break
            }
            guard size >= headerSize, size <= end - position else { throw ExportCopyError.unsupported }
            boxes.append(Box(
                type: String(decoding: header.suffix(4), as: UTF8.self),
                start: position, contentStart: position + headerSize, end: position + size
            ))
            position += size
        }
        return boxes
    }

    private func read(_ handle: FileHandle, from start: UInt64, to end: UInt64) throws -> Data {
        try handle.seek(toOffset: start)
        guard let data = try handle.read(upToCount: Int(end - start)), data.count == Int(end - start)
        else { throw ExportCopyError.unsupported }
        return data
    }
}

private extension Data {
    /// 큰 자리부터 적은 수.
    var number: UInt64 { reduce(0) { $0 << 8 | UInt64($1) } }
}
